{
  description = "Shared, tested NixOS modules for Avunu's machines";

  # Nix takes a nixConfig only from the flake it is run on, so this names the layers' caches
  # too. All public. CI reads them from here (tools/ci/caches.sh).
  nixConfig = {
    extra-substituters = [
      "https://cache.avunu.io/nixos-common"
      "https://cache.avunu.io/nix-devops"
      # Determinate Nix, which cache.nixos.org does not have.
      "https://install.determinate.systems"
    ];
    extra-trusted-public-keys = [
      "nixos-common-1:LcV+enlo0uS5ZIM6/1ffpgc3+T6AN8v9UOFa4YK4fdI="
      "nix-devops-1:yB/UIHsKLQXLTkDUo+pIbsDj1R9gpKsjqVpR7ZHu1gE="
      "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="
    ];
  };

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
    # The disk layouts bootSecurity is installed with, and the installer's `disko-install`. Its
    # module is the consumer's to import.
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The installer's network path (lib.mkProject's `deploy`): a kexec over SSH, then disko. Its own
    # formatter and VM test inputs are dropped, so no consumer locks them.
    nixos-anywhere = {
      url = "github:nix-community/nixos-anywhere";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.nixos-stable.follows = "nixpkgs";
      inputs.disko.follows = "disko";
      inputs.nix-vm-test.follows = "";
      inputs.treefmt-nix.follows = "";
    };
    # Decrypts secrets at activation (sealedIdentity). By revision: what opens a machine's secrets
    # changes in a commit someone reads.
    agenix = {
      url = "github:ryantm/agenix/5e5b88a0c8e56f291a108c2fe9934054d9745b2e";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The Nix every machine with the `nix` module runs, and its module. That Nix keeps its own
    # nixpkgs: built with another, it is in no cache. What only its development uses is dropped,
    # so that no consumer locks it and no offline installer carries it.
    determinate = {
      url = "github:DeterminateSystems/determinate";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.nix.inputs = {
        flake-parts.follows = "flake-parts";
        git-hooks-nix.follows = "";
        nixpkgs-23-11.follows = "";
        nixpkgs-regression.follows = "";
      };
    };
    # The secrets commands behind lib.hostSecrets, and the Nix lint.
    nix-devops = {
      url = "github:Avunu/nix-devops/release";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
  };

  outputs =
    inputs@{
      flake-parts,
      nixpkgs,
      self,
      ...
    }:
    let
      inherit (nixpkgs) lib;

      # The installer: lib.mkProject and what it is made of (docs/installer.md).
      installer = import ./installer { inherit inputs self; };

      nixosModules = {
        console = ./modules/console.nix;
        devTools = ./modules/dev-tools/nixos.nix;
        firmware = ./modules/firmware.nix;
        mdns = ./modules/mdns.nix;
        nix.imports = [
          inputs.determinate.nixosModules.default
          ./modules/nix/nixos.nix
        ];
        slim = ./modules/slim.nix;
        upgrade = ./modules/upgrade/nixos.nix;
        zswap = ./modules/zswap.nix;
      };
      darwinModules = {
        devTools = ./modules/dev-tools/darwin.nix;
        nix.imports = [
          inputs.determinate.darwinModules.default
          ./modules/nix/darwin.nix
        ];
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
        # Not in `default`: bootSecurity needs disko's module, which a consumer imports itself, and
        # sealedIdentity brings agenix, which a consumer may import already.
        nixosModules = withDefault nixosModules // {
          bootSecurity.imports = [
            inputs.lanzaboote.nixosModules.lanzaboote
            ./modules/boot-security
          ];
          # For a flake that has a Lanzaboote input of its own.
          bootSecurityCore = ./modules/boot-security;
          sealedIdentity.imports = [
            inputs.agenix.nixosModules.default
            ./modules/sealed-identity.nix
          ];
          # For a flake that has an agenix input of its own.
          sealedIdentityCore = ./modules/sealed-identity.nix;
          # What an installed machine does after its first boot. mkProject imports it by itself.
          installHelper = ./installer/module.nix;
        };
        darwinModules = withDefault darwinModules;
        # The small machine the installer's own checks install. An installer evaluates its flake on
        # the target, so it has to be an output of this one.
        inherit (import ./tests/installer/project.nix { inherit inputs self; }) nixosConfigurations;
        lib = installer // {
          disk = import ./lib/disk.nix { inherit lib; };
          sealedAge = import ./lib/age.nix;
          hostSecrets = import ./lib/host-secrets.nix {
            inherit lib;
            inherit (inputs) nix-devops;
          };
        };
      };
    };
}
