# system-upgrade: rebuild this machine from the flake it tracks.
#
# Set above this line by package.nix: FLAKE, UPDATE_LOCK, REBUILD, REBUILD_FLAGS, ACTION,
# ELEVATE, WRAPPER. STATE_DIR and PROFILE are fixed there too.
#
# A run records the source it activated only once that has succeeded, and skips only a
# source that is recorded. The obvious test, "did `nix flake update` move the lock just
# now", loses a failed run: the lock has already moved, so the retry sees no change and
# exits 0 on a machine that was never upgraded.

force=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help)
      cat <<EOF
Usage: system-upgrade [--force]

Rebuild this machine from $FLAKE.

  --force     Rebuild even if that source is already active.
  -h, --help  Show this help and exit.
EOF
      exit 0
      ;;
    --force) force=1 ;;
    *)
      echo "system-upgrade: unknown argument: $1 (see --help)" >&2
      exit 2
      ;;
  esac
  shift
done

if [ "$(id -u)" -ne 0 ]; then
  args=()
  [ "$force" = 0 ] || args+=(--force)
  exec "${ELEVATE[@]}" "$0" "${args[@]}"
fi

mkdir -p "$STATE_DIR"
exec 9>"$STATE_DIR/lock"
if ! flock -n 9; then
  echo "system-upgrade: another upgrade is running" >&2
  exit 75
fi

url=${FLAKE%%#*}
attr=""
case "$FLAKE" in *'#'*) attr="#${FLAKE#*#}" ;; esac

case "$url" in
  /*)
    # A flake on this machine: its lock is ours to move, and says what changed.
    if [ "$UPDATE_LOCK" = 1 ]; then
      nix flake update --flake "$url"
    fi
    pinned=$FLAKE
    source="lock:$(sha256sum <"$url/flake.lock" | cut -d' ' -f1)"
    ;;
  *)
    # A flake in a repository: its lock is authoritative, so what changed is its
    # revision. --refresh, or Nix trusts what it fetched within the last hour. The locked
    # URL is what gets built, so a push meanwhile cannot slip in between build and switch.
    meta=$(nix flake metadata --refresh --json "$url")
    locked=$(jq -r '.url // empty' <<<"$meta")
    if [ -z "$locked" ]; then
      echo "system-upgrade: cannot resolve $url" >&2
      exit 1
    fi
    pinned="$locked$attr"
    source="flake:$(jq -r '.revision // .locked.rev // .locked.narHash' <<<"$meta")"
    ;;
esac

# A repository's machine must run what the repository says, so there the profile has to be
# the one this left behind: a hand-built generation or a rollback is upgraded again. On a
# local flake a rollback stays until an input moves.
active() {
  [ "$(cat "$STATE_DIR/source" 2>/dev/null)" = "$source" ] || return 1
  case "$source" in
    flake:*) [ "$(cat "$STATE_DIR/system" 2>/dev/null)" = "$(readlink -f "$PROFILE")" ] ;;
  esac
}
if [ "$force" = 0 ] && active; then
  echo "Already at ${source#*:}, nothing to do" >&2
  exit 0
fi

# Build first, on its own: it takes minutes, and what WRAPPER waits for (running jobs, say)
# need only be held up for the switch. In a directory of its own, for the `result` link.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
"$REBUILD" build --flake "$pinned" "${REBUILD_FLAGS[@]}"
"${WRAPPER[@]}" "$REBUILD" "$ACTION" --flake "$pinned" "${REBUILD_FLAGS[@]}"

# Only now.
printf '%s\n' "$source" >"$STATE_DIR/source.new"
readlink -f "$PROFILE" >"$STATE_DIR/system"
mv "$STATE_DIR/source.new" "$STATE_DIR/source"

if [ "$ACTION" = boot ]; then
  echo "Upgrade installed. It takes effect at the next reboot." >&2
else
  echo "Upgrade applied. A new kernel waits for the next reboot." >&2
fi
