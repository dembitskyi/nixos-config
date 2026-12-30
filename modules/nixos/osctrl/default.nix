{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.mine.osctrl;
  user = config.variables.username;
  inherit (config.users.users.${user}) group;
  kept = lib.filterAttrs (_: link: link.script != null) cfg.links;
  unit = name: "osctrl-${name}.service";

  probe =
    name: link:
    pkgs.writeShellScript "osctrl-probe-${name}" ''
      export PATH=${lib.makeBinPath ([ pkgs.coreutils ] ++ link.path)}
      ${link.probe}
    '';
  head = ''
    links=(${lib.escapeShellArgs (lib.attrNames cfg.links)})
    kept=(${lib.escapeShellArgs (lib.attrNames kept)})
    describe() {
      case $1 in
        ${lib.concatStrings (
          lib.mapAttrsToList (name: link: ''
            ${lib.escapeShellArg name}) echo ${lib.escapeShellArg link.description} ;;
          '') cfg.links
        )}
      esac
    }
    probe() {
      case $1 in
        ${lib.concatStrings (
          lib.mapAttrsToList (
            name: link:
            lib.optionalString (link.probe != null) ''
              ${lib.escapeShellArg name}) timeout 6 ${probe name link} 2>&1 || true ;;
            ''
          ) cfg.links
        )}
        *) ;;
      esac
    }
  '';
  command = pkgs.writeShellApplication {
    name = "osctrl";
    runtimeInputs = [
      pkgs.systemd
      pkgs.coreutils
      pkgs.gnused
    ];
    text = head + builtins.readFile ./osctrl.sh;
  };
  completion = pkgs.writeTextDir "share/bash-completion/completions/osctrl" ''
    _osctrl() {
      if [ "$COMP_CWORD" -eq 1 ]; then
        mapfile -t COMPREPLY < <(compgen -W "status check on off log help" -- "''${COMP_WORDS[COMP_CWORD]}")
      else
        mapfile -t COMPREPLY < <(compgen -W ${lib.escapeShellArg (lib.concatStringsSep " " (lib.attrNames cfg.links))} -- "''${COMP_WORDS[COMP_CWORD]}")
      fi
    }
    complete -F _osctrl osctrl
  '';
in
{
  options.mine.osctrl.links = lib.mkOption {
    default = { };
    description = "Things that exist only some of the time, kept up in the background and shown by `osctrl`.";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          description = lib.mkOption {
            type = lib.types.str;
            description = "One line for `osctrl help` and `osctrl status`.";
          };
          script = lib.mkOption {
            type = lib.types.nullOr lib.types.lines;
            default = null;
            description = ''
              The keeper: a loop that never ends. `say KEY TEXT` records what the link uses now and logs it when KEY
              changes, `note TEXT` adds details, `pause SECONDS` waits for the next look.
            '';
          };
          probe = lib.mkOption {
            type = lib.types.nullOr lib.types.lines;
            default = null;
            description = "Commands run by `osctrl status` as the caller; their output is shown.";
          };
          user = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "User the keeper runs as.";
          };
          path = lib.mkOption {
            type = lib.types.listOf lib.types.package;
            default = [ ];
            description = "Packages for the keeper and the probe.";
          };
          environment = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
            description = "Environment of the keeper.";
          };
          after = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Units the keeper starts after.";
          };
        };
      }
    );
  };

  config = lib.mkIf (cfg.links != { }) {
    environment.systemPackages = [
      command
      completion
    ];

    systemd.tmpfiles.rules = [ "d /var/lib/osctrl/off 0755 ${user} ${group} -" ];

    systemd.services = lib.mapAttrs' (
      name: link:
      lib.nameValuePair "osctrl-${name}" {
        inherit (link) description environment path;
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ] ++ link.after;
        unitConfig.ConditionPathExists = "!/var/lib/osctrl/off/${name}";
        script = builtins.readFile ./keeper.sh + link.script;
        serviceConfig = {
          User = link.user;
          RuntimeDirectory = "osctrl/${name}";
          Restart = "always";
          RestartSec = 30;
        };
      }
    ) kept;

    security.polkit.extraConfig = lib.mkIf (kept != { }) ''
      polkit.addRule(function (action, subject) {
        var units = ${builtins.toJSON (map unit (lib.attrNames kept))};
        if (action.id == "org.freedesktop.systemd1.manage-units" && subject.user == "${user}" &&
            units.indexOf(action.lookup("unit")) >= 0 &&
            ["start", "stop", "kill"].indexOf(action.lookup("verb")) >= 0) {
          return polkit.Result.YES;
        }
      });
    '';
  };
}
