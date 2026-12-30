{
  lib,
  config,
  ...
}:
let
  cfg = config.mine.dnsmasq;
  logFile = "/var/log/dnsmasq.log";
in
{

  options.mine.dnsmasq = {
    enable = lib.mkEnableOption "enable dnsmasq";

    logQueries = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Log every DNS query to ${logFile}.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.dnsmasq = {
      enable = true;
      settings = {
        listen-address = [ "127.0.0.1" ];
        # Other modules may add addresses that appear later (e.g. a VPN's).
        bind-dynamic = true;
        cache-size = 1000;
      }
      // lib.optionalAttrs cfg.logQueries {
        log-queries = true;
        log-facility = logFile;
      };
    };

    services.logrotate.settings.dnsmasq = lib.mkIf cfg.logQueries {
      files = [ logFile ];
      frequency = "weekly";
      rotate = 4;
      compress = true;
      missingok = true;
      notifempty = true;
      # dnsmasq keeps the file open.
      copytruncate = true;
    };

    networking.nameservers = [ "127.0.0.1" ];
    services.resolved.enable = false;
  };
}
