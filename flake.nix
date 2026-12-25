{
  description = "Shared, tested NixOS modules for Avunu's machines";

  # Every consumer locks these, so nothing only the tests need belongs here:
  # that is dev/flake.nix's job (flake-parts partitions). nixpkgs, lanzaboote and disko are what
  # the boot tests ran on: a consumer that follows all three need not run them again (README.md).
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    # Secure Boot for bootSecurity. The guarded ESP hook (modules/boot-security) replaces its own,
    # so compare the two at every bump.
    lanzaboote = {
      url = "github:nix-community/lanzaboote/4b98333073bdaf9b1b5dd7d87c2dab96883b234e";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The disk layouts bootSecurity is installed with. Its module is the consumer's to import.
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The secrets commands behind lib.hostSecrets, and the Nix lint.
    nix-devops = {
      url = "github:Avunu/nix-devops/release";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
  };

  outputs =
    inputs@{ flake-parts, nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;

      nixosModules = {
        console = ./modules/console.nix;
        devTools = ./modules/dev-tools/nixos.nix;
        mdns = ./modules/mdns.nix;
        nix = ./modules/nix/nixos.nix;
        slim = ./modules/slim.nix;
        upgrade = ./modules/upgrade/nixos.nix;
        zswap = ./modules/zswap.nix;
      };
      darwinModules = {
        devTools = ./modules/dev-tools/darwin.nix;
        nix = ./modules/nix/darwin.nix;
        upgrade = ./modules/upgrade/darwin.nix;
      };
      # Every module; each one does nothing until its `enable` is set.
      withDefault = modules: modules // { default.imports = lib.attrValues modules; };
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      imports = [ flake-parts.flakeModules.partitions ];
      partitionedAttrs = {
        legacyPackages = "dev";
        checks = "dev";
        devShells = "dev";
        formatter = "dev";
      };
      partitions.dev = {
        extraInputsFlake = ./dev;
        module.imports = [ ./dev/flake-module.nix ];
      };

      flake = {
        # bootSecurity is not in `default`: it needs disko's module, which a consumer imports itself.
        nixosModules = withDefault nixosModules // {
          bootSecurity.imports = [
            inputs.lanzaboote.nixosModules.lanzaboote
            ./modules/boot-security
          ];
          # For a flake that has a Lanzaboote input of its own.
          bootSecurityCore = ./modules/boot-security;
        };
        darwinModules = withDefault darwinModules;
        lib = {
          disk = import ./lib/disk.nix { inherit lib; };
          hostSecrets = import ./lib/host-secrets.nix {
            inherit lib;
            inherit (inputs) nix-devops;
          };
        };
      };
    };
}
