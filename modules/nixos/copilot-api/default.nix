{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.mine.copilot-api;
in
{

  options.mine.copilot-api = {
    enable = lib.mkEnableOption "enable copilot-api server";

    hostName = lib.mkOption {
      type = lib.types.str;
      default = "copilot-api.localhost";
      description = "Name of the nginx virtual host in front of the server.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8999;
      description = "Local port of the server.";
    };

    version = lib.mkOption {
      type = lib.types.str;
      default = "0.7.0";
      description = "Version of the copilot-api npm package to run.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.nginx = {
      enable = true;
      virtualHosts.${cfg.hostName} = {
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString cfg.port}";
          extraConfig = ''
            proxy_http_version 1.1;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection 'upgrade';
            proxy_set_header Host $host;
            proxy_cache_bypass $http_upgrade;
          '';
        };
      };
    };

    systemd.services.copilot-api = {
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];

      environment.HOME = "/var/lib/copilot-api";

      path = with pkgs; [
        bash
        nodejs
      ];

      serviceConfig = {
        WorkingDirectory = "/var/lib/copilot-api";
        StateDirectory = "copilot-api";
        RuntimeDirectory = "copilot-api";
        DynamicUser = true;

        NoNewPrivileges = true;
        ProtectClock = true;
        PrivateDevices = true;
        PrivateMounts = true;
        PrivateTmp = true;
        PrivateUsers = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        ExecPaths = [
          "/var/lib/copilot-api/.npm/_npx"
        ];
      };
      script = "${lib.getExe' pkgs.nodejs "npx"} --yes copilot-api@${cfg.version} start --port ${toString cfg.port}";
    };
  };
}
