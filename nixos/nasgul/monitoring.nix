{ config, ... }:

let
  domain = "nebula.arpa";
  hostNames = builtins.attrNames config.homelab.nebula.hosts;
  hosts = port: map (host: "${host}.${domain}:${port}") hostNames;
  inherit (config.services.prometheus.exporters)
    node
    smartctl
    systemd
    ;
  inherit (config.services) cadvisor;
in
{
  services.prometheus.scrapeConfigs = [
    {
      job_name = "alertmanager";
      static_configs = [{ targets = config.homelab.alerting.alertmanagerTargets; }];
    }
    {
      # Watchdog Prometheus on angmar, which in turn watches this one
      job_name = "prometheus-angmar";
      static_configs = [{ targets = [ "${config.homelab.nebula.hosts.angmar}:9090" ]; }];
    }
    {
      job_name = "node";
      static_configs = [{ targets = hosts (toString node.port); }];
    }
    {
      job_name = "smartctl";
      static_configs = [{ targets = hosts (toString smartctl.port); }];
    }
    {
      job_name = "systemd";
      static_configs = [{ targets = hosts (toString systemd.port); }];
    }
    {
      # Host specific exporters, advertised by each host (homelab.monitoringTarget.scrapeTargets).
      # The job label comes from the target list, this name is only a fallback.
      job_name = "discovered";
      http_sd_configs = map
        (host: { url = "http://${host}.${domain}:${toString config.homelab.monitoringTarget.sdPort}/"; })
        hostNames;
    }
    {
      job_name = "cadvisor";
      static_configs = [{ targets = hosts (toString cadvisor.port); }];
      metric_relabel_configs = [
        # Keep the host root cgroup, services, scopes (incl. docker) and VMs; drop mounts, sockets, slices
        {
          source_labels = [ "id" ];
          regex = ''/|/system\.slice/(.+/)?[^/]+\.(service|scope)|/user\.slice|/machine\.slice/[^/]+'';
          action = "keep";
        }
        {
          source_labels = [ "id" ];
          regex = ''.*/([^/]+)'';
          target_label = "unit";
        }
        {
          source_labels = [ "id" ];
          regex = "/";
          target_label = "unit";
          replacement = "host";
        }
        {
          source_labels = [ "name" ];
          regex = "(.+)";
          target_label = "unit";
          replacement = "docker:$1";
        }
      ];
    }
  ];
}
