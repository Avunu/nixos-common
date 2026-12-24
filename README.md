# nixos-common

NixOS modules Avunu's machines share, with the tests that prove them. A project that uses one
tests that it is wired up, not that it works: that is done here.

```nix
inputs.nixos-common = {
  url = "github:Avunu/nixos-common/release";
  inputs.nixpkgs.follows = "nixpkgs";
};
# …
imports = [ inputs.nixos-common.nixosModules.default ];
nixosCommon.zswap.enable = true;
```

`default` imports every module. Each does nothing until its `enable` is set, and sets defaults
only, so a host's own plain value wins.

| Module | What it does |
|---|---|
| `console` | A program on tty1 instead of a login prompt: btop (`monitor = true`), or one of your own, such as an installer. |
| `slim` | Drops NixOS defaults nothing here uses: the manual, logrotate, mdadm, unused filesystems and locales. One switch per item. |
| `mdns` | `<host>.local` names. Listens by default; `publish` also announces. |
| `nix` | Flakes, caches, weekly collection and deduplication, and a memory ceiling for builds. |
| `zswap` | A compressed pool in front of swap. Refuses a compressor the kernel would silently replace. |
| `devTools` | One set of developer tools, with direnv. |
| `upgrade` | `system-upgrade`, by hand and on a timer, from a local flake or a repository. |

`nix`, `devTools` and `upgrade` are also in `darwinModules`, for Macs where the Determinate
installer owns Nix.

## Host secrets

`lib.hostSecrets.declare` replaces a hand-kept agenix `secrets.nix`:

```nix
secrets = nixos-common.lib.hostSecrets.declare {
  admins.alice = "ssh-ed25519 AAAA…";
  hosts.web.identity = "ssh-ed25519 AAAA…";   # /etc/agenix/key, public half
  secrets."secrets/github-token.age" = { };    # every host; or .hosts = [ "web" ]
};
devShells.x86_64-linux.default = pkgs.mkShell {
  packages = (secrets.tools pkgs).packages;
  shellHook = "export REPO_ROOT=$PWD";
};
checks.x86_64-linux.secrets = (secrets.tools pkgs).check self;
```

The shell has `edit-secret`, `rekey-secrets`, `check-secrets` and `new-host-identity <host>`. The
check needs no key, and fails when a secret is missing or not encrypted to someone declared.

Two hosts with one identity are refused, but only within one declaration: hosts in separate
repositories have to be compared by hand.

An `age1…` identity works, but leaves nothing in the file for the check to recognise.
`new-host-identity` makes SSH keys for that reason.

## Working on it

```console
$ nix develop
$ nix fmt
$ nix build .#checks.x86_64-linux.upgrade -L     # one check
```

Test a change in a consumer before releasing it with
`--override-input nixos-common path:/path/to/nixos-common`.

What only the checks need is an input of `dev/flake.nix`, not of `flake.nix`, so consumers do not
lock it. Commits follow [Conventional Commits](https://www.conventionalcommits.org): merging the
release pull request tags a version and moves the `release` branch.
