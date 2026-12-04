{
  config,
  lib,
  pkgs,
  localLLM,
  ...
}:
let
  llm = config.bundles.local_LLM;
  cfg = llm.edge0;

  home = "/home/${llm.user}";
  strataDir = "${cfg.installPath}/edge0-strata";
  cudaLibDir = "${strataDir}/.cuda13/lib64";

  # Pinned llama.cpp commit required by edge0-strata/EDGE0.md for ggml.
  llamaRev = "3cf03257f219afbe7334045ff7c6a06ac68c627d";
  modelRev = "f9112004b0c8ef94fea5ca18e9852a9032d0af1e";

  fhs = pkgs.buildFHSEnv {
    name = "edge0-fhs";
    targetPkgs =
      p: with p; [
        openssl
        zlib
        stdenv.cc.cc.lib
        numactl
        curl
        pciutils
        procps
        which
        bash
        coreutils
        findutils
        gnugrep
        gnused
        gawk
        util-linux
      ];
    runScript = "bash";
  };

  # Bigger env for edge0-setup only: adds gcc 15 (nvcc 13.0 rejects gcc 16), cmake, ninja, uv, git.
  setupFhs = pkgs.buildFHSEnv {
    name = "edge0-setup-fhs";
    targetPkgs =
      p: with p; [
        gcc15
        git
        openssl
        zlib
        stdenv.cc.cc.lib
        numactl
        bash
        coreutils
        uv
        cmake
        ninja
        pkg-config
        which
        curl
        gnutar
        gzip
      ];
    runScript = "bash";
  };

  setup = pkgs.writeShellScriptBin "edge0-setup" ''
    export EDGE0_DIR="''${EDGE0_DIR:-${cfg.installPath}}"
    export EDGE0_REV="''${EDGE0_REV:-${cfg.repoRev}}"
    export EDGE0_LLAMA_REV="${llamaRev}"
    export EDGE0_MODEL_DIR="''${EDGE0_MODEL_DIR:-${cfg.modelPath}}"
    export EDGE0_MODEL_REV="${modelRev}"
    export EDGE0_CUDA_ARCHS="''${EDGE0_CUDA_ARCHS:-${cfg.cudaArchitectures}}"
    # The FHS env replaces /etc, so bwrap can't start from a cwd under it.
    cd "''${HOME:-/}"
    exec ${setupFhs}/bin/edge0-setup-fhs ${./setup.sh} "$@"
  '';

  denseFile =
    if cfg.denseFormat == "q4" then
      "${cfg.modelPath}/latent_dense_q4.bin"
    else
      "${cfg.modelPath}/latent_dense_q8.bin";
  denseFmt = if cfg.denseFormat == "q4" then "4" else "8";

  engineArgs = [
    "--pack"
    cfg.modelPath
    "--native"
    "${cfg.modelPath}/model-skeleton.gguf"
    "--native-dense-gguf"
    "${cfg.modelPath}/model-skeleton.gguf"
    "--ple-gguf"
    "${cfg.modelPath}/ple-fp8.gguf"
    "--ple-io"
    "direct"
    "--expert-profile"
    "${cfg.modelPath}/profile.bin"
    "--expert-cache"
    "auto"
    (if cfg.residentExperts then "--resident-experts" else "--mmap-experts")
    "--prefill"
    "auto"
    "--spec"
    "4"
    "--spec-min-p"
    "0.5"
    "--mtp"
    "${cfg.modelPath}/mtp"
    "--max-context"
    (toString cfg.contextSize)
    "--kv"
    "int8"
    "--kv-resident"
    (toString cfg.kvResident)
    "--vram-reserve-mib"
    (toString cfg.vramReserveMiB)
  ]
  ++ lib.optionals (cfg.peerDevice != null) [
    "--peer-device"
    (toString cfg.peerDevice)
    "--peer-reserve-mib"
    (toString cfg.peerReserveMiB)
    "--peer-slots"
    "0"
  ]
  ++ cfg.extraArgs;

  gpuList =
    if cfg.peerDevice != null then
      [
        0
        cfg.peerDevice
      ]
    else
      [ 0 ];

  launchConfig = pkgs.writeText "edge0-145b-launch.json" (
    builtins.toJSON {
      exe = "${strataDir}/build/strata";
      args = engineArgs;
      cwd = strataDir;
      tokenizer = "${cfg.modelPath}/tokenizer";
      model_name = "edge0-145b";
      log = "${home}/.local/state/strata/launch/edge0-145b.engine.log";
      gpu = gpuList;
      gpus_asked = true;
      gpu_order = "as_given";
      host = "127.0.0.1";
      open_browser = false;
      env = {
        STRATA_ENGINE_NICE = "0";
        STRATA_DROP_CACHE_ON_EXIT = "1";
        STRATA_LATENT_A = "${cfg.modelPath}/experts.bin";
        STRATA_LATENT_LABELS = "${cfg.modelPath}/labels.bin";
        STRATA_LATENT_DENSE = denseFile;
        STRATA_LATENT_DENSE_FMT = denseFmt;
        STRATA_EMBED_VRAM = if cfg.embedVram then "1" else "0";
        STRATA_LATENT_FUSED = "1";
        STRATA_LATENT_FUSED_DU = "1";
        STRATA_LATENT_U_GPU = "1";
        STRATA_LAT_FUSED_Q3K = "1";
      };
      lib_dirs = [ cudaLibDir ];
    }
  );

  start = pkgs.writeShellScript "edge0-145b-start" ''
    set -eu
    [ -x ${lib.escapeShellArg "${strataDir}/build/strata"} ] || {
      echo "edge0-145b: not installed: run edge0-setup" >&2
      exit 1
    }
    [ -f ${lib.escapeShellArg "${cfg.modelPath}/model.json"} ] || {
      echo "edge0-145b: model missing at ${cfg.modelPath}: run edge0-setup" >&2
      exit 1
    }
    export LD_LIBRARY_PATH=${lib.escapeShellArg cudaLibDir}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    export CUDA_DEVICE_ORDER=PCI_BUS_ID
    mkdir -p ${lib.escapeShellArg "${home}/.local/state/strata/launch"}
    cd ${lib.escapeShellArg strataDir}
    config=${launchConfig}
    ${lib.optionalString (llm.chatTemplate != null) ''
      config="$RUNTIME_DIRECTORY/launch.json"
      install -m 0644 ${launchConfig} "$config"
      tok_dir="$RUNTIME_DIRECTORY/tokenizer"
      rm -rf "$tok_dir"
      mkdir -p "$tok_dir"
      for f in ${lib.escapeShellArg "${cfg.modelPath}/tokenizer"}/*; do
        [ -e "$f" ] || continue
        ln -s "$f" "$tok_dir/$(basename "$f")"
      done
      ln -sf ${llm.chatTemplate} "$tok_dir/chat_template.jinja"
      ${lib.getExe pkgs.jq} --arg tok "$tok_dir" '.tokenizer = $tok' "$config" > "$config.tmp"
      mv "$config.tmp" "$config"
    ''}
    exec .venv/bin/python -m serve.server --engine strata \
      --config "$config" --host ${localLLM.bindHost} --port ${toString (localLLM.portFor 14)} \
      --ready-file "$RUNTIME_DIRECTORY/ready.json" --shutdown-timeout 30.0
  '';
in
{
  options.bundles.local_LLM.edge0 = {
    enable = lib.mkEnableOption ''
      edge0-strata serving Edge0-145B (Q3_K latent MoE, MTP speculative decoding), listed by the
      router as `Edge0-145B`. Measured on dosei (4070 Ti SUPER 16 GB + 4070 SUPER 12 GB, 30 GiB
      RAM) at 42-54 tok/s decode and 267 tok/s 6.7K prefill in dual-GPU peer mode with resident RAM
      experts (~2.1x-2.6x faster than NInfer-all on the same hardware). Run `edge0-setup` once to
      build the engine and fetch weights
    '';

    installPath = lib.mkOption {
      type = lib.types.str;
      default = "${home}/.local/share/edge0-strata";
      description = "Checkout of Edge0-AI/Edge0 with its compiled `edge0-strata/build/strata` and `.venv`.";
    };

    repoRev = lib.mkOption {
      type = lib.types.str;
      default = "4d83fa7af351ca6bad4510b4612b2b7610202b54";
      description = "Edge0-AI/Edge0 commit that `edge0-setup` checks out and builds.";
    };

    cudaArchitectures = lib.mkOption {
      type = lib.types.str;
      default = "89";
      description = "CMAKE_CUDA_ARCHITECTURES passed to nvcc (89 for Ada Lovelace / RTX 40 series).";
    };

    modelPath = lib.mkOption {
      type = lib.types.str;
      default = "${home}/models/edge0-145b-q3k";
      description = "Directory of the Edge0/Edge0-145B-q3k pack (flat layout with model.json).";
    };

    denseFormat = lib.mkOption {
      type = lib.types.enum [
        "q4"
        "q8"
      ];
      default = "q4";
      description = ''
        Latent group D/U projection format (`latent_dense_q4.bin` vs `latent_dense_q8.bin`).
        `q4` frees ~1.64 GiB on GPU 0 for ~1,080 extra resident experts (11,172 total across both
        cards), raising decode from 26-30 to 29-39 tok/s and 6.7K prefill from 225 to 329 tok/s.
      '';
    };

    embedVram = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Keep the 644 MiB token embedding in VRAM (`STRATA_EMBED_VRAM=1`). Leaving it false keeps
        it in host RAM and adds ~414 GPU expert cache slots on GPU 0.
      '';
    };

    residentExperts = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Keep the hottest non-GPU experts in page-locked RAM (`--resident-experts`, ~20 GiB on
        dosei, leaving 4 GiB headroom) instead of plain `--mmap-experts`. Raised code decode from
        28.8 to 53.1 tok/s and prose decode from 38.6 to 47.5 tok/s on dosei.
      '';
    };

    contextSize = lib.mkOption {
      type = lib.types.int;
      default = 131072;
      description = "Maximum context for edge0-strata (--max-context).";
    };

    kvResident = lib.mkOption {
      type = lib.types.int;
      default = 20480;
      description = "K/V cells per QSA layer kept in VRAM (--kv-resident, min 20480); the rest streams from pinned RAM.";
    };

    vramReserveMiB = lib.mkOption {
      type = lib.types.int;
      default = 832;
      description = "VRAM left free on GPU 0 when sizing the expert cache (--vram-reserve-mib). Keeps >512 MiB free to prevent driver VRAM-to-RAM paging.";
    };

    peerDevice = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = 1;
      description = "Second GPU index used as a peer expert cache tier (--peer-device). Null for single GPU.";
    };

    peerReserveMiB = lib.mkOption {
      type = lib.types.int;
      default = 300;
      description = "VRAM left free on the peer GPU when filling its expert tier (--peer-reserve-mib).";
    };

    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Extra arguments appended to edge0-strata.";
    };
  };

  config = lib.mkIf (llm.enable && cfg.enable) {
    environment.systemPackages = [ setup ];

    bundles.local_LLM.units.edge0-145b = {
      routerName = "Edge0-145B";
      provider = "Edge0";
      displayName = "Qwen3.8-FN · Q3_K";
      aliases = [
        "Edge0/Edge0"
        "edge0-145b-q3k"
      ];
      portOffset = 14;
      useModelName = "edge0-145b";
      inherit (cfg) contextSize;
      vision = false;
    };

    systemd.services.edge0-145b = {
      description = "edge0-strata server (Edge0-145B Q3_K)";
      environment = {
        HOME = home;
      }
      // lib.optionalAttrs llm.router.enable {
        STRATA_ALLOWED_HOSTS = lib.concatStringsSep "," [
          config.networking.hostName
          "${config.networking.hostName}:${toString llm.port}"
        ];
      };
      serviceConfig = {
        User = llm.user;
        RuntimeDirectory = "edge0-145b";
        ExecStartPre = [ "${localLLM.waitGpuFree}" ];
        ExecStart = "${fhs}/bin/edge0-fhs ${start}";
        TimeoutStartSec = localLLM.startTimeoutSec;
        TimeoutStopSec = "60s";
        Restart = "on-failure";
        RestartSec = "60s";
      };
    };
  };
}
