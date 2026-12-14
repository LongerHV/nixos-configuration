# promtool unit tests for rules.nix, run on every build via system.checks.
{ case }:

let
  smaugUp = ''up{job="node",instance="smaug.nebula.arpa:9100"}'';
  smaugKlipper = "smaug.nebula.arpa:9101";
  printState = state: values: {
    name = ''klipper_print_state{job="klipper",instance="${smaugKlipper}",state="${state}"}'';
    inherit values;
  };
  printerTemp = sensor: values: {
    name = ''klipper_temperature_sensor_temperature{job="klipper",instance="${smaugKlipper}",sensor="${sensor}"}'';
    inherit values;
  };
  otbr = host: metric: labels: values: {
    name = ''${metric}{${labels}job="node",instance="${host}.nebula.arpa:9100"}'';
    inherit values;
  };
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
[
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
  # Split brain: the two border routers sit on different partitions
  (case {
    series = [
      (otbr "anarion" "otbr_partition_id" "" "2080302269x10")
      (otbr "isildur" "otbr_partition_id" "" "1077744240x10")
    ];
    alertname = "ThreadPartitionSplit";
    evalTime = "6m";
    expected = [{ severity = "critical"; summary = "Thread network is split into 2 partitions"; }];
  })
  (case {
    series = [
      (otbr "anarion" "otbr_partition_id" "" "2080302269x10")
      (otbr "isildur" "otbr_partition_id" "" "2080302269x10")
    ];
    alertname = "ThreadPartitionSplit";
    evalTime = "6m";
  })
  # A restarted border router forms its own partition, then merges back
  (case {
    series = [
      (otbr "anarion" "otbr_partition_id" "" "2080302269x10")
      (otbr "isildur" "otbr_partition_id" "" "1077744240 1077744240 1077744240 2080302269x7")
    ];
    alertname = "ThreadPartitionSplit";
    evalTime = "6m";
  })
  # A detached border router has no partition: OtbrDetached's job, not a split
  (case {
    series = [ (otbr "anarion" "otbr_partition_id" "" "2080302269x10") ];
    alertname = "ThreadPartitionSplit";
    evalTime = "6m";
  })
  (case {
    series = [ (otbr "isildur" "otbr_mle_events_total" ''name="partition_id_changes",'' "0x10 0+1x10 10x50") ];
    alertname = "ThreadPartitionFlapping";
    evalTime = "70m";
    expected = [{
      job = "node";
      instance = "isildur.nebula.arpa:9100";
      name = "partition_id_changes";
      severity = "warning";
      summary = "Thread border router on isildur.nebula.arpa:9100 changed partition 10 times in the last hour";
    }];
  })
  # One merge after a restart is normal
  (case {
    series = [ (otbr "isildur" "otbr_mle_events_total" ''name="partition_id_changes",'' "0x10 1x60") ];
    alertname = "ThreadPartitionFlapping";
    evalTime = "70m";
  })
  (case {
    series = [ (otbr "anarion" "otbr_role" ''role="detached",'' "1x10") ];
    alertname = "OtbrDetached";
    evalTime = "6m";
    expected = [{
      job = "node";
      instance = "anarion.nebula.arpa:9100";
      role = "detached";
      severity = "critical";
      summary = "Thread border router on anarion.nebula.arpa:9100 is detached";
    }];
  })
  (case {
    series = [
      (otbr "anarion" "otbr_scrape_success" "" "0x20")
      (otbr "anarion" "node_systemd_unit_state" ''name="podman-otbr.service",state="active",'' "1x20")
    ];
    alertname = "OtbrMetricsFailing";
    evalTime = "11m";
    expected = [{
      job = "node";
      instance = "anarion.nebula.arpa:9100";
      severity = "warning";
      summary = "ot-ctl on anarion.nebula.arpa:9100 is not answering";
    }];
  })
  # A stopped container is OtbrDown's job
  (case {
    series = [
      (otbr "anarion" "otbr_scrape_success" "" "0x20")
      (otbr "anarion" "node_systemd_unit_state" ''name="podman-otbr.service",state="active",'' "0x20")
    ];
    alertname = "OtbrMetricsFailing";
    evalTime = "11m";
  })
  (case {
    series = [ (otbr "anarion" "node_textfile_mtime_seconds" ''file="/var/lib/prometheus-node-exporter-textfile/otbr.prom",'' "0x20") ];
    alertname = "OtbrMetricsStale";
    evalTime = "11m";
    expected = [{
      job = "node";
      instance = "anarion.nebula.arpa:9100";
      file = "/var/lib/prometheus-node-exporter-textfile/otbr.prom";
      severity = "warning";
      summary = "Thread metrics on anarion.nebula.arpa:9100 have not been updated for 11m 0s";
    }];
  })
  # Updated every 30s
  (case {
    series = [ (otbr "anarion" "node_textfile_mtime_seconds" ''file="/var/lib/prometheus-node-exporter-textfile/otbr.prom",'' "0+60x20") ];
    alertname = "OtbrMetricsStale";
    evalTime = "11m";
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
  # A peer left on an older config breaks deduplication
  (case {
    series = [
      { name = ''alertmanager_config_hash{job="alertmanager",instance="10.42.0.1:9093"}''; values = "111x20"; }
      { name = ''alertmanager_config_hash{job="alertmanager",instance="10.42.0.7:9093"}''; values = "222x20"; }
    ];
    alertname = "AlertmanagerConfigMismatch";
    evalTime = "16m";
    expected = [{ severity = "warning"; summary = "Alertmanager peers run different configs, notifications may be duplicated"; }];
  })
  (case {
    series = [
      { name = ''alertmanager_config_hash{job="alertmanager",instance="10.42.0.1:9093"}''; values = "111x20"; }
      { name = ''alertmanager_config_hash{job="alertmanager",instance="10.42.0.7:9093"}''; values = "111x20"; }
    ];
    alertname = "AlertmanagerConfigMismatch";
    evalTime = "16m";
  })
  # The receiver answers 200 even when Matrix rejects the message. It exports
  # all three failure counters, which must not collide once increase() drops
  # their names.
  (case {
    series = [
      {
        name = ''matrix_alertmanager_receiver_send_failure_total{job="matrix-receiver",host="nasgul",instance="127.0.0.1:9088"}'';
        values = "0 0 1 1 1 1";
      }
      {
        name = ''matrix_alertmanager_receiver_join_room_failure_total{job="matrix-receiver",host="nasgul",instance="127.0.0.1:9088"}'';
        values = "0x5";
      }
      {
        name = ''matrix_alertmanager_receiver_templating_failure_total{job="matrix-receiver",host="nasgul",instance="127.0.0.1:9088"}'';
        values = "0x5";
      }
    ];
    alertname = "MatrixDeliveryFailing";
    evalTime = "3m";
    expected = [{
      job = "matrix-receiver";
      host = "nasgul";
      instance = "127.0.0.1:9088";
      severity = "critical";
      summary = "Alerts are not reaching Matrix (receiver on nasgul)";
    }];
  })
  (case {
    series = [{
      name = ''matrix_alertmanager_receiver_send_failure_total{job="matrix-receiver",host="nasgul",instance="127.0.0.1:9088"}'';
      values = "0x10";
    }];
    alertname = "MatrixDeliveryFailing";
    evalTime = "6m";
  })
  # 3D printer (smaug)
  (case {
    series = [ (printState "error" "1x5") ];
    alertname = "PrintFailed";
    evalTime = "1m";
    expected = [{
      job = "klipper";
      instance = smaugKlipper;
      state = "error";
      severity = "critical";
      summary = "Print failed on smaug (Klipper error)";
    }];
  })
  # A finished print or an idle printer never alerts
  (case {
    series = [ (printState "complete" "1x5") (printState "standby" "1x5") ];
    alertname = "PrintFailed";
    evalTime = "3m";
  })
  (case {
    series = [ (printState "cancelled" "1x5") ];
    alertname = "PrintCancelled";
    evalTime = "1m";
    expected = [{
      job = "klipper";
      instance = smaugKlipper;
      state = "cancelled";
      severity = "warning";
      summary = "Print cancelled on smaug";
    }];
  })
  (case {
    series = [ (printerTemp "chamber" "61x10") ];
    alertname = "ChamberTooHot";
    evalTime = "3m";
    expected = [{
      job = "klipper";
      instance = smaugKlipper;
      sensor = "chamber";
      severity = "warning";
      summary = "Printer chamber is at 61°C";
    }];
  })
  # Normal enclosed printing temperature
  (case {
    series = [ (printerTemp "chamber" "55x10") ];
    alertname = "ChamberTooHot";
    evalTime = "10m";
  })
  (case {
    series = [ (printState "paused" "1x20") ];
    alertname = "PrintPausedTooLong";
    evalTime = "16m";
    expected = [{
      job = "klipper";
      instance = smaugKlipper;
      state = "paused";
      severity = "warning";
      summary = "Print on smaug has been paused for over 15 minutes";
    }];
  })
  # A short filament change
  (case {
    series = [ (printState "paused" "1x20") ];
    alertname = "PrintPausedTooLong";
    evalTime = "10m";
  })
  (case {
    series = [ (printerTemp "ebb36" "80x10") ];
    alertname = "PrinterElectronicsHot";
    evalTime = "6m";
    expected = [{
      job = "klipper";
      instance = smaugKlipper;
      sensor = "ebb36";
      severity = "warning";
      summary = "Printer ebb36 is at 80°C";
    }];
  })
  # The chamber is not electronics
  (case {
    series = [ (printerTemp "chamber" "80x10") ];
    alertname = "PrinterElectronicsHot";
    evalTime = "6m";
  })
]
