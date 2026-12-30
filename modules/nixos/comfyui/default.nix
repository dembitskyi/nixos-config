{
  lib,
  config,
  ...
}:
{
  options = {
    mine.comfyui.enable = lib.mkEnableOption "enable comfyui service";

    mine.comfyui.hostName = lib.mkOption {
      type = lib.types.str;
      default = "comfyui.localhost";
      description = "Name of the nginx virtual host in front of ComfyUI.";
    };
  };

  config = lib.mkIf config.mine.comfyui.enable {
    services.nginx = {
      enable = true;
      virtualHosts.${config.mine.comfyui.hostName} = {
        locations."/" = {
          proxyPass = "http://127.0.0.1:8188";
          extraConfig = ''
            proxy_http_version 1.1;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection 'upgrade';
            proxy_set_header Host $host;
            proxy_cache_bypass $http_upgrade;
          '';
        };
        extraConfig = ''
          client_max_body_size 0;
        '';
      };
    };

    services.comfyui = {
      enable = true;
      extraPackages = ps: [ ps.comfyui-manager ];
      listen = [ "127.0.0.1" ];
      extraArgs = [ "--enable-manager" ];
    };
  };
}
