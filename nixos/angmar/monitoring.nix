# Watchdog Prometheus: only watches nasgul's main Prometheus and both
# Alertmanagers, so a dead nasgul still gets reported (nasgul watches back).
{ config, lib, pkgs, ... }:

let
  inherit (config.homelab) nebula alerting;
  port = 9090;
  promtool = import ../../modules/nixos/homelab/alerting/promtool.nix { inherit pkgs; };
  inherit (promtool) case;

  rules = {
    groups = [{
      name = "watchdog";
      rules = [
        {
          alert = "NasgulPrometheusDown";
          expr = ''up{job="prometheus-nasgul"} == 0'';
          for = "5m";
          labels.severity = "critical";
          annotations.summary = "Main Prometheus on nasgul ({{ $labels.instance }}) is unreachable";
        }
        {
          alert = "AlertmanagerDown";
          expr = ''up{job="alertmanager"} == 0'';
          for = "5m";
          labels.severity = "critical";
          annotations.summary = "Alertmanager on {{ $labels.instance }} is unreachable";
        }
        (import ../../modules/nixos/homelab/alerting/receiver-rule.nix)
      ];
    }];
  };
  rulesFile = pkgs.writeText "watchdog-alerts.json" (builtins.toJSON rules);

  nasgulProm = ''up{job="prometheus-nasgul",instance="10.42.0.1:9090"}'';
  nasgulAm = ''up{job="alertmanager",instance="10.42.0.1:9093"}'';
  tests = [
    (case {
      series = [{ name = nasgulProm; values = "0x10"; }];
      alertname = "NasgulPrometheusDown";
      evalTime = "6m";
      expected = [{
        job = "prometheus-nasgul";
        instance = "10.42.0.1:9090";
        severity = "critical";
        summary = "Main Prometheus on nasgul (10.42.0.1:9090) is unreachable";
      }];
    })
    (case {
      series = [{ name = nasgulAm; values = "0x10"; }];
      alertname = "AlertmanagerDown";
      evalTime = "6m";
      expected = [{
        job = "alertmanager";
        instance = "10.42.0.1:9093";
        severity = "critical";
        summary = "Alertmanager on 10.42.0.1:9093 is unreachable";
      }];
    })
    (case {
      series = [{
        name = ''matrix_alertmanager_receiver_join_room_failure_total{job="matrix-receiver",host="angmar",instance="127.0.0.1:9088"}'';
        values = "0 0 1 1 1 1";
      }];
      alertname = "MatrixDeliveryFailing";
      evalTime = "3m";
      expected = [{
        job = "matrix-receiver";
        host = "angmar";
        instance = "127.0.0.1:9088";
        severity = "critical";
        summary = "Alerts are not reaching Matrix (receiver on angmar)";
      }];
    })
    # Healthy targets do not alert
    (case {
      series = [{ name = nasgulProm; values = "1x10"; }];
      alertname = "NasgulPrometheusDown";
      evalTime = "6m";
    })
    (case {
      series = [{ name = nasgulAm; values = "1x10"; }];
      alertname = "AlertmanagerDown";
      evalTime = "6m";
    })
  ];
in
{
  system.checks = [ (promtool.ruleCheck "watchdog" rulesFile tests) ];

  services = {
    prometheus = {
      enable = true;
      listenAddress = nebula.address;
      inherit port;
      retentionTime = "7d";
      ruleFiles = [ rulesFile ];
      alertmanagers = [{ static_configs = [{ targets = alerting.alertmanagerTargets; }]; }];
      scrapeConfigs = [
        {
          job_name = "prometheus-nasgul";
          static_configs = [{ targets = [ "${nebula.hosts.nasgul}:${toString port}" ]; }];
        }
        {
          job_name = "alertmanager";
          static_configs = [{ targets = alerting.alertmanagerTargets; }];
        }
      ];
    };
    # nasgul's main Prometheus scrapes this one (job prometheus-angmar)
    nebula.networks.homelab.firewall.inbound = [
      { inherit port; proto = "tcp"; group = "prometheus"; }
    ];
  };

  networking.firewall.interfaces."nebula.homelab".allowedTCPPorts = [ port ];

  # Binds to the nebula address, which only exists once the tunnel is up
  systemd.services.prometheus = {
    after = [ "nebula@homelab.service" ];
    wants = [ "nebula@homelab.service" ];
  };
}
