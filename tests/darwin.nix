# The macOS modules, evaluated for both architectures nixpkgs may still have. Evaluated
# only: building needs a Mac.
{
  inputs,
  pkgs,
  self,
  ...
}:
let
  inherit (inputs.nixpkgs) lib;
  expect = import ./lib/expect.nix { inherit lib pkgs; };

  mac = inputs.nix-darwin.lib.darwinSystem {
    modules = [
      self.darwinModules.default
      inputs.determinate.darwinModules.default
      {
        nixpkgs = {
          hostPlatform = "aarch64-darwin";
          source = inputs.nixpkgs;
        };
        system = {
          primaryUser = "someone";
          stateVersion = 6;
        };
        nixosCommon = {
          devTools = {
            enable = true;
            ccache = true;
            containers = true;
          };
          nix = {
            enable = true;
            caches.numtide = true;
            keepBuildInputs = true;
            trustedUsers = [ "someone" ];
          };
          upgrade = {
            enable = true;
            flake = "github:example/repo#default";
            rebuildFlags = [ "--impure" ];
          };
        };
      }
    ];
  };
  c = mac.config;
in
expect "nixos-common-darwin" {
  "the system evaluates" = lib.hasSuffix ".drv" mac.system.drvPath;
  "nix-darwin leaves Nix to Determinate" = !c.nix.enable;
  "settings reach Determinate" =
    c.determinateNix.customSettings.keep-outputs
    && lib.elem "someone" c.determinateNix.customSettings.trusted-users;
  "the upgrade job knows whose Mac it is" =
    c.launchd.daemons.system-upgrade.serviceConfig.EnvironmentVariables.SUDO_USER == "someone";
}
