# A compressor the kernel has only as a module, as 6.18 has lz4, fails the build and says why.
{
  inputs,
  pkgs,
  self,
  ...
}:
let
  inherit (inputs.nixpkgs) lib;
  system = lib.nixosSystem {
    modules = [
      self.nixosModules.zswap
      {
        nixpkgs.hostPlatform = "x86_64-linux";
        boot.kernelPackages = pkgs.linuxPackages_6_18;
        swapDevices = [ { device = "/dev/vdb"; } ];
        nixosCommon.zswap = {
          enable = true;
          compressor = "lz4";
        };
      }
    ];
  };
  check = lib.findFirst (
    d: d.name == "check-zswap-compressor"
  ) (throw "no check") system.config.system.checks;
  failed = pkgs.testers.testBuildFailure check;
in
pkgs.runCommand "zswap-refusal" { } ''
  grep -q 'only as a module' ${failed}/testBuildFailure.log
  grep -q zstd ${failed}/testBuildFailure.log
  touch $out
''
