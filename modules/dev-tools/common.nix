# What every machine people develop on has, NixOS and macOS alike.
{ lib, pkgs }:
let
  inherit (lib) mkOption types;
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
in
{
  options = {
    enable = lib.mkEnableOption "the shared developer tools";
    node.package = mkOption {
      type = types.nullOr types.package;
      default = pkgs.nodejs_latest;
      defaultText = lib.literalExpression "pkgs.nodejs_latest";
      description = "Node.js, or null for none.";
    };
    python.packages = mkOption {
      type = types.functionTo (types.listOf types.package);
      default = _: [ ];
      defaultText = lib.literalExpression "ps: [ ]";
      example = lib.literalExpression "ps: [ ps.pip ]";
      description = "Python packages besides black, flake8, isort, pandas and requests.";
    };
    python.pandas = mkOption {
      type = types.bool;
      default = true;
      description = "Have pandas in it, which brings NumPy and BLAS: 300 MB.";
    };
    ccache = mkOption {
      type = types.bool;
      default = false;
      description = "Install ccache.";
    };
    containers = mkOption {
      type = types.bool;
      default = false;
      description = "Install the podman and compose commands. It does not set up a container engine.";
    };
    secretsTools = mkOption {
      type = types.bool;
      default = false;
      description = "Install agenix (ragenix) and rage, for repositories that hold secrets.";
    };
  };

  packages =
    cfg:
    [
      (pkgs.python3.withPackages (
        ps:
        [
          ps.black
          ps.flake8
          ps.isort
          ps.requests
        ]
        ++ lib.optional cfg.python.pandas ps.pandas
        ++ cfg.python.packages ps
      ))
      # On the Nix the machine runs, from PATH: another version may not know its settings.
      (pkgs.writeShellScriptBin "devsh" ''exec nix develop --no-pure-eval "$@"'')
      pkgs.bun
      pkgs.cmake
      pkgs.curl
      pkgs.gh
      pkgs.git
      pkgs.gnumake
      pkgs.nano
      pkgs.nixfmt
      pkgs.prek
      pkgs.wget
    ]
    ++ lib.optional (cfg.node.package != null) cfg.node.package
    ++ lib.optional cfg.ccache pkgs.ccache
    ++ lib.optionals cfg.containers (
      [
        pkgs.docker-compose
        pkgs.podman-compose
      ]
      ++ (
        if isDarwin then
          [
            pkgs.docker-client
            pkgs.podman
          ]
        else
          [ pkgs.podman-tui ]
      )
    )
    ++ lib.optionals cfg.secretsTools [
      pkgs.rage
      pkgs.ragenix
    ];

  # nix-direnv 3.2.0 (nix-community/nix-direnv#786): loading a cached shell touches
  # .direnv/flake-profile-*, which includes the file direnv watches. Every load then
  # invalidates every other terminal and editor on the same .envrc, without end. Fixed on
  # its master (#790) and not released. Redefining the function after nix-direnv is sourced
  # is enough. Patching the package is not possible: its direnvrc is resholved first.
  direnvrcExtra = lib.optionalString (lib.versionAtLeast "3.2.0" pkgs.nix-direnv.version) ''
    _nix_refresh_gcroots() { :; }
  '';
}
