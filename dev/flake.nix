{
  description = "What only nixos-common's own checks need";

  inputs = {
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "";
    };
    # The latest stable release: the modules must evaluate there as well as on unstable.
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.11";
    nix-darwin.url = "github:nix-darwin/nix-darwin/master";
    determinate.url = "github:DeterminateSystems/determinate";
  };

  outputs = _: { };
}
