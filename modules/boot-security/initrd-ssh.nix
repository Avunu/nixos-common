# SSH in the initrd: how an operator reaches the passphrase prompt of a machine nobody sits at.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.nixosCommon.bootSecurity;
  ssh = cfg.initrdSsh;
  haveNicModules = options.nixosCommon.bootSecurity.initrdSsh.network.kernelModules.isDefined;
in
{
  options.nixosCommon.bootSecurity = {
    initrdSsh = {
      enable = lib.mkEnableOption "SSH in the initrd, for typing the recovery key from elsewhere";
      port = mkOption {
        type = types.port;
        default = 2222;
        description = "Not 22, so the initrd's host key never collides with the running system's in known_hosts.";
      };
      hostKeyPath = mkOption {
        type = types.str;
        default = "/var/lib/initrd-ssh/ssh_host_ed25519_key";
        description = "Read by the bootloader installer at every new generation, so it must exist on the root.";
      };
      hybridHostKeyPath = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/var/lib/initrd-ssh/ssh_host_mldsa44_ed25519_key";
        description = "An ssh-mldsa44-ed25519 host key beside the ed25519 one. Like hostKeyPath, it must be on the root before a generation that names it is installed.";
      };
      authorizedKeys = mkOption {
        type = types.nonEmptyListOf types.str;
        description = "Operators' SSH public keys.";
      };
      kexAlgorithms = mkOption {
        type = types.listOf types.str;
        default = [
          "mlkem768x25519-sha256"
          "sntrup761x25519-sha512"
          "sntrup761x25519-sha512@openssh.com"
        ];
        description = ''
          Key exchange the initrd's sshd accepts: post-quantum hybrids only. nixpkgs gives the
          initrd the running system's setting, so this is that setting's default.
        '';
      };
      network = {
        wan = {
          interface = mkOption {
            type = types.str;
            description = "Public NIC.";
          };
          address4 = mkOption {
            type = types.str;
            description = "Public address, as a /32 with an on-link gateway.";
          };
          gateway4 = mkOption {
            type = types.str;
            description = "On-link gateway for address4.";
          };
        };
        kernelModules = mkOption {
          type = types.nonEmptyListOf types.str;
          description = "NIC drivers for the initrd. Hardware-specific and not detectable at eval.";
        };
      };
    };
    install = {
      hostKeyFile = mkOption {
        type = types.str;
        description = "Where the install finds the initrd's SSH host key.";
      };
      hybridHostKeyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Where the install finds the ssh-mldsa44-ed25519 host key, when initrdSsh.hybridHostKeyPath is set.";
      };
    };
  };

  config = lib.mkIf (cfg.enable && ssh.enable) {
    assertions = [
      {
        assertion = ssh.hybridHostKeyPath == null || cfg.install.hybridHostKeyFile != null;
        message = "nixosCommon.bootSecurity: initrdSsh.hybridHostKeyPath is set and install.hybridHostKeyFile is not: an install would leave the root without the key every new generation's initrd is built with.";
      }
      {
        assertion = config.boot.initrd.network.flushBeforeStage2;
        message = "nixosCommon.bootSecurity: flushBeforeStage2 has to stay on, or initrd addresses reach stage 2.";
      }
      {
        # Without these the initrd would have no network and nothing else would say so.
        assertion = haveNicModules;
        message = "nixosCommon.bootSecurity: initrdSsh.network.kernelModules must be set.";
      }
    ];

    # The host key is an initrd secret.
    boot.loader.supportsInitrdSecrets = true;

    boot.initrd = {
      availableKernelModules = lib.mkIf haveNicModules ssh.network.kernelModules;
      systemd = {
        initrdBin = [ pkgs.iproute2 ];
        # A /32 and an on-link gateway. Nothing in the unlock uses the network, so nothing waits
        # for it.
        network = {
          enable = true;
          networks."30-wan" = {
            matchConfig.Name = ssh.network.wan.interface;
            address = [ "${ssh.network.wan.address4}/32" ];
            routes = [
              {
                Gateway = ssh.network.wan.gateway4;
                GatewayOnLink = true;
              }
            ];
            networkConfig.LinkLocalAddressing = "no";
            linkConfig.RequiredForOnline = "no";
          };
        };
      };
      network = {
        enable = true;
        flushBeforeStage2 = true;
        ssh = {
          enable = true;
          inherit (ssh) port authorizedKeys;
          hostKeys = lib.optional (ssh.hybridHostKeyPath != null) ssh.hybridHostKeyPath ++ [
            ssh.hostKeyPath
          ];
        };
      };
    };

    services.openssh.settings.KexAlgorithms = lib.mkDefault ssh.kexAlgorithms;
  };
}
