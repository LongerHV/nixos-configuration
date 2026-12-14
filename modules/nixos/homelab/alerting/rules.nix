# Alert rules for the main Prometheus (nasgul). Tested by rules-test.nix.
{ lib, alwaysOnHosts }:

let
  alwaysOnRegex = "(${lib.concatStringsSep "|" alwaysOnHosts})\\.nebula\\.arpa:.*";
  # Pseudo and read-only filesystems fill up by design
  realFs = ''fstype!~"tmpfs|ramfs|squashfs|overlay|nsfs"'';
  alert = name: severity: for: expr: summary: {
    alert = name;
    inherit expr for;
    labels = { inherit severity; };
    annotations = { inherit summary; };
  };
in
{
  groups = [{
    name = "homelab";
    rules = [
      (alert "HostDown" "critical" "5m"
        ''up{job="node",instance=~`${alwaysOnRegex}`} == 0''
        "{{ $labels.instance }} is down")
      (alert "OpenWrtDown" "critical" "5m"
        ''up{job="openwrt"} == 0''
        "OpenWrt device {{ $labels.instance }} is down")
      (alert "OtbrDown" "critical" "5m"
        ''node_systemd_unit_state{name="podman-otbr.service",state="active"} == 0''
        "Thread border router on {{ $labels.instance }} is not running")
      # Border routers on different partitions = split brain: devices behind one
      # can't reach the other. Merges after a restart take a minute or two.
      (alert "ThreadPartitionSplit" "critical" "5m"
        ''count(count_values("partition_id", otbr_partition_id)) > 1''
        "Thread network is split into {{ $value }} partitions")
      (alert "ThreadPartitionFlapping" "warning" "0m"
        ''increase(otbr_mle_events_total{name="partition_id_changes"}[1h]) > 3''
        "Thread border router on {{ $labels.instance }} changed partition {{ $value | printf \"%.0f\" }} times in the last hour")
      (alert "OtbrDetached" "critical" "5m"
        ''otbr_role{role=~"detached|disabled"} == 1''
        "Thread border router on {{ $labels.instance }} is {{ $labels.role }}")
      # Without fresh metrics the split detection above is blind
      (alert "OtbrMetricsFailing" "warning" "10m"
        ''
          otbr_scrape_success == 0
            unless on (instance) node_systemd_unit_state{name="podman-otbr.service",state="active"} == 0''
        "ot-ctl on {{ $labels.instance }} is not answering")
      (alert "OtbrMetricsStale" "warning" "5m"
        ''time() - node_textfile_mtime_seconds{file=~".*/otbr\\.prom"} > 300''
        "Thread metrics on {{ $labels.instance }} have not been updated for {{ $value | humanizeDuration }}")
      (alert "MonitoringDown" "critical" "5m"
        ''up{job=~"alertmanager|prometheus-angmar"} == 0''
        "{{ $labels.job }} on {{ $labels.instance }} is down")
      (alert "ZfsPoolUnhealthy" "critical" "5m"
        ''node_zfs_zpool_state{state!="online"} > 0''
        "ZFS pool {{ $labels.zpool }} on {{ $labels.instance }} is {{ $labels.state }}")
      (alert "SmartFailure" "critical" "5m"
        "smartctl_device_smart_status == 0"
        "SMART check failed for {{ $labels.device }} on {{ $labels.instance }}")
      (alert "SystemdUnitFailed" "warning" "15m"
        ''node_systemd_unit_state{state="failed",name!="podman-otbr.service"} == 1''
        "{{ $labels.name }} failed on {{ $labels.instance }}")
      (alert "FilesystemAlmostFull" "warning" "15m"
        ''
          node_filesystem_avail_bytes{${realFs}} / node_filesystem_size_bytes{${realFs}} < 0.10
            and on (instance, mountpoint) node_filesystem_readonly{${realFs}} == 0''
        "{{ $labels.mountpoint }} on {{ $labels.instance }} is over 90% full")
      (alert "FilesystemFillingUp" "warning" "1h"
        ''
          predict_linear(node_filesystem_avail_bytes{${realFs}}[6h], 24 * 3600) < 0
            and on (instance, mountpoint) node_filesystem_readonly{${realFs}} == 0''
        "{{ $labels.mountpoint }} on {{ $labels.instance }} will be full within 24h")
      # Peers deduplicate through the notification log, keyed by route path: a
      # peer left on an older config sends every alert on a changed route again.
      (alert "AlertmanagerConfigMismatch" "warning" "15m"
        ''count(count_values("hash", alertmanager_config_hash{job="alertmanager"})) > 1''
        "Alertmanager peers run different configs, notifications may be duplicated")
    ] ++ import ./receiver-rule.nix ++ [

      # 3D printer (smaug). Klipper keeps error/cancelled until the next print starts.
      (alert "PrintFailed" "critical" "0m"
        ''klipper_print_state{state="error"} == 1''
        "Print failed on smaug (Klipper error)")
      (alert "PrintCancelled" "warning" "0m"
        ''klipper_print_state{state="cancelled"} == 1''
        "Print cancelled on smaug")
      (alert "PrintPausedTooLong" "warning" "15m"
        ''klipper_print_state{state="paused"} == 1''
        "Print on smaug has been paused for over 15 minutes")
      (alert "ChamberTooHot" "warning" "2m"
        ''klipper_temperature_sensor_temperature{sensor="chamber"} > 60''
        "Printer chamber is at {{ $value | humanize }}°C")
      (alert "PrinterElectronicsHot" "warning" "5m"
        ''klipper_temperature_sensor_temperature{sensor=~"mcu|ebb36|host"} > 75''
        "Printer {{ $labels.sensor }} is at {{ $value | humanize }}°C")
      (alert "AlertmanagerNotificationsFailing" "warning" "15m"
        "rate(alertmanager_notifications_failed_total[15m]) > 0"
        "Alertmanager {{ $labels.instance }} fails to send via {{ $labels.integration }}")
    ];
  }];
}
