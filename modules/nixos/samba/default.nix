{
  lib,
  config,
  ...
}:
{

  options = {
    mine.samba.enable = lib.mkEnableOption "enable samba server";
  };

  config = lib.mkIf config.mine.samba.enable {
    services.samba = {
      enable = true;
      openFirewall = true;

      settings.global = {
        "map to guest" = "Never";
        "server min protocol" = "SMB2_02";
        security = "user";
      };

      settings.shared = {
        path = "/srv/shared";
        browseable = true;
        writable = true;
        validUsers = [ config.variables.username ];
        guestOk = false;
        forceUser = config.variables.username;
      };
    };

    systemd.tmpfiles.rules = [
      "d /srv/shared 0770 ${config.variables.username} ${config.variables.username} -"
    ];
  };
}
