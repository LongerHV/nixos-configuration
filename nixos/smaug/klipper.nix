{ config, lib, pkgs, ... }:

let
  serial = "/dev/serial/by-id/usb-1a86_USB_Serial-if00-port0";
  # Linux "host" MCU letting klipper use the Pi's GPIO/SPI/I2C.
  # Reference it in printer.cfg with:
  #   [mcu host]
  #   serial: /tmp/klipper_host_mcu
  hostMcuSerial = "/tmp/klipper_host_mcu";
  hostMcu = pkgs.klipper-firmware.override {
    klipper = config.services.klipper.package;
    mcu = "host";
    firmwareConfig = ./config-host;
  };
  # Must match CONFIG_SERIAL_BAUD of both katapult and ./config
  baud = "250000";
  # BTT EBB36 Gen2 toolhead board on native USB. The serial number is the
  # STM32 chip id, shared by klipper and katapult.
  ebb36Id = "stm32g0b1xx_300008001551343532373533";
  ebb36Serial = "/dev/serial/by-id/usb-Klipper_${ebb36Id}-if00";
  ebb36KatapultSerial = "/dev/serial/by-id/usb-katapult_${ebb36Id}-if00";

  # Flash firmware built by services.klipper.firmwares.<mcu> via katapult,
  # stopping klipper for the duration.
  # Usage: klipper-flash-<mcu> [path/to/klipper.bin]
  mkKlipperFlash = mcu: flashCommands: pkgs.writeShellApplication {
    name = "klipper-flash-${mcu}";
    runtimeInputs = [ pkgs.katapult-flashtool pkgs.systemd ];
    text = ''
      if [ "$EUID" -ne 0 ]; then
        exec sudo "$0" "$@"
      fi
      firmware="''${1:-${config.services.klipper.firmwares.${mcu}.package}/klipper.bin}"
      [ -f "$firmware" ] || { echo "firmware not found: $firmware" >&2; exit 1; }

      echo "Stopping klipper"
      systemctl stop klipper.service
      trap 'echo "Starting klipper"; systemctl start klipper.service' EXIT

      ${flashCommands}
    '';
  };
  # Ender 3 V2 mainboard: UART behind a CH340, so the bootloader has to be
  # requested explicitly before flashing.
  klipperFlashMcu = mkKlipperFlash "mcu" ''
    echo "Requesting katapult bootloader"
    katapult-flashtool -d ${serial} -b ${baud} -r
    echo "Flashing $firmware"
    katapult-flashtool -d ${serial} -b ${baud} -f "$firmware"
  '';
  # EBB36: flashtool requests the bootloader itself over USB. If the board
  # already sits in katapult (e.g. double-clicked RESET), flash it there.
  klipperFlashEbb36 = mkKlipperFlash "ebb36" ''
    dev=${ebb36Serial}
    [ -e "$dev" ] || dev=${ebb36KatapultSerial}
    echo "Flashing $firmware via $dev"
    katapult-flashtool -d "$dev" -f "$firmware"
  '';
in
{
  security.polkit.enable = true;
  # Flash klipper over USB through the katapult bootloader (see README.md)
  environment.systemPackages = [
    pkgs.katapult-flashtool
    klipperFlashMcu
    klipperFlashEbb36
  ];
  networking.firewall.allowedTCPPorts = [ 80 config.services.moonraker.port ];
  # Klipper exporter: probes moonraker on localhost (a trusted client, no API key),
  # advertised to prometheus via http_sd
  homelab.monitoringTarget.scrapeTargets.klipper = {
    inherit (config.services.prometheus.exporters.klipper) port;
    metricsPath = "/probe";
    params = {
      target = "localhost:7125";
      modules = lib.concatStringsSep "," [
        "process_stats"
        "job_queue"
        "system_info"
        "network_stats"
        "directory_info"
        "printer_objects"
        "history"
      ];
    };
  };
  services = {
    prometheus.exporters.klipper = {
      enable = true;
      listenAddress = config.homelab.nebula.address;
      # Accept modules=a,b,c: http_sd can pass only a single value per param
      package = pkgs.prometheus-klipper-exporter.overrideAttrs (old: {
        # Don't cache an empty sensor list when moonraker answers 503 (klippy not
        # connected yet), which drops mcu/temperature_sensor/fan metrics until restart
        patches = (old.patches or [ ]) ++ [
          ./klipper-exporter-sensor-list.patch
          # Export print_stats.state as klipper_print_state{state=...}
          ./klipper-exporter-print-state.patch
        ];
        postPatch = (old.postPatch or "") + ''
          substituteInPlace main.go --replace-fail \
            'modules = query["modules"]' \
            'modules = strings.Split(strings.Join(query["modules"], ","), ",")'
        '';
      });
    };
    # Trust 1080p USB webcam. The camera encodes MJPEG itself (30 fps at every
    # size), so ustreamer forwards its frames (--encoder=HW) instead of
    # encoding on the Pi's CPU.
    ustreamer = {
      enable = true;
      # Socket activation: start on the first /webcam/ request, exit after
      # 5 minutes without clients so the camera is closed (and its LED off)
      # while nobody watches.
      autoStart = false;
      device = "/dev/v4l/by-id/usb-Sonix_Technology_Co.__Ltd._Trust_1080p_Full_HD_Webcam_SN0001-video-index0";
      # Reached only through nginx at /webcam/
      listenAddress = "127.0.0.1:8080";
      extraArgs = [
        "--format=MJPEG"
        "--encoder=HW"
        "--resolution=1280x720"
        "--desired-fps=30"
        # Keep retrying while the camera is unplugged
        "--device-timeout=2"
        "--device-error-delay=5"
      ];
    };
    nginx = {
      clientMaxBodySize = "100M";
      # mjpg-streamer style URLs (/webcam/?action=stream|snapshot), which
      # ustreamer also serves and fluidd uses by default
      virtualHosts.${config.services.fluidd.hostName}.locations."/webcam/" = {
        proxyPass = "http://${config.services.ustreamer.listenAddress}/";
        extraConfig = ''
          proxy_buffering off;
        '';
      };
    };
    fluidd.enable = true;
    moonraker = {
      enable = true;
      # gpiod is needed by the gpio [power] device
      package = pkgs.moonraker.override { useGpiod = true; };
      address = "0.0.0.0";
      allowSystemControl = true;
      settings = {
        authorization = {
          force_logins = true;
          trusted_clients = [ "10.123.1.0/24" "127.0.0.1/32" ];
          cors_domains = [ "*.lan" ];
        };
        # Advertised to fluidd (and timelapse) by moonraker
        "webcam printer" = {
          service = "mjpegstreamer-adaptive";
          stream_url = "/webcam/?action=stream";
          snapshot_url = "/webcam/?action=snapshot";
          target_fps = 15;
          target_fps_idle = 5;
        };
        # Relay switching the 24V PSU, active-high on GPIO26 (header pin 37).
        # GPIO9-27 default to pull-down at boot, so the PSU stays off until
        # moonraker takes the pin (GPIO0-8 are pulled up and would switch it on).
        "power printer" = {
          type = "gpio";
          pin = "gpiochip0/gpio26";
          initial_state = "off";
          # cut power if Klipper hits an emergency shutdown
          off_when_shutdown = true;
          # can't switch it off by accident mid-print
          locked_while_printing = true;
          restart_klipper_when_powered = true;
          restart_delay = 3;
          # power on automatically when a job is queued
          on_when_job_queued = true;
        };
      };
    };
    klipper = {
      enable = true;
      inherit (config.services.moonraker) user group;
      firmwares.mcu = {
        enable = true;
        configFile = ./config;
        inherit serial;
      };
      firmwares.ebb36 = {
        enable = true;
        configFile = ./config-ebb36;
        serial = ebb36Serial;
      };
      mutableConfig = true;
      configDir = config.services.moonraker.stateDir + "/config";
      configFile = ./printer.cfg;
    };
  };

  systemd.services = {
    # Port of klipper's scripts/klipper-mcu.service
    klipper-mcu = {
      description = "Klipper Linux host MCU";
      documentation = [ "https://www.klipper3d.org/RPi_microcontroller.html" ];
      wantedBy = [ "multi-user.target" ];
      before = [ "klipper.service" ];
      environment.KLIPPER_HOST_MCU_SERIAL = hostMcuSerial;
      serviceConfig = {
        Type = "simple";
        RemainAfterExit = true;
        ExecStart = "${hostMcu}/klipper.elf -r -I \${KLIPPER_HOST_MCU_SERIAL}";
        ExecStop = [
          "${pkgs.runtimeShell} -c 'echo FORCE_SHUTDOWN > \${KLIPPER_HOST_MCU_SERIAL}'"
          "${pkgs.coreutils}/bin/sleep 1"
        ];
        TimeoutStopSec = 2;
        Restart = "always";
        RestartSec = 5;
      };
    };

    # The module allows only the by-id symlink, resolved when the service
    # starts: if the camera is unplugged then, it stays blocked after replug.
    ustreamer.serviceConfig.DeviceAllow = [ "char-video4linux rw" ];

    # The host MCU pty is owned by root:tty with mode 0660
    klipper.serviceConfig.SupplementaryGroups = [ "tty" ];
    moonraker.serviceConfig.SupplementaryGroups = [ "gpio" ];
  };

  # Let moonraker drive the PSU relay through /dev/gpiochip*
  users.groups.gpio = { };
  services.udev.extraRules = ''
    SUBSYSTEM=="gpio", KERNEL=="gpiochip*", GROUP="gpio", MODE="0660"
    # Klipper's host MCU only opens /sys/class/pwm/pwmchipN/pwmM/*, it never
    # exports channels itself. Export both hardware PWM channels (GPIO18/19,
    # see the pwm-2chan overlay); exported channels start disabled (low).
    ACTION=="add", SUBSYSTEM=="pwm", KERNEL=="pwmchip0", RUN+="${pkgs.runtimeShell} -c 'echo 0 > /sys%p/export; echo 1 > /sys%p/export'"
  '';
}
