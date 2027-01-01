# The project the offline-install checks install: a real mkProject call around the smallest
# machine that boots, so the checks spend their time on the installer.
{ inputs, self }:
self.lib.mkProject {
  inherit self;
  inherit (inputs) nixpkgs;
  system = "x86_64-linux";
  installModules = [
    inputs.disko.nixosModules.disko
    ./machine.nix
  ];
  optionRoots = [ "testMachine" ];
  flakeStyle = "local";
  upstream = "github:Avunu/nixos-common";
  guidedPrompts = [ "hostName" ];
}
