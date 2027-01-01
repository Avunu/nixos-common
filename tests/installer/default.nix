# The installer's checks. Its VM tests are the ones mkProject gives every project; here they
# install machine.nix.
{
  inputs,
  pkgs,
  self,
  ...
}:
let
  inherit (inputs) nixpkgs;
  system = pkgs.stdenv.hostPlatform.system;
  scripts = ../../installer/scripts;

  # A project's own installer, as nixos-dev-workstation calls it: what bootstraps a host
  # repository.
  host = self.lib.mkHost {
    inherit nixpkgs self system;
    module.imports = [
      inputs.disko.nixosModules.disko
      ./machine.nix
      # Stands in for agenix, which lib.mkHost expects its project to import.
      { options.age = nixpkgs.lib.mkOption { type = nixpkgs.lib.types.anything; }; }
    ];
    optionRoot = "testMachine";
    upstream = "github:Avunu/nixos-common";
  };

  # Two callers, evaluated whole.
  examples =
    import ./examples/minimal { inherit nixpkgs self system; }
    // import ./examples/cluster-node { inherit nixpkgs self system; };
in
{
  inherit ((import ./project.nix { inherit inputs self; }).checks.${system})
    offline-install-guided
    offline-install-unattended
    ;

  shell = pkgs.runCommand "installer-shell" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
    shellcheck --shell=bash --severity=warning ${scripts}/*.sh ${./.}/*.sh
    touch $out
  '';

  examples = pkgs.runCommand "installer-examples" { nativeBuildInputs = [ pkgs.jq ]; } ''
    jq -e '
      .minimal.settingsSchema.properties.demo.properties.hostName.pattern != null
      and .["cluster-node"].hostName == "node1"
      and .["cluster-node"].checks == []
    ' ${pkgs.writeText "examples.json" (builtins.toJSON examples)} >/dev/null
    touch $out
  '';

  configure = pkgs.runCommand "installer-configure" {
    nativeBuildInputs = [
      pkgs.jq
      pkgs.util-linux
    ];
  } "bash ${./configure.sh} ${scripts} && touch $out";

  bootstrap-host = pkgs.runCommand "installer-bootstrap-host" {
    nativeBuildInputs = [
      pkgs.age
      pkgs.git
      pkgs.jq
      pkgs.nixfmt
      pkgs.openssh
    ];
  } "bash ${./bootstrap-host.sh} ${scripts} ${host.apps.${system}.bootstrap.program} && touch $out";
}
