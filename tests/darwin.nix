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
  # Whether the command has this directory's bin on its PATH.
  calls =
    m: nix:
    lib.hasInfix (builtins.unsafeDiscardStringContext "${nix}/bin:") m.nixosCommon.upgrade.package.text;

  # A Mac where nix-darwin manages Nix itself.
  managed =
    (inputs.nix-darwin.lib.darwinSystem {
      modules = [
        self.darwinModules.upgrade
        (
          { pkgs, ... }:
          {
            nix.package = pkgs.nixVersions.latest;
            nixpkgs = {
              hostPlatform = "aarch64-darwin";
              source = inputs.nixpkgs;
            };
            system = {
              primaryUser = "someone";
              stateVersion = 6;
            };
            nixosCommon.upgrade = {
              enable = true;
              flake = "github:example/repo#default";
            };
          }
        )
      ];
    }).config;
in
expect "nixos-common-darwin" {
  "the system evaluates" = lib.hasSuffix ".drv" mac.system.drvPath;
  "nix-darwin leaves Nix to Determinate" = !c.nix.enable;
  "settings reach Determinate" =
    c.determinateNix.customSettings.keep-outputs
    && lib.elem "someone" c.determinateNix.customSettings.trusted-users;
  "the upgrade job knows whose Mac it is" =
    c.launchd.daemons.system-upgrade.serviceConfig.EnvironmentVariables.SUDO_USER == "someone";
  "the upgrade runs the Nix that Determinate installed" =
    calls c "/nix/var/nix/profiles/default" && !calls c mac.pkgs.nix;
  "the upgrade runs nix-darwin's Nix where that manages it" = calls managed managed.nix.package;
}
