# Default model definitions for vLLM.
# Users can extend this set via mine.vllm.models.
{ pkgs }:
let
  # Shared base for the two Qwen3.8-Flash-Next NVFP4 variants below (native
  # 256K and the long-context 850K one): one 96GB card (TP=1), 51B PLE n-gram
  # table offloaded to host RAM, digest-pinned image so the overlays stay
  # line-exact.
  flashNextOverlayDir = ./overlays/qwen3.8-flash-next-nvfp4;
  flashNextOverlay = src: dst: "${flashNextOverlayDir}/${src}:${dst}:ro";
  # Common vLLM args; smaller batchedTokens = less activation = more KV headroom.
  flashNextArgs = batchedTokens: [
    "--trust-remote-code"
    "--tensor-parallel-size"
    "1"
    "--distributed-executor-backend"
    "mp"
    "--max-num-batched-tokens"
    (toString batchedTokens)
    "--enable-prefix-caching"
    "--enable-prompt-tokens-details"
    "--no-enable-flashinfer-autotune"
    "--default-chat-template-kwargs ${
      pkgs.lib.escapeShellArg (builtins.toJSON { reasoning_effort = "medium"; })
    }"
  ];

  # YaRN rope scaling to extend the native 262144 window by `factor`.
  flashNextYarn =
    factor:
    "--hf-overrides ${
      pkgs.lib.escapeShellArg (
        builtins.toJSON {
          rope_scaling = {
            rope_type = "yarn";
            inherit factor;
            original_max_position_embeddings = 262144;
          };
        }
      )
    }";

  # fp8_e4m3 / nvfp4 KV cache on the QSA attention path (vLLM PR #54846),
  # generated from andreasgru's kvq-patch.py against the pinned image; lifts the
  # QSA kernel's BF16-only KV guard. Only used by the variant that sets
  # --kv-cache-dtype.
  flashNextKvqPatches =
    let
      kvq = sub: patch: {
        target = "/usr/local/lib/python3.12/dist-packages/vllm/${sub}";
        inherit patch;
      };
    in
    [
      (kvq "models/qwen3_8_flash_next/nvidia/qsa.py" ./overlays/qwen3.8-flash-next-nvfp4/qsa.py.patch)
      (kvq "models/qwen3_8_flash_next/nvidia/ops/qsa.py" ./overlays/qwen3.8-flash-next-nvfp4/ops-qsa.py.patch)
      (kvq "platforms/interface.py" ./overlays/qwen3.8-flash-next-nvfp4/interface.py.patch)
    ];

  flashNextBase = {
    huggingfaceId = "nvidia/Qwen3.8-Flash-Next-NVFP4";
    servedName = "Qwen3.8-Flash-Next-NVFP4";
    # Digest of vllm/vllm-openai:qwen38-flash-next = vLLM 0.1.dev20073+g8e685d198.
    image = "vllm/vllm-openai@sha256:fc120ece0a388cc0aa1caad4a9f1cd92113484ab7ec2fd0efadd62585be05bf8";
    quantization = "modelopt";
    maxModelLen = 262144;
    maxNumSeqs = 2;
    gpuMemoryUtilization = 0.94;
    toolCallParser = "qwen3_xml";
    reasoningParser = "qwen3";
    # MTP speculative decoding; relies on the mtp.py + modelopt.py overlays
    # below (vLLM #55496, PR #55513).
    speculativeConfig = {
      method = "mtp";
      num_speculative_tokens = 3;
    };
    extraEnv = {
      VLLM_PLE_CPU_OFFLOAD = "1";
      VLLM_PLE_FP8_CHECKPOINT = "1";
      VLLM_PLE_OFFLOAD_READY_TIMEOUT = "1800";
      TORCH_CUDA_ARCH_LIST = "12.0f";
      PYTORCH_ALLOC_CONF = "expandable_segments:True";
    };
    # SYS_PTRACE: torch CUDA IPC (pidfd_getfd) for PLE offload — also needs
    # host kernel.yama.ptrace_scope=0. SYS_NICE/seccomp: defensive.
    extraDockerArgs = [
      "--cap-add SYS_PTRACE"
      "--cap-add SYS_NICE"
      "--security-opt seccomp=unconfined"
    ];
    # connector.py: fixes the PLE-offload warmup deadlock (model stream
    # parks on cuStreamWaitValue vs the connector's _input_ready_event).
    # vLLM PLE offload: #53899.
    extraMounts = [
      (flashNextOverlay "connector.py" "/usr/local/lib/python3.12/dist-packages/vllm/v1/ple_offload/connector.py")
    ];
    # Per-file diffs over the pinned image's own copies.
    imagePatches = [
      {
        # Force the FP8 PLE embedding for this mixed NVFP4+FP8 checkpoint.
        target = "/usr/local/lib/python3.12/dist-packages/vllm/models/qwen3_8_flash_next/nvidia/ple_layer.py";
        patch = ./overlays/qwen3.8-flash-next-nvfp4/ple_layer.py.patch;
      }
      # MTP FP8_PB_WO/BLOCK_SCALES experts (vLLM #55496, PR #55513): mtp.py
      # remaps the draft's quantized_layers index, modelopt.py routes those
      # experts to block-FP8. Fixes "has no parameter 'w2_weight_scale_inv'".
      {
        target = "/usr/local/lib/python3.12/dist-packages/vllm/models/qwen3_8_flash_next/nvidia/mtp.py";
        patch = ./overlays/qwen3.8-flash-next-nvfp4/mtp.py.patch;
      }
      {
        target = "/usr/local/lib/python3.12/dist-packages/vllm/model_executor/layers/quantization/modelopt.py";
        patch = ./overlays/qwen3.8-flash-next-nvfp4/modelopt.py.patch;
      }
    ];
    extraArgs = flashNextArgs 8192;
  };

  qwen4Args = kvCacheDtype: [
    "--trust-remote-code"
    "--enable-prefix-caching"
    "--tensor-parallel-size"
    "1"
    "--disable-flashinfer-autotune"
    "--kv-cache-dtype"
    kvCacheDtype
    "--attention-config.indexer_kv_dtype"
    "fp8"
    # Keep the n-gram table in VRAM.
    "--engram-config ${pkgs.lib.escapeShellArg (builtins.toJSON { cpu_offload = false; })}"
  ];

  # Qwen4-35B-A3B, official FP8 checkpoint: 1M native context, NVFP4 KV
  # cache, ~40 GB weights + ~21 GB n-gram table.
  qwen4Base = {
    huggingfaceId = "Qwen/Qwen4-35B-A3B-FP8";
    servedName = "Qwen4-35B-A3B";
    # Digest of vllm/vllm-openai:qwen4-x86_64-cu132.
    image = "vllm/vllm-openai@sha256:5db74326d369be645e368454e81e0fd46e5bc0b383996254838bd776ebcd88ae";
    quantization = null;
    maxModelLen = 1048576;
    maxNumSeqs = 4;
    gpuMemoryUtilization = 0.92;
    toolCallParser = "qwen4";
    reasoningParser = "qwen4";
    speculativeConfig = {
      method = "mtp";
      num_speculative_tokens = 3;
      index_share_for_mtp_iteration = true;
    };
    extraEnv.VLLM_USE_RUST_FRONTEND = "1";
    extraArgs = qwen4Args "nvfp4";
  };
in
{
  "qwen3.8-flash-next-nvfp4" = flashNextBase;

  "qwen3.8-flash-next-nvfp4-850k" = flashNextBase // {
    servedName = "Qwen3.8-Flash-Next-NVFP4-850K";
    # YaRN 262144 -> 870400 (factor 3.3203125). fp8 KV (QSA patch below) at
    # util 0.98 sits right at the fp8 ceiling on this 96GB card; batched 2048
    # buys the activation headroom to fit. fp8 KV + MTP is untested upstream.
    maxModelLen = 870400;
    gpuMemoryUtilization = 0.98;
    speculativeConfig = flashNextBase.speculativeConfig // {
      num_speculative_tokens = 4;
    };
    extraEnv = flashNextBase.extraEnv // {
      VLLM_ALLOW_LONG_MAX_MODEL_LEN = "1";
      QFN_KVQ_NVFP4_WRITER = "native";
      QFN_KVQ_V_SF_SWIZZLED = "1";
      QFN_KVQ_SF_MODE = "2";
    };
    imagePatches = flashNextBase.imagePatches ++ flashNextKvqPatches;
    extraArgs = flashNextArgs 2048 ++ [
      (flashNextYarn 3.3203125)
      "--kv-cache-dtype"
      "fp8_e4m3"
    ];
  };

  # Official Qwen3.8-27B (BF16), full multimodal.
  "qwen3.8-27b" = {
    huggingfaceId = "Qwen/Qwen3.8-27B";
    servedName = "Qwen3.8-27B";
    image = "vllm/vllm-openai:qwen38-x86_64-cu130";
    quantization = null;
    maxModelLen = 262144;
    maxNumSeqs = 8;
    gpuMemoryUtilization = 0.90;
    toolCallParser = "qwen3_coder";
    reasoningParser = "qwen3";
    speculativeConfig = {
      method = "mtp";
      num_speculative_tokens = 3;
    };
    # Default reasoning effort medium (override per-request via chat_template_kwargs).
    extraArgs = [
      "--default-chat-template-kwargs ${
        pkgs.lib.escapeShellArg (builtins.toJSON { reasoning_effort = "medium"; })
      }"
    ];
  };

  "qwen4-35b-a3b" = qwen4Base;

  # Community NVFP4 build (ModelOpt mixed precision, FP8 KV cache): ~25 GB
  # weights + ~21 GB table. Revision pinned because the repo ships code.
  "qwen4-35b-a3b-nvfp4" = qwen4Base // {
    huggingfaceId = "local-inference-lab/Qwen4-35B-A3B-NVFP4";
    servedName = "Qwen4-35B-A3B-NVFP4";
    quantization = "modelopt_mixed";
    extraArgs = qwen4Args "fp8" ++ [
      "--revision"
      "42496ec4a707b56858943534cf3cd5b5aab93f15"
    ];
  };
}
