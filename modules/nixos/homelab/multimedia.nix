{ config, lib, pkgs, ... }:

let
  hl = config.homelab;
  cfg = hl.multimedia;
in
{
  options.homelab.multimedia = with lib; {
    enable = mkEnableOption "multimedia";
    deluge = {
      interface = mkOption {
        type = types.nullOr types.str;
        default = null;
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Sonarr requires EOL .NET 6.0 - https://github.com/NixOS/nixpkgs/issues/360592
    nixpkgs.config.permittedInsecurePackages = [
      "dotnet-sdk-6.0.428"
      "aspnetcore-runtime-6.0.36"
    ];

    users.groups.multimedia = { };
    users.users."${config.mySystem.user}".extraGroups = [ "multimedia" ];

    systemd.tmpfiles.rules = [
      "d ${config.homelab.storage}/media 0770 - multimedia - -"
    ];

    homelab.traefik = {
      enable = true;
      services = {
        jellyfin.port = 8096;
        sonarr.port = 8989;
        radarr.port = 7878;
        prowlarr.port = 9696;
        readarr.port = 8787;
        bazarr.port = config.services.bazarr.listenPort;
        deluge.port = config.services.deluge.web.port;
      };

    };

    services = {
      jellyfin = {
        enable = true;
        package = pkgs.jellyfin;
        group = "multimedia";
      };
      # Everything here is reached through Traefik only: bind to loopback.
      sonarr = { enable = true; group = "multimedia"; settings.server.bindaddress = "127.0.0.1"; };
      radarr = { enable = true; group = "multimedia"; settings.server.bindaddress = "127.0.0.1"; };
      bazarr = { enable = true; group = "multimedia"; };
      readarr = { enable = true; group = "multimedia"; settings.server.bindaddress = "127.0.0.1"; };
      prowlarr = { enable = true; settings.server.bindaddress = "127.0.0.1"; };
      deluge = {
        enable = true;
        group = "multimedia";
        web.enable = true;
        dataDir = "${config.homelab.storage}/media/torrent";
        declarative = true;
        config = {
          enabled_plugins = [ "Label" ];
        } // (lib.optionalAttrs (cfg.deluge.interface != null) {
          outgoing_interface = cfg.deluge.interface;
        });
        authFile = pkgs.writeTextFile {
          name = "deluge-auth";
          text = ''
            localclient::10
          '';
        };
      };
    };

    systemd.services = {
      # Bazarr has no CLI flag for the bind address; Dynaconf lets
      # DYNACONF_<SECTION>__<KEY> override config.yaml.
      bazarr.environment.DYNACONF_GENERAL__IP = "127.0.0.1";

      # The module has no interface option for the WebUI.
      delugeweb.serviceConfig.ExecStart = lib.mkForce ''
        ${config.services.deluge.package}/bin/deluge-web \
          --do-not-daemonize \
          --config ${config.services.deluge.dataDir}/.config/deluge \
          --interface 127.0.0.1 \
          --port ${toString config.services.deluge.web.port}
      '';

      # Jellyfin keeps its bind address (LocalNetworkAddresses) in the mutable
      # network.xml, which it creates on first start; pin it before each start.
      jellyfin.preStart = ''
        f=${config.services.jellyfin.configDir}/network.xml
        if [ -f "$f" ]; then
          ${pkgs.xmlstarlet}/bin/xmlstarlet ed -L \
            -d '/NetworkConfiguration/LocalNetworkAddresses' \
            -s '/NetworkConfiguration' -t elem -n LocalNetworkAddresses \
            -s '/NetworkConfiguration/LocalNetworkAddresses' -t elem -n string -v 127.0.0.1 \
            "$f"
        fi
      '';
    };
  };
}
