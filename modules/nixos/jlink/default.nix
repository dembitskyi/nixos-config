{
  lib,
  config,
  ...
}:
let
  cfg = config.mine.jlink;
in
{

  options.mine.jlink = {
    enable = lib.mkEnableOption "SEGGER J-Link USB access for SWD flashing";

    group = lib.mkOption {
      type = lib.types.str;
      default = "dialout";
      description = "Group that may use the probe without a local seat, such as over SSH.";
    };
  };

  config = lib.mkIf cfg.enable {
    # `uaccess` covers the locally seated user; the group covers the rest.
    services.udev.extraRules = ''
      SUBSYSTEM=="usb", ATTR{idVendor}=="1366", MODE="0660", GROUP="${cfg.group}", TAG+="uaccess"
    '';
  };
}
