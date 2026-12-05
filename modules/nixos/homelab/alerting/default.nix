{ config, lib, pkgs, ... }:

let
  hl = config.homelab;
  cfg = hl.alerting;
  inherit (hl) nebula;
  amPort = 9093;
  clusterPort = 9094;
  receiverPort = 9088;
  amConfig = config.services.prometheus.alertmanager.configuration;
  # Critical alerts must reach ntfy AND Matrix (see routeCheck)
  bySeverity = [
    {
      matchers = [ ''severity="critical"'' ];
      receiver = "ntfy";
      continue = true;
    }
    { receiver = "matrix"; }
  ];
  otherPeers = lib.filter (peer: peer != config.networking.hostName) cfg.peers;

  # JSON is valid YAML; the token placeholder is replaced at service start
  receiverConfig = pkgs.writeText "matrix-alertmanager-receiver.yaml" (builtins.toJSON {
    http = {
      address = "127.0.0.1";
      port = receiverPort;
      # Scraped by the local Prometheus, see receiver-rule.nix
      metrics-enabled = true;
    };
    matrix = {
      homeserver-url = "https://matrix.${hl.domain}";
      user-id = "@alerts:matrix.${hl.domain}";
      access-token = "@MATRIX_ACCESS_TOKEN@";
      room-mapping.homelab = cfg.matrixRoom;
    };
    templating = {
      computed-values = [
        { values.color = "white"; }
        { values.color = "orange"; when-matching-labels.severity = "warning"; }
        { values.color = "red"; when-matching-labels.severity = "critical"; }
        { values.color = "limegreen"; when-matching-status = "resolved"; }
      ];
      firing-template = ''
        <p><strong><font color="{{ .ComputedValues.color }}">{{ .Alert.Status | ToUpper }}</font></strong>
        {{ .Alert.Labels.alertname }}{{ if .Alert.Labels.severity }} ({{ .Alert.Labels.severity }}){{ end }}:
        {{ if .Alert.Annotations.summary }}{{ .Alert.Annotations.summary }}{{ else }}{{ .Alert.Labels.instance }}{{ end }}
        — <a href="{{ .SilenceURL }}">Silence</a></p>'';
    };
  });

  # Critical alerts must reach ntfy AND Matrix: a matching child route with
  # `continue` does not fall back to the parent receiver, so Matrix needs its own
  # catch-all child after the ntfy one.
  routeCheck = pkgs.runCommand "alertmanager-route-check"
    { nativeBuildInputs = [ pkgs.jq ]; } ''
    jq -e '
      def bySeverity: length == 2
        and .[0].matchers == ["severity=\"critical\""]
        and .[0].receiver == "ntfy"
        and .[0].continue == true
        and .[1].receiver == "matrix"
        and (.[1].matchers // [] | length) == 0;
      (.route.routes | length) == 3
      # Print outcomes persist until the next print: do not repeat them
      and .route.routes[0].matchers == ["alertname=~\"PrintFailed|PrintCancelled\""]
      and .route.routes[0].repeat_interval == "8760h"
      and (.route.routes[0].continue // false) == false
      and (.route.routes[0].routes | bySeverity)
      and (.route.routes[1:] | bySeverity)
    ' ${pkgs.writeText "alertmanager.json" (builtins.toJSON amConfig)}
    touch $out
  '';
in
{
  options.homelab.alerting = with lib; {
    enable = mkEnableOption "alerting";
    peers = mkOption {
      type = types.listOf types.str;
      default = [ "nasgul" "angmar" ];
      description = "Hosts running a clustered Alertmanager";
    };
    alwaysOnHosts = mkOption {
      type = types.listOf types.str;
      default = [ "nasgul" "angmar" "smaug" "anarion" "isildur" ];
      description = "Hosts expected to be up at all times; them going down is critical";
    };
    matrixRoom = mkOption {
      type = types.str;
      default = "!wlGeI-sTV233yywO8HiARDUm2OQV1CItKrrwNEHBOIg";
    };
    alertmanagerTargets = mkOption {
      readOnly = true;
      default = map (peer: "${nebula.hosts.${peer}}:${toString amPort}") cfg.peers;
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = nebula.enable;
      message = "homelab.alerting requires homelab.nebula for clustering and scraping";
    }];

    system.checks = [ routeCheck ];

    age.secrets.alerting_env.file = ../../../../secrets/alerting_env.age;

    services = {
      # Every alerting host also runs a Prometheus (main or watchdog)
      prometheus.scrapeConfigs = [{
        job_name = "matrix-receiver";
        static_configs = [{
          targets = [ "127.0.0.1:${toString receiverPort}" ];
          labels.host = config.networking.hostName;
        }];
      }];

      prometheus.alertmanager = {
        enable = true;
        listenAddress = nebula.address;
        port = amPort;
        webExternalUrl = "http://${nebula.address}:${toString amPort}";
        environmentFile = config.age.secrets.alerting_env.path;
        # The module appends :9094 to each peer
        clusterPeers = map (peer: nebula.hosts.${peer}) otherPeers;
        extraFlags = [ "--cluster.listen-address=${nebula.address}:${toString clusterPort}" ];
        configuration = {
          route = {
            receiver = "matrix";
            group_by = [ "alertname" "instance" ];
            group_wait = "30s";
            repeat_interval = "12h";
            routes = [
              {
                # Klipper keeps error/cancelled until the next print, which can be
                # days: notify once instead of every 12h. Effectively capped by the
                # notification log retention (5 days).
                matchers = [ ''alertname=~"PrintFailed|PrintCancelled"'' ];
                repeat_interval = "8760h";
                routes = bySeverity;
              }
            ] ++ bySeverity;
          };
          receivers = [
            {
              name = "matrix";
              webhook_configs = [{
                url = "http://127.0.0.1:${toString receiverPort}/alerts/homelab";
                send_resolved = true;
              }];
            }
            {
              name = "ntfy";
              webhook_configs = [{
                # $NTFY_TOPIC is substituted from environmentFile by the module's envsubst
                url = "https://ntfy.sh/$NTFY_TOPIC?template=alertmanager&priority=urgent";
                send_resolved = false;
              }];
            }
          ];
        };
      };

      nebula.networks.homelab.firewall.inbound =
        [{ port = amPort; proto = "tcp"; group = "prometheus"; }]
        ++ lib.concatMap
          (host: [
            { port = amPort; proto = "tcp"; inherit host; }
            { port = clusterPort; proto = "tcp"; inherit host; }
            { port = clusterPort; proto = "udp"; inherit host; }
            # Gossip packets (up to 1400 B) exceed nebula's 1300 MTU; later IP
            # fragments carry no port and only match a "fragment" rule
            { port = "fragment"; proto = "any"; inherit host; }
          ])
          otherPeers;
    };

    networking.firewall.interfaces."nebula.homelab" = {
      allowedTCPPorts = [ amPort clusterPort ];
      allowedUDPPorts = [ clusterPort ];
    };

    systemd.services = {
      # Binds to the nebula address, which only exists once the tunnel is up
      alertmanager = {
        after = [ "nebula@homelab.service" ];
        wants = [ "nebula@homelab.service" ];
        # Upstream already sets Restart=always
        serviceConfig.RestartSec = 10;
      };

      matrix-alertmanager-receiver = {
        description = "Forward Alertmanager webhooks to Matrix";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        script = ''
          # Literal placeholder swap: envsubst would also eat `$x` in Go templates
          template=$(< ${receiverConfig})
          printf '%s' "''${template//@MATRIX_ACCESS_TOKEN@/"$MATRIX_ACCESS_TOKEN"}" \
            > "$RUNTIME_DIRECTORY/config.yaml"
          exec ${lib.getExe pkgs.matrix-alertmanager-receiver} \
            --config-path "$RUNTIME_DIRECTORY/config.yaml"
        '';
        serviceConfig = {
          EnvironmentFile = config.age.secrets.alerting_env.path;
          RuntimeDirectory = "matrix-alertmanager-receiver";
          RuntimeDirectoryMode = "0700";
          Restart = "on-failure";
          RestartSec = 10;
          DynamicUser = true;
          CapabilityBoundingSet = [ "" ];
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
          MemoryDenyWriteExecute = true;
          LockPersonality = true;
          SystemCallFilter = [ "@system-service" ];
        };
      };
    };
  };
}
