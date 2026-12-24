# `<host>.local`: resolving other machines' names, and answering for this one.
{
  config,
  lib,
  options,
  ...
}:
let
  inherit (lib) mkDefault mkOption types;
  cfg = config.nixosCommon.mdns;
in
{
  options.nixosCommon.mdns = {
    enable = lib.mkEnableOption "mDNS name resolution (avahi)";
    publish = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Announce this machine and its addresses, so others reach it as
        `<hostname>.local`. Off, it only resolves: announcing costs periodic
        multicast, and describes the machine to everyone on the network.
      '';
    };
    interfaces = mkOption {
      type = types.nullOr (types.listOf types.str);
      default = null;
      example = [ "br-lan" ];
      description = ''
        The only interfaces avahi uses. null is every interface, which on a
        machine with a public or guest network announces it there too.
      '';
    };
    openFirewall = mkOption {
      type = types.bool;
      default = true;
      description = "Admit 5353/udp in the NixOS firewall.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.avahi = {
      enable = mkDefault true;
      nssmdns4 = mkDefault true;
      nssmdns6 = mkDefault true;
      openFirewall = mkDefault cfg.openFirewall;
    }
    # 26.05 still has an option per setting.
    // (
      if options.services.avahi ? settings then
        {
          settings = {
            publish = {
              disable-publishing = mkDefault (!cfg.publish);
              publish-addresses = mkDefault cfg.publish;
              publish-workstation = mkDefault cfg.publish;
            };
            server = lib.mkIf (cfg.interfaces != null) { allow-interfaces = mkDefault cfg.interfaces; };
          };
        }
      else
        {
          allowInterfaces = mkDefault cfg.interfaces;
          publish = {
            enable = mkDefault cfg.publish;
            addresses = mkDefault cfg.publish;
            workstation = mkDefault cfg.publish;
          };
        }
    );
  };
}
