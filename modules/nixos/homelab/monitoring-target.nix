{ config, lib, pkgs, ... }:

let
  cfg = config.homelab.monitoringTarget;
  inherit (config.services.prometheus.exporters)
    node
    smartctl
    systemd
    ;
  inherit (config.services) cadvisor;
  inherit (config.homelab) logging nebula;
  listenAddress = nebula.address;
  hostName = "${config.networking.hostName}.nebula.arpa";
  # Prometheus http_sd target groups, one per job. Prometheus polls this file, so
  # adding an exporter needs a deploy of this host only, not of the monitoring host.
  targetsJson = pkgs.writeText "prometheus-targets.json" (builtins.toJSON
    (lib.mapAttrsToList
      (job: target: {
        targets = [ "${hostName}:${toString target.port}" ];
        labels = {
          inherit job;
          __metrics_path__ = target.metricsPath;
        } // lib.mapAttrs' (name: lib.nameValuePair "__param_${name}") target.params;
      })
      cfg.scrapeTargets));
  ports = [
    node.port
    smartctl.port
    systemd.port
    cadvisor.port
    cfg.sdPort
  ] ++ lib.mapAttrsToList (_: target: target.port) cfg.scrapeTargets;
in
{
  options.homelab.monitoringTarget = with lib; {
    enable = mkEnableOption "monitoringTarget";
    sdPort = mkOption {
      type = types.port;
      default = 9099;
      description = "Port serving this host's prometheus http_sd target list";
    };
    scrapeTargets = mkOption {
      description = "Host specific exporters advertised to prometheus via http_sd, keyed by job name";
      default = { };
      type = types.attrsOf (types.submodule {
        options = {
          port = mkOption { type = types.port; };
          metricsPath = mkOption {
            type = types.str;
            default = "/metrics";
          };
          params = mkOption {
            # http_sd passes params as __param_<name> labels: a single value each
            type = types.attrsOf types.str;
            default = { };
          };
        };
      });
    };
  };

  config = lib.mkIf cfg.enable {
    services = {
      prometheus.exporters = {
        node = {
          enable = true;
          inherit listenAddress;
          enabledCollectors = [ "systemd" ];
          disabledCollectors = [ "btrfs" "mdadm" "selinux" "xfs" ];
        };
        smartctl = {
          enable = true;
          inherit listenAddress;
        };
        systemd = {
          enable = true;
          inherit listenAddress;
        };
      };
      # Per systemd unit / docker container CPU, memory, IO and pressure
      cadvisor = {
        enable = true;
        inherit listenAddress;
        port = 9338;
        extraOptions = [
          "--docker_only=false"
          "--store_container_labels=false"
          "--housekeeping_interval=15s"
          "--enable_metrics=cpu,memory,diskIO,pressure,oom_event"
        ];
      };
      # Ship the journal to VictoriaLogs on nasgul
      journald.upload = {
        enable = true;
        settings.Upload.URL = "http://${nebula.hosts.nasgul}:${toString logging.port}/insert/journald";
      };
      nebula.networks.homelab.firewall = {
        inbound = map (port: { proto = "tcp"; inherit port; group = "prometheus"; }) ports;
      };
    };
    systemd.services = {
      cadvisor.serviceConfig = {
        Restart = "on-failure";
        RestartSec = 10;
      };
      prometheus-sd = {
        description = "Prometheus http_sd target list";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.darkhttpd}/bin/darkhttpd ${targetsJson} --single-file --no-keepalive"
            + " --addr ${listenAddress} --port ${toString cfg.sdPort}";
          # Binding to the nebula address fails until the interface is up
          Restart = "on-failure";
          RestartSec = 10;
          DynamicUser = true;
          MemoryMax = "16M";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateDevices = true;
          NoNewPrivileges = true;
        };
      };
    };
    networking.firewall.interfaces."nebula.homelab".allowedTCPPorts = ports;
  };
}
