{ pkgs, ... }:

let
  ip = "${pkgs.iproute2}/bin/ip";
in
{
  environment.systemPackages = [ pkgs.can-utils ];
  boot.kernelModules = [ "can" "can_raw" "gs_usb" ];
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="net", KERNEL=="can[0-9]*", RUN+="${ip} link set $name type can bitrate 500000 restart-ms 100", RUN+="${ip} link set $name up"
  '';
}
