# Developer tools, direnv, and what unpatched binaries need to run.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkDefault mkOption types;
  common = import ./common.nix { inherit lib pkgs; };
  cfg = config.nixosCommon.devTools;

  # What prebuilt binaries ask for, besides nixpkgs' own list (which has zlib, openssl, curl
  # and the C++ runtime): interpreters and wheels that uv, setup-python and node-gyp download,
  # and the browsers Playwright and Electron bring. A host adds its own to
  # `programs.nix-ld.libraries`.
  libraries = [
    pkgs.expat
    pkgs.gdbm
    pkgs.icu
    pkgs.keyutils
    pkgs.krb5
    pkgs.libffi
    pkgs.libuuid
    pkgs.libxcrypt-legacy
    pkgs.libxslt
    pkgs.libyaml
    pkgs.ncurses
    pkgs.readline
    pkgs.sqlite

    pkgs.alsa-lib
    pkgs.at-spi2-core
    pkgs.cairo
    pkgs.cups
    pkgs.dbus
    pkgs.fontconfig
    pkgs.freetype
    pkgs.gdk-pixbuf
    pkgs.glib
    pkgs.gtk3
    pkgs.harfbuzz
    pkgs.libGL
    pkgs.libdrm
    pkgs.libgbm
    pkgs.libnotify
    pkgs.libx11
    pkgs.libxcb
    pkgs.libxcomposite
    pkgs.libxcursor
    pkgs.libxdamage
    pkgs.libxext
    pkgs.libxfixes
    pkgs.libxi
    pkgs.libxkbcommon
    pkgs.libxrandr
    pkgs.libxrender
    pkgs.libxscrnsaver
    pkgs.libxshmfence
    pkgs.libxtst
    pkgs.nspr
    pkgs.nss
    pkgs.pango
  ];
in
{
  options.nixosCommon.devTools = common.options // {
    nixLd = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Let dynamically linked binaries not built for NixOS run (nix-ld), with the libraries
        that downloaded toolchains and browsers need.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = common.packages cfg ++ [
      pkgs.nixos-container
      pkgs.tzdata
    ];
    programs = {
      direnv = {
        enable = mkDefault true;
        enableBashIntegration = mkDefault true;
        inherit (common) direnvrcExtra;
        nix-direnv.enable = mkDefault true;
        # Keeps the garbage collector off environments in use, and drops the stale ones.
        angrr = {
          enable = mkDefault true;
          autoUse = mkDefault true;
        };
      };
      git.enable = mkDefault true;
      nix-ld = lib.mkIf cfg.nixLd {
        enable = mkDefault true;
        inherit libraries;
      };
    };
  };
}
