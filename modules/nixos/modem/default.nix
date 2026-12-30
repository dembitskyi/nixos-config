{
  lib,
  config,
  pkgs,
  ...
}:
let
  # AT ports show up as /dev/tty<NAME>-N.
  modems = {
    EM7455 = {
      vendor = "1199";
      product = "9071";
    };
    EC25 = {
      vendor = "2c7c";
      product = "0125";
    };
  };

  # Keeps received SMS in the modem's own memory.
  setup =
    name:
    pkgs.writeShellScript "setup-modem-${name}" ''
      [ "$1" = 3 ] || exit 0
      port=/dev/tty${name}-3
      ${pkgs.coreutils}/bin/sleep 300 # The modem takes this long to settle.
      printf 'AT+CPMS="ME","ME","ME"\r\n' > "$port"
      printf 'AT+CPMS?\r\n' > "$port"
    '';

  unit = name: "modem-${lib.toLower name}-init@";
in
{

  options = {
    mine.modem.enable = lib.mkEnableOption "enable Modem Support";
  };

  config = lib.mkIf config.mine.modem.enable {
    services.dbus.packages = [ pkgs.modemmanager ];
    networking.modemmanager.enable = true;
    security.polkit.enable = true;

    environment.systemPackages = with pkgs; [
      modem-manager-gui
      libqmi
      libmbim
    ];

    services.udev.extraRules = lib.concatStrings (
      lib.mapAttrsToList (name: id: ''
        ACTION=="add" SUBSYSTEM=="tty", ATTRS{idVendor}=="${id.vendor}", ATTRS{idProduct}=="${id.product}", \
          SYMLINK+="tty${name}-%n", MODE="0660", GROUP="dialout", \
          TAG+="systemd", ENV{SYSTEMD_WANTS}="${unit name}%n.service", ENV{ID_MM_DEVICE_IGNORE}="1"
      '') modems
    );

    systemd.services = {
      ModemManager = {
        enable = true;
        wantedBy = [
          "multi-user.target"
          "network.target"
        ];
      };
    }
    // lib.mapAttrs' (
      name: _:
      lib.nameValuePair (unit name) {
        description = "${name} modem setup";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${setup name} %i";
        };
      }
    ) modems;
  };
}
