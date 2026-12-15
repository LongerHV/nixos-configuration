{ pkgs, config, ... }:

let
  mqttPort = 1883;
  # matter-server spawns chip-ota-provider-app without arguments, so we wrap it
  # to inject --interface-id so the OTA provider advertises on vlan20 (where
  # Matter devices live) rather than eth0 (the auto-detected primary interface).
  chip-ota-provider-vlan20 = pkgs.writeShellScriptBin "chip-ota-provider-app" ''
    exec ${pkgs.chip-ota-provider}/bin/chip-ota-provider-app --interface-id vlan20 "$@"
  '';
in
{
  homelab.traefik.services.matter.port = config.services.matter-server.port;

  networking.firewall = {
    allowedTCPPorts = [ mqttPort ]; # MQTT - also needed from LAN
    interfaces.vlan20 = {
      allowedUDPPortRanges = [{ from = 32768; to = 60999; }]; # Matter ephemeral UDP
    };
  };
  services = {
    # MQTT Broker for Valetudo
    mosquitto = {
      enable = true;
      listeners = [
        {
          port = mqttPort;
          users = {
            valetudo = {
              passwordFile = config.age.secrets.mqtt_valetudo_password.path;
              acl = [ "readwrite #" ];
            };
          };
        }
      ];
    };

    avahi = {
      enable = true;
      nssmdns4 = true;
      nssmdns6 = true;
      publish = {
        enable = true;
        addresses = true;
        domain = true;
        hinfo = true;
        userServices = true;
        workstation = true;
      };
      allowInterfaces = [ "eth0" "vlan20" ];
      openFirewall = true;
    };

    matter-server = {
      enable = true;
      extraArgs = {
        # Required for commissioning (requires internet access on vlan20 as well)
        primary-interface = "vlan20";
        # /data is symlinked to the state dir; /updates (cwd-relative default) is read-only in the sandbox
        ota-provider-dir = "/data/updates";
        # Home Assistant connects over loopback, browsers via Traefik.
        listen-address = "127.0.0.1";
      };
    };
    home-assistant = {
      enable = true;
      # The in-process ha-mcp server (ha_mcp_tools) requires HA >= 2026.8
      package = pkgs.unstable.home-assistant;
      extraPackages = ps: with ps; [
        psycopg2
        # HA runs with --skip-pip, so ha_mcp_tools uses this package instead
        # of installing ha-mcp at runtime
        ha-mcp
      ];
      extraComponents = [
        # Components required to complete the onboarding
        "analytics"
        "google_translate"
        "met"
        "radio_browser"
        "shopping_list"
        # Recommended for fast zlib compression
        "isal"

        "matter"
        "mqtt"
        "thread"
        "otbr"
        "esphome"
        "backblaze_b2"
      ];
      # Must match the Home Assistant package set
      customComponents = with pkgs.unstable.home-assistant-custom-components; [
        auth_oidc
        ha_mcp_tools
        # Klipper on smaug; nasgul's LAN address is a moonraker trusted client
        # Marked broken only because its own tests fail with HA >= 2026.9
        # (https://github.com/marcolivierarsenault/moonraker-home-assistant/issues/789).
        # 1.14.0 fixes them but needs moonraker-api 4.x, which nixpkgs lacks.
        (moonraker.overrideAttrs (old: {
          doInstallCheck = false;
          meta = old.meta // { broken = false; };
        }))
      ];
      config = {
        default_config = { };
        homeassistant = {
          internal_url = "https://hass.${config.homelab.domain}";
        };
        discovery = {
          ignore = [
            { platform = "cast"; }
            { platform = "ipp"; }
            { platform = "androidtv_remote"; }
          ];
        };
        http = {
          server_host = [ "127.0.0.1" ];
          trusted_proxies = [ "127.0.0.1" ];
          use_x_forwarded_for = true;
        };
        recorder.db_url = "postgresql://@/hass";
        "automation ui" = "!include automations.yaml";
        auth_oidc = {
          client_id = "hass";
          client_secret = "!env_var HASS_OIDC_SECRET";
          discovery_url = "https://auth.${config.homelab.domain}/.well-known/openid-configuration";
          # features.automatic_user_linking = true; # Use only for initial setup to link first (admin) user created by HASS
        };
      };
    };
    postgresql = {
      ensureDatabases = [ "hass" ];
      ensureUsers = [{
        name = "hass";
        ensureDBOwnership = true;
      }];
    };
  };
  age = {
    secrets.hass_environment.file = ../../../secrets/hass_environment.age;
    secrets.mqtt_valetudo_password.file = ../../../secrets/mqtt_valetudo_password.age;
  };
  systemd = {
    services = {
      home-assistant.serviceConfig.EnvironmentFile = config.age.secrets.hass_environment.path;
      matter-server.path = [ chip-ota-provider-vlan20 ];
      matter-server.serviceConfig = {
        BindReadOnlyPaths = [ "/etc/ssl/certs/ca-certificates.crt" ];
        Environment = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt" ];
      };
    };
    tmpfiles.rules = [
      "f ${config.services.home-assistant.configDir}/automations.yaml 0644 hass hass"
    ];
  };
  homelab.traefik.services.hass.port = config.services.home-assistant.config.http.server_port;
}
