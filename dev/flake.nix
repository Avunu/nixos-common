{
  description = "What only nixos-common's own checks need";

  inputs = {
    # The stable release host-little_cocalico runs: the modules must evaluate there too.
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.11";
    nix-darwin.url = "github:nix-darwin/nix-darwin/master";
    determinate.url = "github:DeterminateSystems/determinate";
  };

  outputs = _: { };
}
