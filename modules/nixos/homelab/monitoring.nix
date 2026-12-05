{ config, lib, pkgs, ... }:

let
  hl = config.homelab;
  cfg = hl.monitoring;
  inherit (config.services) prometheus grafana;
  inherit (hl) alerting;

  rulesFile = pkgs.writeText "homelab-alerts.json" (builtins.toJSON
    (import ./alerting/rules.nix { inherit lib; inherit (alerting) alwaysOnHosts; }));
  promtool = import ./alerting/promtool.nix { inherit pkgs; };
  rulesTest = promtool.ruleCheck "homelab" rulesFile
    (import ./alerting/rules-test.nix { inherit (promtool) case; });
in
{
  options.homelab.monitoring = with lib; {
    enable = mkEnableOption "monitoring";
  };

  config = lib.mkIf cfg.enable {
    system.checks = lib.optional alerting.enable rulesTest;

    homelab = {
      traefik = {
        enable = true;
        services.grafana = { port = grafana.settings.server.http_port; };
        services.prometheus = {
          host = hl.nebula.address;
          inherit (prometheus) port;
        };
      };
    };
    services = {
      grafana = {
        enable = true;
        declarativePlugins = with pkgs.grafanaPlugins; [ grafana-piechart-panel ];
        settings = {
          server = {
            domain = "grafana.${hl.domain}";
            root_url = "https://grafana.${hl.domain}";
            http_port = 3001;
          };
          analytics = {
            reporting_enabled = false;
            check_for_updates = false;
            check_for_plugin_updates = false;
          };
          security = {
            admin_user = "admin";
            admin_password = "$__env{GRAFANA_ADMIN_PASSWORD}";
            # Old nixpkgs default; rotate with grafana-secretkey-rotation-tool if needed
            secret_key = "SW2YcwTIb9zpOOhoPsMm";
            disable_gravatar = true;
          };
          panels.disable_sanitize_html = true;
          "auth.generic_oauth" = {
            enabled = true;
            name = "Authelia";
            client_id = "grafana";
            client_secret = "$__env{GRAFANA_OIDC_SECRET}";
            scopes = "openid profile email groups";
            auth_url = "https://auth.${hl.domain}/api/oidc/authorization";
            token_url = "https://auth.${hl.domain}/api/oidc/token";
            api_url = "https://auth.${hl.domain}/api/oidc/userinfo";
            use_pkce = true;
            groups_attribute_path = "groups";
            role_attribute_path = "contains(groups[*], 'admin') && 'Admin' || 'Viewer'";
            allow_sign_up = true;
            email_attribute_path = "email";
            name_attribute_path = "name";
            login_attribute_path = "preferred_username";
          };
        };
        provision = {
          datasources.settings.datasources = [{
            name = "Prometheus";
            type = "prometheus";
            uid = "PBFA97CFB590B2093";
            access = "proxy";
            url = "http://${prometheus.listenAddress}:${builtins.toString prometheus.port}";
            isDefault = true;
            editable = false;
            # No `version`: Grafana silently skips provisioning updates unless it is
            # higher than the stored one, so a pinned version freezes changes.
            # Match the prometheus scrape interval so $__rate_interval spans enough samples
            jsonData.timeInterval = "1m";
          }];
          dashboards.settings.providers = [
            {
              name = "system";
              options.path = ./dashboards/node.json;
            }
            {
              name = "services";
              options.path = ./dashboards/cadvisor.json;
            }
          ];
        };
      };
      prometheus = {
        enable = true;
        # On nebula so angmar's watchdog Prometheus can scrape it
        listenAddress = hl.nebula.address;
        retentionTime = "30d";
        ruleFiles = lib.optional alerting.enable rulesFile;
        alertmanagers = lib.optional alerting.enable {
          static_configs = [{ targets = alerting.alertmanagerTargets; }];
        };
      };
      nebula.networks.homelab.firewall.inbound = [
        { inherit (prometheus) port; proto = "tcp"; host = "angmar"; }
      ];
    };

    networking.firewall.interfaces."nebula.homelab".allowedTCPPorts = [ prometheus.port ];

    # Binds to the nebula address, which only exists once the tunnel is up
    systemd.services.prometheus = {
      after = [ "nebula@homelab.service" ];
      wants = [ "nebula@homelab.service" ];
    };
    networking.hosts."127.0.0.1" = map (subdomain: "${subdomain}.${hl.domain}") [
      "traefik-metrics"
    ];

    # Grafana OIDC environment
    age.secrets.grafana_environment.file = ../../../secrets/grafana_environment.age;
    systemd.services.grafana.serviceConfig.EnvironmentFile = config.age.secrets.grafana_environment.path;
  };
}
