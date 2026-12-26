#!/usr/bin/env bash
# tools/ci/merge.sh SHA — merge the open pull request whose head is SHA, if it is one of the
# two kinds nobody reads: Dependabot's nixpkgs bump, or the release. ci.yml's `merge` job runs
# it, from main and never from the pull request, once `ci-gate` has passed on SHA.
#
# It decides by what a pull request changes, not by its title or branch:
#
#   nixpkgs   by Dependabot, flake.lock alone, and in it only the locked nixpkgs revision,
#             still on the same repository.
#   release   by release-please, its own three files alone. Not when main has changed boot
#             security or the sealed identity since the last release: the mutants are built by
#             hand first (mutants.yml), so a person merges that one.
#
# Anything else is left open, with the reason, and is no failure. A draft is left too, which
# is how to hold one back. A failed query is a failure.
#
# DRY_RUN=1 says what it would do and changes nothing.
set -euo pipefail

if [ "$#" -ne 1 ] || ! [[ "$1" =~ ^[0-9a-f]{40}$ ]]; then
  echo "merge.sh: give the full commit id that ci-gate passed on" >&2
  exit 2
fi
sha=$1
repo=${GITHUB_REPOSITORY:?}

leave() {
  echo "::notice::left for a person: $1"
  exit 0
}

lock_at() {
  gh api -H 'Accept: application/vnd.github.raw+json' "repos/$repo/contents/flake.lock?ref=$1"
}

pr=$(gh api "repos/$repo/commits/$sha/pulls" | jq -c --arg sha "$sha" --arg repo "$repo" '
  [.[] | select(.state == "open" and .head.sha == $sha and .base.ref == "main"
                and .head.repo.full_name == $repo)]
  | if length == 1 then .[0] else empty end')
[ -n "$pr" ] || leave "no single open pull request to main has $sha as its head"

number=$(jq -r .number <<<"$pr")
author=$(jq -r .user.login <<<"$pr")
[ "$(jq -r .draft <<<"$pr")" = false ] || leave "#$number is a draft"
files=$(gh api --paginate "repos/$repo/pulls/$number/files" --jq '.[].filename' | LC_ALL=C sort)

case $author in
  'dependabot[bot]')
    [ "$files" = flake.lock ] || leave "#$number changes more than flake.lock"
    base=$(gh api "repos/$repo/compare/main...$sha" --jq .merge_base_commit.sha)
    before=$(lock_at "$base")
    after=$(lock_at "$sha")
    jq -en --argjson a "$before" --argjson b "$after" '
      def rest: del(.nodes.nixpkgs.locked | .rev, .narHash, .lastModified);
      ($a | rest) == ($b | rest) and $a.nodes.nixpkgs.locked.rev != $b.nodes.nixpkgs.locked.rev
    ' >/dev/null || leave "#$number moves more than nixpkgs"
    ;;
  'github-actions[bot]')
    [ "$files" = $'.release-please-manifest.json\nCHANGELOG.md\nversion.txt' ] ||
      leave "#$number changes more than a release does"
    last=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
    # The API lists at most 300 files, so a longer list may be cut short.
    changed=$(gh api "repos/$repo/compare/$last...main" --jq '.files[].filename')
    [ "$(wc -l <<<"$changed")" -lt 300 ] || leave "#$number releases too much to list"
    if grep -E '^(modules/(boot-security/|sealed-identity)|lib/(age|disk)\.nix|tests/(boot/|sealed-identity))' <<<"$changed"; then
      leave "#$number releases a change to boot security: build the mutants (mutants.yml), then merge it"
    fi
    ;;
  *) leave "#$number is $author's" ;;
esac

if [ -n "${DRY_RUN:-}" ]; then
  echo "would merge #$number at $sha"
  exit 0
fi
# GitHub takes a moment to count the ci-gate that just passed. Still blocked after that, the
# merge below fails and says so.
for _ in {1..12}; do
  state=$(gh pr view "$number" -R "$repo" --json mergeStateStatus --jq .mergeStateStatus)
  case $state in BLOCKED | UNKNOWN) sleep "${MERGE_POLL:-10}" ;; *) break ;; esac
done
# --match-head-commit: a push since ci-gate passed makes this fail instead.
gh pr merge "$number" -R "$repo" --squash --match-head-commit "$sha"
echo "merged #$number"
# A merge by GITHUB_TOKEN starts no workflow, so release.yml is started here: it opens or
# updates the release pull request, or tags the release just merged.
gh workflow run release.yml -R "$repo" --ref main
