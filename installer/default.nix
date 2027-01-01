# The installer's half of this flake's `lib` (docs/installer.md). Most projects need only mkProject,
# or mkHost where each machine has a repository of its own. The rest is what those are made of.
{ inputs, self }:
let
  inherit (inputs) disko nixpkgs;
  inherit (nixpkgs) lib;
in
rec {
  # From a project's install modules: its settings schema, ISOs, apps and install systems.
  mkProject = import ./lib/mk-project.nix {
    inherit disko lib;
    frameworkSelf = self;
    nixosAnywhere = inputs.nixos-anywhere;
  };

  # mkProject for machines that each live in their own GitHub repository: a project re-exports it
  # with its module filled in, its installer bootstraps those repositories, and each repository's
  # flake calls it.
  mkHost = import ./lib/mk-host.nix {
    inherit lib mkProject;
    frameworkSelf = self;
  };

  # Where mkHost installs a machine's agenix identity.
  agenixKeyPath = import ./lib/agenix-key-path.nix;

  # Evaluated options to a Draft-07 JSON Schema.
  optionsToJsonSchema = args: import ./lib/options-to-schema.nix ({ inherit lib; } // args);

  # The store paths an install needs without a network.
  offlineClosure = args: import ./lib/offline-closure.nix ({ inherit lib; } // args);

  # Boots an installer ISO in a VM without a network and installs from it. mkProject's
  # `offline-install-*` checks are these.
  mkOfflineInstallTest =
    args: import ./lib/mk-offline-install-test.nix ({ inherit lib nixpkgs; } // args);

  # An installer ISO, as a NixOS system.
  mkInstallerIso = args: import ./lib/mk-installer-iso.nix ({ inherit disko lib nixpkgs; } // args);
}
