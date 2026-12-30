{
  lib,
  config,
  pkgs,
  ...
}:
let
  # Throwaway certificate for the default vhost, which answers nothing.
  dummyCert = pkgs.runCommand "nginx-dummy-cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir -p $out/etc/nginx/conf
    openssl req -x509 -newkey rsa:2048 -keyout $out/etc/nginx/conf/dummy.key \
      -out $out/etc/nginx/conf/dummy.crt -days 3650 -nodes \
      -subj "/CN=localhost" 2>/dev/null
    chmod 600 $out/etc/nginx/conf/dummy.key
    chmod 644 $out/etc/nginx/conf/dummy.crt
  '';
in
{

  options = {
    mine.nginx.enable = lib.mkEnableOption "enable nginx server";
  };

  config = lib.mkIf config.mine.nginx.enable {

    services.nginx = {
      enable = true;
      logError = "stderr warn";

      virtualHosts."_" = {
        default = true;
        listen = [
          {
            addr = "0.0.0.0";
            port = 80;
          }
          {
            addr = "0.0.0.0";
            port = 443;
            ssl = true;
          }
        ];
        onlySSL = true;
        sslCertificate = "${dummyCert}/etc/nginx/conf/dummy.crt";
        sslCertificateKey = "${dummyCert}/etc/nginx/conf/dummy.key";
        locations."/" = {
          extraConfig = ''
            return 444;
          '';
        };
      };
    };
    networking.firewall.allowedTCPPorts = [
      80
      443
    ];
  };
}
