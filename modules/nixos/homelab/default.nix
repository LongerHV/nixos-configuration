{ config, lib, ... }:

let
  cfg = config.homelab;
in
{
  imports = [
    ./alerting
    ./auth.nix
    ./backups.nix
    ./blocky.nix
    ./gitea.nix
    ./logging.nix
    ./mail.nix
    ./monitoring.nix
    ./monitoring-target.nix
    ./multimedia.nix
    ./mysql.nix
    ./nebula.nix
    ./nextcloud.nix
    ./redis.nix
    ./traefik.nix
  ];
  options.homelab = {
    domain = lib.mkOption {
      type = lib.types.str;
    };
    storage = lib.mkOption {
      type = lib.types.str;
      default = "/data";
    };
  };
  config = {
    systemd.tmpfiles.rules = [
      "d ${cfg.storage} - - - - -"
    ];
  };
}
