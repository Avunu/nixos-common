{
  description = "Shared, tested NixOS modules for Avunu's machines";

  # Every consumer locks these, so nothing only the tests need belongs here:
  # that is dev/flake.nix's job (flake-parts partitions).
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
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
        checks = "dev";
        devShells = "dev";
        formatter = "dev";
      };
      partitions.dev = {
        extraInputsFlake = ./dev;
        module.imports = [ ./dev/flake-module.nix ];
      };

      flake = {
        nixosModules = withDefault nixosModules;
        darwinModules = withDefault darwinModules;
        lib.hostSecrets = import ./lib/host-secrets.nix {
          inherit lib;
          inherit (inputs) nix-devops;
        };
      };
    };
}
