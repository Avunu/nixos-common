# The `system-upgrade` command, for NixOS and macOS (system-upgrade.sh).
{
  lib,
  pkgs,
  # The Nix the daemon runs, as a package or a path. Another version would not know this
  # one's settings.
  nix,
  # nixos-rebuild or darwin-rebuild, as a path.
  rebuild,
  flake,
  updateLock ? true,
  action ? "switch",
  rebuildFlags ? [ ],
  # argv put in front of the activation, and only of that.
  switchWrapper ? [ ],
  # argv that runs the command as root.
  elevate,
  prelude ? "",
}:
pkgs.writeShellApplication {
  name = "system-upgrade";
  runtimeInputs = [
    nix
    pkgs.coreutils
    pkgs.flock
    pkgs.gitMinimal
    pkgs.jq
  ];
  text = ''
    FLAKE=${lib.escapeShellArg flake}
    UPDATE_LOCK=${if updateLock then "1" else "0"}
    REBUILD=${lib.escapeShellArg rebuild}
    REBUILD_FLAGS=(${lib.escapeShellArgs rebuildFlags})
    ACTION=${action}
    ELEVATE=(${lib.escapeShellArgs elevate})
    WRAPPER=(${lib.escapeShellArgs switchWrapper})
    STATE_DIR=/var/lib/system-upgrade
    PROFILE=/nix/var/nix/profiles/system
  ''
  + prelude
  + builtins.readFile ./system-upgrade.sh;
}
