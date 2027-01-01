# The checks, the formatter and the dev shell. Only this partition sees dev/flake.nix's inputs.
{ inputs, self, ... }:
{
  perSystem =
    {
      lib,
      pkgs,
      system,
      ...
    }:
    let
      detach = import ../tests/lib/detached-check.nix;
      # The VM tests' disks do not fsync on the build host.
      testPkgs = pkgs.extend inputs.nix-devops.lib.testDisks.overlay;
      suites = import ../tests/boot/suites.nix {
        inherit lib;
        pkgs = testPkgs;
        modules = [
          inputs.disko.nixosModules.disko
          self.nixosModules.bootSecurity
        ];
      };
      testArgs = {
        inherit inputs self;
        pkgs = testPkgs;
      };
      call = file: args: detach (_: import file (args // testArgs));
      # One of the tests in a file that has several.
      call' = file: name: detach (_: (import file testArgs).${name});
    in
    {
      formatter = pkgs.writeShellApplication {
        name = "nixfmt-tree";
        runtimeInputs = [
          pkgs.gitMinimal
          pkgs.nixfmt-rs
        ];
        text = ''
          if [ "$#" -gt 0 ]; then exec nixfmt "$@"; fi
          git ls-files -z '*.nix' | xargs -0 --no-run-if-empty nixfmt
        '';
      };

      devShells.default = pkgs.mkShellNoCC {
        packages = [
          pkgs.actionlint
          pkgs.deadnix
          pkgs.nixfmt-rs
          pkgs.prek
          pkgs.statix
        ];
      };

      checks = lib.optionalAttrs (system == "x86_64-linux") {
        boot-eval-stable = call ../tests/boot/eval.nix { nixpkgs = inputs.nixpkgs-stable; };
        boot-eval-unstable = call ../tests/boot/eval.nix { inherit (inputs) nixpkgs; };
        boot-attack = detach (_: suites.attack { });
        boot-btrfs = detach (_: suites.btrfs { });
        boot-degraded = detach (_: suites.degraded { });
        boot-f2fs = detach (_: suites.f2fs { });
        boot-fallback = detach (_: suites.fallback { });
        boot-install = detach (_: suites.install { });
        console-monitor = call' ../tests/console.nix "monitor";
        console-once = call' ../tests/console.nix "once";
        darwin = call ../tests/darwin.nix { };
        eval-stable = call ../tests/eval.nix { nixpkgs = inputs.nixpkgs-stable; };
        eval-unstable = call ../tests/eval.nix { inherit (inputs) nixpkgs; };
        firmware = call ../tests/firmware.nix { };
        host-secrets = call ../tests/host-secrets.nix { };
        installer-bootstrap-host = call' ../tests/installer "bootstrap-host";
        installer-configure = call' ../tests/installer "configure";
        installer-examples = call' ../tests/installer "examples";
        installer-shell = call' ../tests/installer "shell";
        mdns = call ../tests/mdns.nix { };
        offline-install-guided = call' ../tests/installer "offline-install-guided";
        offline-install-unattended = call' ../tests/installer "offline-install-unattended";
        nix-lint = detach (
          _:
          inputs.nix-devops.lib.checks.nixLint {
            inherit pkgs;
            src = self;
            product = "nixos-common";
            # Nix only once its placeholders are filled in; installer-bootstrap-host formats the result.
            ignore = [ "installer/templates" ];
          }
        );
        sealed-identity = call ../tests/sealed-identity.nix { };
        upgrade = call ../tests/upgrade.nix { };
        zswap-6-18 = call ../tests/zswap.nix {
          compressors = [ "zstd" ];
          kernelPackages = pkgs.linuxPackages_6_18;
        };
        zswap-latest = call ../tests/zswap.nix {
          compressors = [
            "lz4"
            "zstd"
          ];
          kernelPackages = pkgs.linuxPackages_latest;
        };
        zswap-refusal = call ../tests/zswap-refusal.nix { };
      };

      # The security tests with one control taken out each (tests/boot/control.py).
      legacyPackages = lib.optionalAttrs (system == "x86_64-linux") {
        mutants = import ../tests/boot/mutants.nix { inherit detach suites; } // {
          # Sealed to PCR 7, it would stop opening when the machine enrolls its own keys.
          identity-pcr-bound = call ../tests/sealed-identity.nix {
            pcrs = "7";
            mutant = "bound-to-no-pcr";
          };
        };
      };
    };
}
