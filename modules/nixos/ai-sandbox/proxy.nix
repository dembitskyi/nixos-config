{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.mine.ai-sandbox.proxy;
  tunnel = cfg.sshTunnel;
  userHome = config.variables.homeDirectory;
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
  tunnelHosts = lib.concatStringsSep ", " tunnel.hosts;
  # The first forward, listening on 127.0.0.1, as /proc/net/tcp shows it.
  listening = " 0100007F:${
     lib.fixedWidthString 4 "0" (lib.toHexString tunnel.basePort)
   } 00000000:0000 0A ";
  tunnelKeeper = ''
    dest=${lib.escapeShellArg tunnel.destination}
    case $dest in *@*) user=''${dest%@*}@ ;; *) user= ;; esac
    hosts=${lib.escapeShellArg tunnelHosts}
    candidates() {
      ${lib.optionalString (tunnel.addressCommand != null) ''
        timeout 5 ${pkgs.runtimeShell} -c ${lib.escapeShellArg tunnel.addressCommand} 2>/dev/null || true
      ''}
      echo "''${dest#*@}"
    }
    answers() {
      timeout 3 ${pkgs.runtimeShell} -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" ${toString tunnel.port} 2>/dev/null
    }
    note ${lib.escapeShellArg "Forwards: ${lib.concatMapStringsSep ", " (route: "${route.upstream} at 127.0.0.1:${toString route.local}") tunnelRoutes}"}
    while :; do
      found=
      tried=
      while read -r host; do
        # The command's output is not trusted: plain hosts only.
        case $host in "" | -* | *[!A-Za-z0-9.:-]*) continue ;; esac
        tried="$tried $host"
        if answers "$host"; then
          found=$host
          break
        fi
      done < <(candidates)
      if [ -z "$found" ]; then
        say waiting "no tunnel, $hosts reached directly (no answer on port ${toString tunnel.port} from:$tried)"
        pause ${toString tunnel.retrySeconds}
        continue
      fi
      started=$SECONDS
      ${lib.escapeShellArgs tunnelArgs} "$user$found" 2>"$RUNTIME_DIRECTORY/error" &
      child=$!
      up=
      while kill -0 "$child" 2>/dev/null; do
        if [ -n "$up" ]; then
          wait "$child" || true
        elif grep -q ${lib.escapeShellArg listening} /proc/net/tcp; then
          up=1
          say "up $found" "tunnel through $found carries $hosts"
        else
          sleep 1
        fi
      done
      error=$(tr '\n' ' ' <"$RUNTIME_DIRECTORY/error")
      if [ -n "$up" ]; then
        say "closed $found" "tunnel through $found closed after $((SECONDS - started))s: ''${error:-no message from ssh}"
      else
        say "failed $found $error" "tunnel through $found failed: ''${error:-no message from ssh}"
      fi
      pause ${toString tunnel.retrySeconds}
    done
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
      enable = lib.mkEnableOption "an SSH tunnel for `hosts`: opened whenever its far end answers, and used while it is up";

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

      retrySeconds = lib.mkOption {
        type = lib.types.ints.positive;
        default = 30;
        description = "Seconds between looks for the far end while the tunnel is down.";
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
          "PYTHONUNBUFFERED=1"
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
            "--set termlog_verbosity=warn"
          ]
          ++ lib.optional (cfg.upstreamCaFiles != [ ]) "--set ssl_verify_upstream_trusted_ca=${upstreamCa}"
          ++ lib.optional tunnel.enable "--set tunnels=${
            lib.concatMapStringsSep "," (route: "${route.upstream}=${toString route.local}") tunnelRoutes
          }"
        );
        Restart = "on-failure";
        RestartSec = 3;
        RestartSteps = 6;
        RestartMaxDelaySec = "2min";
        MemoryMax = "8G";
        MemorySwapMax = "0";
      };
    };

    mine.osctrl.links.proxy-tunnel = lib.mkIf tunnel.enable {
      description = "SSH tunnel of the AI sandbox's proxy, for ${tunnelHosts}";
      user = config.variables.username;
      script = tunnelKeeper;
    };
  };
}
