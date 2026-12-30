{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.mine.filebrowser;
  state = "/var/lib/filebrowser";
  db = "${state}/database.db";
  fb = "${lib.getExe pkgs.filebrowser} -d ${db}";
  guestHome = "${state}/${cfg.guest.name}-home";

  readOnlyPerms = lib.concatStringsSep " " [
    "--perm.admin=false"
    "--perm.execute=false"
    "--perm.create=false"
    "--perm.rename=false"
    "--perm.modify=false"
    "--perm.delete=false"
    "--perm.share=false"
    "--perm.download=true"
  ];

  # The guest sees only links to the chosen folders.
  linkGuestPaths = lib.concatMapStrings (path: ''
    mkdir -p "$(dirname ${lib.escapeShellArg "${guestHome}/${path}"})"
    ln -sfn ${lib.escapeShellArg "${cfg.root}/${path}"} ${lib.escapeShellArg "${guestHome}/${path}"}
  '') cfg.guest.paths;

  hasGuest = "${fb} users ls 2>/dev/null | ${lib.getExe pkgs.gawk} -v name=${lib.escapeShellArg cfg.guest.name} '$2 == name { found = 1 } END { exit !found }' ";

  # The CLI wants to create the scope directory itself, so a user starts with
  # scope "." and is then moved to the real one.
  addGuest = ''
    ${fb} users add ${lib.escapeShellArg cfg.guest.name} "$(cat ${lib.escapeShellArg cfg.guest.passwordFile})" \
      --scope "." ${readOnlyPerms} --lockPassword
    ${fb} users update ${lib.escapeShellArg cfg.guest.name} --scope ${lib.escapeShellArg guestHome} --lockPassword
  '';
in
{
  options.mine.filebrowser = {
    enable = lib.mkEnableOption "enable filebrowser";

    port = lib.mkOption {
      type = lib.types.port;
      default = 10000;
      description = "Local port of the file browser.";
    };

    hostName = lib.mkOption {
      type = lib.types.str;
      default = "files.localhost";
      description = "Name of the nginx virtual host in front of the file browser.";
    };

    root = lib.mkOption {
      type = lib.types.str;
      default = "/srv/filebrowser";
      description = "Directory the admin user browses.";
    };

    adminPasswordFile = lib.mkOption {
      type = lib.types.str;
      description = "File with the admin password, readable by the filebrowser user. Used when the database is first created.";
    };

    guest = {
      enable = lib.mkEnableOption "a read-only user limited to chosen folders";

      name = lib.mkOption {
        type = lib.types.str;
        default = "guest";
        description = "Name of the read-only user.";
      };

      passwordFile = lib.mkOption {
        type = lib.types.str;
        description = "File with the read-only user's password, readable by the filebrowser user.";
      };

      paths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "music"
          "videos/movies"
        ];
        description = "Folders under `root` the read-only user can see.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.nginx = {
      enable = true;
      virtualHosts.${cfg.hostName} = {
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString cfg.port}";
          proxyWebsockets = true;
        };
      };
    };

    users.users.filebrowser = {
      isSystemUser = true;
      group = "filebrowser";
      extraGroups = [ "users" ];
      home = state;
      createHome = true;
    };
    users.groups.filebrowser = { };

    systemd.tmpfiles.rules = [
      "d ${state} 0755 filebrowser filebrowser - -"
    ]
    ++ lib.optional cfg.guest.enable "d ${guestHome} 0755 filebrowser filebrowser - -";

    systemd.services.filebrowser = {
      description = "Filebrowser Web File Manager";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network.target"
        "filebrowser-config.service"
        "filebrowser-users.service"
      ];
      requires = [ "filebrowser-config.service" ];

      serviceConfig = {
        Type = "exec";
        User = "filebrowser";
        Group = "filebrowser";
        WorkingDirectory = state;
        ExecStart = "${fb} --address 127.0.0.1 --port ${toString cfg.port}";
        Restart = "always";
        RestartSec = "10";

        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        ReadWritePaths = [
          state
          cfg.root
        ];
      };
    };

    # Creates the database and its users on the first start.
    systemd.services.filebrowser-config = {
      description = "Generate Filebrowser configuration";
      wantedBy = [ "multi-user.target" ];
      before = [ "filebrowser.service" ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "filebrowser";
        Group = "filebrowser";
        # As root: the state may have been left with another owner.
        ExecStartPre = "+${pkgs.coreutils}/bin/chown -R filebrowser:filebrowser ${state}";
      };

      script = ''
        mkdir -p ${lib.escapeShellArg cfg.root}
        ${lib.optionalString cfg.guest.enable ''
          mkdir -p ${lib.escapeShellArg guestHome}
          ${linkGuestPaths}
        ''}
        if [ ! -f ${state}/config.json ]; then
          cp ${./config.json} ${state}/config.json
        fi

        if [ ! -f ${db} ]; then
          ${fb} config import ${state}/config.json
          ${fb} users add admin "$(cat ${lib.escapeShellArg cfg.adminPasswordFile})" --scope "." --perm.admin
          ${fb} users update admin --scope ${lib.escapeShellArg cfg.root}
          ${lib.optionalString cfg.guest.enable addGuest}
        fi
      '';
    };

    # Brings the users of an existing database in line; the server is stopped
    # meanwhile, as the database takes one writer.
    systemd.services.filebrowser-users = {
      description = "Ensure Filebrowser users";
      wantedBy = [ "multi-user.target" ];
      after = [
        "filebrowser-config.service"
        "systemd-tmpfiles-setup.service"
      ];
      requires = [ "filebrowser-config.service" ];
      before = [ "filebrowser.service" ];
      conflicts = [ "filebrowser.service" ];
      upholds = [ "filebrowser.service" ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "filebrowser";
        Group = "filebrowser";
      };

      script = ''
        ${fb} users update admin --scope ${lib.escapeShellArg cfg.root} 2>/dev/null || true
        ${lib.optionalString cfg.guest.enable ''
          if ${hasGuest}; then
            ${fb} users update ${lib.escapeShellArg cfg.guest.name} --lockPassword 2>/dev/null || true
          else
            ${addGuest}
          fi
        ''}
      '';
    };
  };
}
