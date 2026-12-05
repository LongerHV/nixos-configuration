{ config, lib, pkgs, ... }:

let
  cfg = config.services.otbr;

  imageInfo = {
    # nix run nixpkgs#nix-prefetch-docker -- --image-name openthread/border-router --image-tag latest --arch amd64
    x86_64-linux = {
      imageDigest = "sha256:4d84b9b46a5f49e01da6f8ad25bfb9e73c898b9b046d5fb89619b9ad4436bf0c";
      hash = "sha256-5tg+5tVxACtXb6z1I64q7d4pjPB2W0xanK9yB2vKfCM=";
    };
    # nix run nixpkgs#nix-prefetch-docker -- --image-name openthread/border-router --image-tag latest --arch arm64
    aarch64-linux = {
      imageDigest = "sha256:4d84b9b46a5f49e01da6f8ad25bfb9e73c898b9b046d5fb89619b9ad4436bf0c";
      hash = "sha256-I+HR0v1oiLQRm+teUKpfn5+Tb8Q7LEbHfRJd5i8MYgs=";
    };
  }.${pkgs.stdenv.hostPlatform.system} or (throw "Unsupported platform for OTBR");

  # Thread metrics for node_exporter's textfile collector. OTBR has no prometheus
  # endpoint and its REST API lacks counters and neighbor tables, so ask ot-ctl.
  textfileDir = "/var/lib/prometheus-node-exporter-textfile";
  otbrMetrics = pkgs.writeShellApplication {
    name = "otbr-metrics";
    runtimeInputs = [ config.virtualisation.podman.package pkgs.gawk pkgs.coreutils ];
    text = ''
      tmp=$(mktemp ${textfileDir}/.otbr.prom.XXXXXX)
      # On failure the parser still writes otbr_scrape_success 0
      { podman exec otbr sh -c '
          for c in state partitionid leaderdata "counters mac" "counters mle" \
                   "router table" "child table" "neighbor table"; do
            echo "### $c"; ot-ctl $c
          done' 2>/dev/null || true; } | gawk -f ${./otbr-metrics.awk} > "$tmp"
      chmod 644 "$tmp"
      mv "$tmp" ${textfileDir}/otbr.prom
    '';
  };
in
{
  options.services.otbr = with lib; {
    enable = mkEnableOption "OpenThread Border Router";

    rcpDevice = mkOption {
      type = types.str;
      example = "/dev/serial/by-id/usb-Nordic_Semiconductor_nRF528xx_OpenThread_Device-if00";
      description = "Path to the RCP (Radio Co-Processor) serial device.";
    };

    infraInterface = mkOption {
      type = types.str;
      example = "eth0";
      description = "Infrastructure network interface for the Thread backbone.";
    };

    storage = mkOption {
      type = types.str;
      default = "/var/lib/otbr";
      description = "Path to persistent storage for Thread network data.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Enable IPv6 forwarding for routing between infrastructure and Thread mesh
    boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = 1;

    systemd = {
      tmpfiles.rules = [
        "d ${cfg.storage} 0755 root root - -"
        "d ${textfileDir} 0755 root root - -"
      ];
      services.otbr-metrics = {
        description = "Export OpenThread border router metrics";
        after = [ "podman-otbr.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe otbrMetrics;
        };
      };
      timers.otbr-metrics = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1m";
          OnUnitActiveSec = "30s";
          AccuracySec = "5s";
        };
      };
    };

    services = {
      prometheus.exporters.node.extraFlags = [ "--collector.textfile.directory=${textfileDir}" ];
      avahi = {
        enable = true;
        nssmdns4 = true;
        nssmdns6 = true;
        publish = {
          enable = true;
          addresses = true;
          userServices = true;
        };
        allowInterfaces = [ cfg.infraInterface ];
        openFirewall = true;
      };
    };

    virtualisation.oci-containers.containers.otbr = {
      image = "openthread/border-router:latest";
      imageFile = pkgs.dockerTools.pullImage {
        imageName = "openthread/border-router";
        inherit (imageInfo) imageDigest hash;
        finalImageName = "openthread/border-router";
        finalImageTag = "latest";
      };
      extraOptions = [ "--network=host" ];
      capabilities = {
        NET_ADMIN = true;
        NET_RAW = true;
      };
      devices = [
        "${cfg.rcpDevice}:/dev/ttyACM0"
        "/dev/net/tun:/dev/net/tun"
      ];
      volumes = [
        "${cfg.storage}:/data"
      ];
      environment = {
        OT_INFRA_IF = cfg.infraInterface;
        OT_RCP_DEVICE = "spinel+hdlc+uart:///dev/ttyACM0";
        OT_THREAD_IF = "wpan0";
        NAT64 = "0";
        FIREWALL = "0";
      };
    };

    # Open firewall for TREL
    networking.firewall.allowedUDPPortRanges = [
      { from = 32768; to = 60999; }
    ];
  };
}
