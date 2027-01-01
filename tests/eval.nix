# Every module, evaluated on one nixpkgs: off changes nothing, on does what it says, and
# a host's own plain value always wins.
{
  inputs,
  nixpkgs,
  pkgs,
  self,
  ...
}:
let
  inherit (nixpkgs) lib;
  expect = import ./lib/expect.nix { inherit lib pkgs; };

  machine =
    extra:
    lib.nixosSystem {
      modules = [
        self.nixosModules.default
        {
          nixpkgs.hostPlatform = "x86_64-linux";
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "/dev/vda";
            fsType = "ext4";
          };
          swapDevices = [ { device = "/dev/vdb"; } ];
          system.stateVersion = lib.trivial.release;
        }
        extra
      ];
    };
  bare = lib.nixosSystem {
    modules = [
      {
        nixpkgs.hostPlatform = "x86_64-linux";
        boot.loader.grub.enable = false;
        fileSystems."/" = {
          device = "/dev/vda";
          fsType = "ext4";
        };
        swapDevices = [ { device = "/dev/vdb"; } ];
        system.stateVersion = lib.trivial.release;
      }
    ];
  };
  toplevel = m: m.config.system.build.toplevel.drvPath;
  refused = text: m: lib.any (a: !a.assertion && lib.hasInfix text a.message) m.config.assertions;

  everything = {
    nixosCommon = {
      console.monitor = true;
      devTools = {
        enable = true;
        ccache = true;
        containers = true;
        secretsTools = true;
      };
      mdns.enable = true;
      nix = {
        enable = true;
        background = true;
        memoryHigh = "40%";
        pinNixpkgs = "github";
        trustedUsers = [ "@wheel" ];
      };
      slim.enable = true;
      upgrade.enable = true;
    };
  };
  on = machine everything;
  c = on.config;

  # Not in `default`: it brings agenix.
  sealed = machine {
    imports = [ self.nixosModules.sealedIdentity ];
    nixosCommon.sealedIdentity.enable = true;
  };
  unsealed = machine { imports = [ self.nixosModules.sealedIdentity ]; };

  overridden = machine {
    imports = [ everything ];
    documentation.man.enable = true;
    services = {
      avahi.enable = false;
      logrotate.enable = true;
    };
    nix.gc.automatic = false;
    boot.kernel.sysctl."vm.swappiness" = 10;
    systemd.services.nix-daemon.serviceConfig.MemoryHigh = "90%";
  };
  o = overridden.config;
in
expect "nixos-common-eval-${lib.trivial.release}" {
  "sealedIdentity: agenix decrypts with the sealed identity alone, and age can make one" =
    sealed.config.age.identityPaths == [ "/var/lib/age-identity/identity.cred" ]
    && lib.hasSuffix "-sealed-age/bin/age" sealed.config.age.ageBin
    && lib.versionAtLeast sealed.pkgs.age.version "1.3";
  "sealedIdentity: off, it leaves agenix as it was" =
    toplevel unsealed == toplevel (machine {
      imports = [ inputs.agenix.nixosModules.default ];
    });
  "off, the modules change nothing" = toplevel (machine { }) == toplevel bare;
  "everything on evaluates" = lib.hasSuffix ".drv" (toplevel on);

  "slim: a mounted filesystem keeps its driver" = c.boot.supportedFilesystems.ext4;
  "slim: an unused one is dropped" = !c.boot.supportedFilesystems.zfs;
  "slim: two locales" = lib.length c.i18n.supportedLocales <= 3;
  "slim: no manual" = !c.documentation.nixos.enable;

  "console: no login prompt on it, with kmscon or without" =
    let
      kmscon =
        (machine {
          nixosCommon.console.monitor = true;
          services.kmscon.enable = true;
        }).config.systemd.services;
    in
    !c.systemd.services."autovt@tty1".enable
    && !kmscon."autovt@tty1".enable
    && !kmscon."kmsconvt@tty1".enable;

  "mdns: does not announce by default" = c.services.avahi.settings.publish.disable-publishing;

  "nix: only named users are trusted" =
    lib.sort lib.lessThan (lib.unique c.nix.settings.trusted-users) == [
      "@wheel"
      "root"
    ];
  "nix: nobody but root is trusted by default" =
    lib.unique (machine { nixosCommon.nix.enable = true; }).config.nix.settings.trusted-users
    == [ "root" ];
  "nix: Avunu's caches come with their keys, when asked for" =
    let
      settings =
        avunu:
        (machine {
          nixosCommon.nix = {
            enable = true;
            caches = { inherit avunu; };
          };
        }).config.nix.settings;
      ours = lib.filter (lib.hasInfix "cache.avunu.io/");
      named = url: lib.head (lib.splitString "?" (lib.last (lib.splitString "/" url)));
      on' = settings true;
    in
    ours (settings false).extra-substituters == [ ]
    && lib.elem "odoo-nix" (map named (ours on'.extra-substituters))
    && lib.all (url: lib.any (lib.hasPrefix "${named url}-1:") on'.extra-trusted-public-keys) (
      ours on'.extra-substituters
    );
  "nix: the optimiser also runs on battery" =
    c.systemd.services.nix-optimise.unitConfig.ConditionACPower == "";
  "nix: builds in the background yield, and unpack on disk" =
    let
      inherit (c.systemd.services) nix-daemon;
    in
    nix-daemon.serviceConfig.CPUWeight == 50
    && nix-daemon.serviceConfig.IOWeight == 50
    && nix-daemon.environment.TMPDIR == "/var/tmp";
  "nix: a GC period Nix would refuse is refused here" = refused "whole days" (machine {
    nixosCommon.nix.enable = true;
    nix.gc.options = "--delete-older-than 1w";
  });

  "zswap: a configuration that still sets ours is told of NixOS' own" =
    refused "boot.zswap"
      (machine {
        nixosCommon.zswap.enable = true;
      });

  "nix-ld: ours and nixpkgs' libraries, and none when it is off" =
    let
      names = m: map lib.getName m.config.programs.nix-ld.libraries;
      off = machine {
        nixosCommon.devTools = {
          enable = true;
          nixLd = false;
        };
      };
    in
    lib.elem "nss" (names on)
    && lib.elem "zlib" (names on)
    && !off.config.programs.nix-ld.enable
    && !lib.elem "nss" (names off);

  "upgrade: refused beside system.autoUpgrade" = refused "race" (machine {
    nixosCommon.upgrade.enable = true;
    system.autoUpgrade.enable = true;
  });
  "upgrade: metered without NetworkManager is no refusal" =
    lib.all (a: a.assertion)
      (machine {
        nixosCommon.upgrade = {
          enable = true;
          conditions.skipOnMetered = true;
        };
      }).config.assertions;

  "Determinate: the default, with our limits, NixOS' own nixpkgs, and its collector off" =
    let
      m = machine { nixosCommon.nix.enable = true; };
      c = m.config;
    in
    lib.hasPrefix "determinate-nix" c.nix.package.name
    && c.nix.settings.eval-cores == 2
    && c.environment.sessionVariables.GC_INITIAL_HEAP_SIZE == "32M"
    && c.nix.registry.nixpkgs.to.type == "path"
    && lib.elem "multi-user.target" c.systemd.services.nix-daemon.wantedBy
    && lib.hasInfix "disabled" c.environment.etc."determinate/config.json".text
    && lib.hasSuffix ".drv" (toplevel m);
  "Determinate: without a nixpkgs pin, nixpkgs is the global registry's" =
    (machine {
      nixosCommon.nix = {
        enable = true;
        pinNixpkgs = "none";
      };
    }).config.nix.registry.nixpkgs.to == {
      type = "github";
      owner = "NixOS";
      repo = "nixpkgs";
      ref = "nixpkgs-unstable";
    };
  "Determinate: turned off, by our switch or its own, it is NixOS' Nix and none of this" =
    lib.all
      (
        off:
        let
          m = machine {
            imports = [ off ];
            nixosCommon.nix.enable = true;
          };
          c = m.config;
        in
        c.nix.package == m.pkgs.nix
        && !(c.nix.settings ? eval-cores)
        && !(c.environment.sessionVariables ? GC_INITIAL_HEAP_SIZE)
        && !(c.environment.etc ? "determinate/config.json")
      )
      [
        { nixosCommon.nix.determinate.enable = false; }
        { determinate.enable = false; }
      ];

  "a host's own values win" =
    o.documentation.man.enable
    && !o.services.avahi.enable
    && o.services.logrotate.enable
    && !o.nix.gc.automatic
    && o.boot.kernel.sysctl."vm.swappiness" == 10
    && o.systemd.services.nix-daemon.serviceConfig.MemoryHigh == "90%"
    && lib.hasSuffix ".drv" (toplevel overridden);
}
