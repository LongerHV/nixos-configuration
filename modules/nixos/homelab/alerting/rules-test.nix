# promtool unit tests for rules.nix, run on every build via system.checks.
{ rulesFile }:

let
  # One promtool test case: input series, the alert checked at evalTime,
  # and the labels + summary of every alert expected to fire (empty = must not fire).
  case = { series, alertname, evalTime, expected ? [ ] }: {
    interval = "1m";
    input_series = map (s: { series = s.name; inherit (s) values; }) series;
    alert_rule_test = [{
      eval_time = evalTime;
      inherit alertname;
      exp_alerts = map
        (e: {
          exp_labels = builtins.removeAttrs e [ "summary" ];
          exp_annotations = { inherit (e) summary; };
        })
        expected;
    }];
  };

  smaugUp = ''up{job="node",instance="smaug.nebula.arpa:9100"}'';
  fs = fstype: {
    avail = {
      name = ''node_filesystem_avail_bytes{instance="nasgul.nebula.arpa:9100",mountpoint="/data",fstype="${fstype}"}'';
      values = "5x20";
    };
    size = {
      name = ''node_filesystem_size_bytes{instance="nasgul.nebula.arpa:9100",mountpoint="/data",fstype="${fstype}"}'';
      values = "100x20";
    };
    readonly = {
      name = ''node_filesystem_readonly{instance="nasgul.nebula.arpa:9100",mountpoint="/data",fstype="${fstype}"}'';
      values = "0x20";
    };
  };
in
{
  rule_files = [ "${rulesFile}" ];
  evaluation_interval = "1m";
  tests = [
    # HostDown fires for an always-on host
    (case {
      series = [{ name = smaugUp; values = "0x10"; }];
      alertname = "HostDown";
      evalTime = "6m";
      expected = [{ job = "node"; instance = "smaug.nebula.arpa:9100"; severity = "critical"; summary = "smaug.nebula.arpa:9100 is down"; }];
    })
    # HostDown ignores hosts that are often off
    (case {
      series = [{ name = ''up{job="node",instance="mordor.nebula.arpa:9100"}''; values = "0x10"; }];
      alertname = "HostDown";
      evalTime = "10m";
    })
    # HostDown ignores a reboot shorter than 5 minutes (checked while still down)
    (case {
      series = [{ name = smaugUp; values = "1 1 0 0 0 1 1 1 1 1"; }];
      alertname = "HostDown";
      evalTime = "4m";
    })
    (case {
      series = [{ name = ''up{job="openwrt",instance="10.123.1.2:9100"}''; values = "0x10"; }];
      alertname = "OpenWrtDown";
      evalTime = "6m";
      expected = [{ job = "openwrt"; instance = "10.123.1.2:9100"; severity = "critical"; summary = "OpenWrt device 10.123.1.2:9100 is down"; }];
    })
    (case {
      series = [{
        name = ''node_systemd_unit_state{instance="anarion.nebula.arpa:9100",name="podman-otbr.service",state="active"}'';
        values = "0x10";
      }];
      alertname = "OtbrDown";
      evalTime = "6m";
      expected = [{
        instance = "anarion.nebula.arpa:9100";
        name = "podman-otbr.service";
        state = "active";
        severity = "critical";
        summary = "Thread border router on anarion.nebula.arpa:9100 is not running";
      }];
    })
    (case {
      series = [
        { name = ''up{job="alertmanager",instance="10.42.0.7:9093"}''; values = "0x10"; }
        { name = ''up{job="prometheus-angmar",instance="10.42.0.7:9090"}''; values = "0x10"; }
      ];
      alertname = "MonitoringDown";
      evalTime = "6m";
      expected = [
        { job = "alertmanager"; instance = "10.42.0.7:9093"; severity = "critical"; summary = "alertmanager on 10.42.0.7:9093 is down"; }
        { job = "prometheus-angmar"; instance = "10.42.0.7:9090"; severity = "critical"; summary = "prometheus-angmar on 10.42.0.7:9090 is down"; }
      ];
    })
    (case {
      series = [{
        name = ''node_zfs_zpool_state{instance="nasgul.nebula.arpa:9100",zpool="chonk",state="degraded"}'';
        values = "1x10";
      }];
      alertname = "ZfsPoolUnhealthy";
      evalTime = "6m";
      expected = [{
        instance = "nasgul.nebula.arpa:9100";
        zpool = "chonk";
        state = "degraded";
        severity = "critical";
        summary = "ZFS pool chonk on nasgul.nebula.arpa:9100 is degraded";
      }];
    })
    (case {
      series = [{
        name = ''smartctl_device_smart_status{instance="nasgul.nebula.arpa:9633",device="sda"}'';
        values = "0x10";
      }];
      alertname = "SmartFailure";
      evalTime = "6m";
      expected = [{ instance = "nasgul.nebula.arpa:9633"; device = "sda"; severity = "critical"; summary = "SMART check failed for sda on nasgul.nebula.arpa:9633"; }];
    })
    (case {
      series = [{
        name = ''node_systemd_unit_state{instance="nasgul.nebula.arpa:9100",name="foo.service",state="failed"}'';
        values = "1x20";
      }];
      alertname = "SystemdUnitFailed";
      evalTime = "16m";
      expected = [{
        instance = "nasgul.nebula.arpa:9100";
        name = "foo.service";
        state = "failed";
        severity = "warning";
        summary = "foo.service failed on nasgul.nebula.arpa:9100";
      }];
    })
    # A failed OTBR unit is OtbrDown's job, not a duplicate SystemdUnitFailed
    (case {
      series = [{
        name = ''node_systemd_unit_state{instance="anarion.nebula.arpa:9100",name="podman-otbr.service",state="failed"}'';
        values = "1x20";
      }];
      alertname = "SystemdUnitFailed";
      evalTime = "16m";
    })
    (case {
      series = with fs "ext4"; [ avail size readonly ];
      alertname = "FilesystemAlmostFull";
      evalTime = "16m";
      expected = [{
        instance = "nasgul.nebula.arpa:9100";
        mountpoint = "/data";
        fstype = "ext4";
        severity = "warning";
        summary = "/data on nasgul.nebula.arpa:9100 is over 90% full";
      }];
    })
    # Pseudo filesystems never alert
    (case {
      series = with fs "tmpfs"; [ avail size readonly ];
      alertname = "FilesystemAlmostFull";
      evalTime = "16m";
    })
    (case {
      series = [{
        name = ''alertmanager_notifications_failed_total{instance="10.42.0.1:9093",integration="webhook"}'';
        values = "0+1x30";
      }];
      alertname = "AlertmanagerNotificationsFailing";
      evalTime = "16m";
      expected = [{ instance = "10.42.0.1:9093"; integration = "webhook"; severity = "warning"; summary = "Alertmanager 10.42.0.1:9093 fails to send via webhook"; }];
    })
  ];
}
