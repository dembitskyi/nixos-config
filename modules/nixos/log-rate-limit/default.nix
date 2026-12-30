# Caps journald's intake and size, so a flooding driver cannot fill the disk.
{ lib, config, ... }:
{

  options = {
    mine.log-rate-limit.enable = lib.mkEnableOption "journald rate limiting and printk hygiene";
  };

  config = lib.mkIf config.mine.log-rate-limit.enable {
    services.journald.settings.Journal = {
      RateLimitIntervalSec = "30s";
      RateLimitBurst = 2000;
      SystemMaxUse = "2G";
      SystemKeepFree = "1G";
      MaxRetentionSec = "14day";
    };

    boot.kernel.sysctl = {
      "kernel.printk_ratelimit" = 5;
      "kernel.printk_ratelimit_burst" = 10;
    };
  };

}
