# Docker backend: the vLLM image run as the service user.
{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.mine.vllm;

  mkExecStart =
    modelKey:
    let
      m = cfg.models.${modelKey};
      port = cfg.activeModels.${modelKey}.port;
      image = if m.image != null then m.image else cfg.docker.image;
      hasPlugin = cfg.enableReasoningParser && m.reasoningParserPlugin != null;
      # In-container path the reasoning-parser plugin is bind-mounted to.
      containerPluginPath = "/app/${modelKey}-reasoning-parser.py";
      # Per-model env (e.g. VLLM_PLE_CPU_OFFLOAD) as -e KEY=VALUE args.
      extraEnvArgs = lib.concatStringsSep " " (
        lib.mapAttrsToList (k: v: "-e ${lib.escapeShellArg "${k}=${v}"}") m.extraEnv
      );
      args = lib.concatStringsSep " " (
        [
          (lib.escapeShellArg (cfg._modelSource modelKey))
          "--host ${cfg.host}"
          "--port ${toString port}"
        ]
        ++ (cfg._mkModelArgs modelKey)
        ++ lib.optional hasPlugin "--reasoning-parser-plugin ${containerPluginPath}"
      );
      # Raw -v specs from extraMounts (bind-mounted patch files, ...).
      mountArgs = lib.concatStringsSep " " (map (s: "-v ${s}") m.extraMounts);
      extraDockerArgs = lib.concatStringsSep " " m.extraDockerArgs;
      # Each target is taken out of the pinned image, patched and mounted back;
      # staging names come from the full path, as basenames repeat.
      patchBase = p: builtins.replaceStrings [ "/" ] [ "_" ] p.target;
      imagePatchDir = "${cfg._stateDir}/patched/${modelKey}";
      imagePatchScript = lib.optionalString (m.imagePatches != [ ]) ''
        rm -rf ${lib.escapeShellArg imagePatchDir}
        mkdir -p ${lib.escapeShellArg imagePatchDir}
        ${lib.concatMapStringsSep "\n" (p: ''
          docker run --rm --entrypoint cat ${image} ${lib.escapeShellArg p.target} \
            > ${lib.escapeShellArg "${imagePatchDir}/${patchBase p}"}
          patch --forward ${lib.escapeShellArg "${imagePatchDir}/${patchBase p}"} < ${p.patch} \
            || { echo "vllm ${modelKey}: image patch failed for ${p.target}" >&2; exit 1; }
        '') m.imagePatches}
      '';
      imagePatchMounts = lib.concatStringsSep " " (
        map (p: "-v ${imagePatchDir}/${patchBase p}:${p.target}:ro") m.imagePatches
      );
      pluginMount = lib.optionalString hasPlugin ''
        -v ${m.reasoningParserPlugin}:${containerPluginPath}:ro \
      '';
    in
    pkgs.writeShellScript "vllm-docker-start-${modelKey}" ''
      set -euo pipefail
      HF_TOKEN=$(< ${config.sops.secrets.huggingface_token.path})
      export HF_TOKEN
      ${imagePatchScript}${
        lib.optionalString (m.preStart != "") ''
          # Per-model pre-start hook (e.g. prepare bind-mounted files).
          ${m.preStart}
        ''
      }

      # As the service user, so cache files stay its own. Extra capabilities come
      # only from the model's extraDockerArgs.
      exec docker run --rm \
        --name ${cfg._unitName modelKey} \
        --user "$(id -u):$(id -g)" \
        --device nvidia.com/gpu=all \
        --ipc=host \
        ${extraDockerArgs} \
        --shm-size=${cfg.docker.shmSize} \
        --ulimit memlock=-1 \
        --ulimit stack=67108864 \
        --network host \
        -v /etc/passwd:/etc/passwd:ro \
        -v /etc/group:/etc/group:ro \
        -v "${cfg._stateDir}:${cfg._stateDir}" \
        ${pluginMount}${mountArgs} ${imagePatchMounts} \
        -e HOME="${cfg._stateDir}" \
        -e VLLM_LOG_STATS_INTERVAL=1 \
        ${extraEnvArgs} \
        -e HF_TOKEN \
        ${image} \
        ${args}
    '';
in
{
  config = lib.mkIf (cfg.enable && cfg.useDocker) {
    virtualisation.docker.enable = true;

    users.users.vllm.extraGroups = [ "docker" ];

    systemd.services = lib.listToAttrs (
      map (modelKey: {
        name = cfg._unitName modelKey;
        value = {
          after = [ "docker.service" ];
          wants = [ "docker.socket" ];
          path = [
            pkgs.docker
            pkgs.gnupatch
          ];
          serviceConfig = {
            # A container left by a killed unit would block the name and hold VRAM.
            ExecStartPre = pkgs.writeShellScript "vllm-docker-cleanup-${modelKey}" ''
              ${pkgs.docker}/bin/docker rm -f ${cfg._unitName modelKey} 2>/dev/null || true
            '';
            ExecStart = mkExecStart modelKey;
            # The container lives in dockerd's cgroup, so stopping the unit does not stop it.
            ExecStopPost = "-${pkgs.docker}/bin/docker rm -f ${cfg._unitName modelKey}";
            # Large models take over 30 s to shut down.
            TimeoutStopSec = "180s";
          };
        };
      }) (lib.attrNames cfg.activeModels)
    );
  };
}
