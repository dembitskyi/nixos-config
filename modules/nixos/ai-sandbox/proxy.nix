{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.mine.ai-sandbox.proxy;
  tunnel = cfg.sshTunnel;
  userHome = "/${config.variables.homePrefix}/${config.variables.username}";
  proxyPort = toString cfg.port;
  proxyWebPort = toString cfg.webPort;
  mitmweb = lib.getExe' pkgs.mitmproxy "mitmweb";
  confDir = "/run/ai-sandbox-proxy/confdir";
  upstreamCa = "${confDir}/upstream-ca.pem";

  tunnelRoutes = lib.imap0 (i: host: {
    upstream = if lib.hasInfix ":" host then host else "${host}:443";
    local = tunnel.basePort + i;
  }) tunnel.hosts;
  tunnelKnownHosts = pkgs.writeText "ai-sandbox-proxy-tunnel-known_hosts" ''
    ai-sandbox-proxy-tunnel ${tunnel.hostKey}
  '';
  tunnelArgs = [
    (lib.getExe' pkgs.openssh "ssh")
    "-N"
    "-F"
    "none"
    "-i"
    tunnel.identityFile
    "-p"
    (toString tunnel.port)
    "-o"
    "IdentitiesOnly=yes"
    "-o"
    "BatchMode=yes"
    "-o"
    "HostKeyAlias=ai-sandbox-proxy-tunnel"
    "-o"
    "UserKnownHostsFile=${tunnelKnownHosts}"
    "-o"
    "GlobalKnownHostsFile=/dev/null"
    "-o"
    "StrictHostKeyChecking=yes"
    "-o"
    "UpdateHostKeys=no"
    "-o"
    "ExitOnForwardFailure=yes"
    "-o"
    "ConnectTimeout=10"
    "-o"
    "ServerAliveInterval=15"
    "-o"
    "ServerAliveCountMax=3"
  ]
  ++ lib.concatMap (route: [
    "-L"
    "127.0.0.1:${toString route.local}:${route.upstream}"
  ]) tunnelRoutes;
  tunnelStart = pkgs.writeShellScript "ai-sandbox-proxy-tunnel" ''
    dest=${lib.escapeShellArg tunnel.destination}
    ${lib.optionalString (tunnel.addressCommand != null) ''
      case $dest in *@*) user=''${dest%@*}@ ;; *) user= ;; esac
      while read -r host; do
        # The command's output is not trusted: plain hosts only.
        case $host in "" | -* | *[!A-Za-z0-9.:-]*) continue ;; esac
        if ${lib.getExe' pkgs.coreutils "timeout"} 3 ${pkgs.runtimeShell} -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" ${toString tunnel.port} 2>/dev/null; then
          dest=$user$host
          break
        fi
      done < <(${pkgs.runtimeShell} -c ${lib.escapeShellArg tunnel.addressCommand})
    ''}
    exec ${lib.escapeShellArgs tunnelArgs} "$dest"
  '';

  setupProxy = pkgs.writeShellScript "ai-sandbox-proxy-setup" ''
    set -euo pipefail

    confdir="${confDir}"
    mkdir -p "$confdir"
    cp "$CREDENTIALS_DIRECTORY/mitmproxy_ca" "$confdir/mitmproxy-ca.pem"
    chmod 600 "$confdir/mitmproxy-ca.pem"
    cp "$CREDENTIALS_DIRECTORY/mitmproxy_ca_cert" "$confdir/mitmproxy-ca-cert.pem"
    chmod 644 "$confdir/mitmproxy-ca-cert.pem"

    bundle_dir="${userHome}/.local/state/ai-sandbox"
    mkdir -p "$bundle_dir"
    cat "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt" \
        "$CREDENTIALS_DIRECTORY/mitmproxy_ca_cert" \
        > "$bundle_dir/ca-bundle.crt"
    ${lib.optionalString (cfg.upstreamCaFiles != [ ]) ''

      {
        cat "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        for ca in ${lib.escapeShellArgs cfg.upstreamCaFiles}; do
          if [ -r "$ca" ]; then
            cat "$ca"
          else
            echo "ai-sandbox-proxy: $ca is missing, so not trusted" >&2
          fi
        done
      } > "${upstreamCa}"
    ''}
  '';
in
{
  options.mine.ai-sandbox.proxy = {
    enable = lib.mkEnableOption "mitmproxy for tracing the AI sandbox's traffic (opencode servers and agent sessions)";

    port = lib.mkOption {
      type = lib.types.port;
      default = 8888;
      description = "Port for the mitmweb forward proxy.";
    };

    webPort = lib.mkOption {
      type = lib.types.port;
      default = 5011;
      description = "Port for the mitmweb interactive UI.";
    };

    upstreamCaFiles = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/etc/extra-ca.pem" ];
      description = "Extra CA files, read at start, trusted for upstream servers by the proxy only.";
    };

    sshTunnel = {
      enable = lib.mkEnableOption "an SSH tunnel for `hosts`, used while it is up";

      destination = lib.mkOption {
        type = lib.types.str;
        example = "me@server.example.com";
        description = "`user@host`.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 22;
        description = "SSH port.";
      };

      identityFile = lib.mkOption {
        type = lib.types.str;
        example = "/home/me/.ssh/tunnel";
        description = "Private key path, outside the store.";
      };

      addressCommand = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "cat /run/tunnel-hosts";
        description = "Shell command printing candidate hosts; the first answering on `port` replaces `destination`'s host.";
      };

      hostKey = lib.mkOption {
        type = lib.types.str;
        example = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA...";
        description = "Pinned host key (`type base64`).";
      };

      hosts = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "internal.example.com"
          "git.example.com:8443"
        ];
        description = "`host` or `host:port` (default 443).";
      };

      basePort = lib.mkOption {
        type = lib.types.port;
        default = 9500;
        description = "Local port of the first forward.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    mine.ai-sandbox.network.hostPorts = [ cfg.port ];

    sops.secrets = {
      "MCP/MITMPROXY_CA" = {
        owner = config.variables.username;
        mode = "0400";
      };
      "MCP/MITMPROXY_CA_CERT" = {
        owner = config.variables.username;
        mode = "0444";
      };
    };

    systemd.services.ai-sandbox-proxy = {
      description = "AI Sandbox LLM traffic proxy (mitmweb)";
      # Tunnel users outside the sandbox need it before any sandbox unit starts it.
      wantedBy = lib.optional tunnel.enable "multi-user.target";
      serviceConfig = {
        User = config.variables.username;
        Group = config.users.users.${config.variables.username}.group;
        Environment = [
          "HOME=${userHome}"
          "MALLOC_ARENA_MAX=2"
          "MALLOC_MMAP_THRESHOLD_=1048576"
        ];
        RuntimeDirectory = "ai-sandbox-proxy";
        UMask = "0077";
        LoadCredential = [
          "mitmproxy_ca:${config.sops.secrets."MCP/MITMPROXY_CA".path}"
          "mitmproxy_ca_cert:${config.sops.secrets."MCP/MITMPROXY_CA_CERT".path}"
        ];
        ExecStartPre = "${setupProxy}";
        ExecStart = lib.concatStringsSep " " (
          [
            mitmweb
            "--set confdir=${confDir}"
            "--mode regular"
            "--listen-host 127.0.0.1"
            "--listen-port ${proxyPort}"
            "--web-port ${proxyWebPort}"
            "--web-host 127.0.0.1"
            "--set web_password=root"
            "--no-web-open-browser"
            "-s ${./flow-limit.py}"
            "-s ${./local-guard.py}"
            "--quiet"
          ]
          ++ lib.optional (cfg.upstreamCaFiles != [ ]) "--set ssl_verify_upstream_trusted_ca=${upstreamCa}"
          ++ lib.optional tunnel.enable "--set tunnels=${
            lib.concatMapStringsSep "," (route: "${route.upstream}=${toString route.local}") tunnelRoutes
          }"
        );
        Restart = "on-failure";
        RestartSec = 3;
        MemoryMax = "8G";
        MemorySwapMax = "0";
      };
    };

    systemd.services.ai-sandbox-proxy-tunnel = lib.mkIf tunnel.enable {
      description = "AI sandbox proxy SSH tunnel";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        User = config.variables.username;
        Group = config.users.users.${config.variables.username}.group;
        ExecStart = "${tunnelStart}";
        Restart = "always";
        RestartSec = 30;
      };
    };
  };
}
