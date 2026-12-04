{
  config,
  lib,
  pkgs,
  localLLM,
  ...
}:
let
  llm = config.bundles.local_LLM;
  cfg = llm.ninfer;

  home = "/home/${llm.user}";

  # NInfer-all (iamwavecut/ninfer-all) ships a prebuilt C++/CUDA runtime with its own CUDA
  # libraries, so Nix only unpacks the release and runs it in an FHS env for the loader and libc++.
  # Releases are withdrawn when a newer one lands, so bump the release, build and hash together,
  # taking the hash from the release's SHA256SUMS file (the GitHub asset digest).
  release = "2026-11-29.1";
  build = "ninfer-linux-x64-cuda13.4-sm75-80-86-89-120a-cbf1e8d777fc";
  src = pkgs.fetchurl {
    url = "https://github.com/iamwavecut/ninfer-all/releases/download/${release}/${build}.tar.gz.001";
    name = "${build}.tar.gz";
    sha256 = "a1229adf1f4bb8326b36f9fad03cf08546b1bafa39ad22ab23413734f9254d1d";
  };

  ninfer = pkgs.runCommand "ninfer-all-${release}" { } ''
    mkdir -p $out
    tar -xzf ${src} -C $out --strip-components=1
  '';

  fhs = pkgs.buildFHSEnv {
    name = "ninfer-fhs";
    targetPkgs =
      p: with p; [
        openssl
        zlib
        stdenv.cc.cc.lib
        numactl
        bash
        coreutils
      ];
    runScript = "bash";
  };

  inkling = {
    models = "${home}/models/inkling-2-mini-ninfer";
    file = "Inkling-2-Mini-GSQ-RCO-IQ3_S-ninfer-v3.ninfer";
    modelId = "inkling-2-mini-gsq-rco-iq3_s";
    # WaveCut's NInfer v3 conversion of ISTA-DASLab's GSQ-RCO IQ3_S (12 GiB), pinned.
    url = "https://huggingface.co/WaveCut/Inkling-2-Mini-GSQ-RCO-IQ3_S-NInfer-v3/resolve/bf276ad3f8dabd55c8a5cad641f54239e2215a17/Inkling-2-Mini-GSQ-RCO-IQ3_S-ninfer-v3.ninfer";
    sha256 = "608d02159ef2cada323496d615c91d20a193a025d6c18f2e8651a34927aae03a";
  };

  # Downloads the model on first start. The file is written as <name>.part and moved into place
  # only once its SHA-256 matches, so a file that exists is a verified one.
  fetchModel = pkgs.writeShellScript "ninfer-inkling-fetch" ''
    set -eu
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.curl
      ]
    }
    mkdir -p ${lib.escapeShellArg inkling.models}
    cd ${lib.escapeShellArg inkling.models}
    if [ ! -e ${inkling.file} ]; then
      echo "downloading ${inkling.file}"
      curl -fL --retry 5 -C - -o ${inkling.file}.part ${lib.escapeShellArg inkling.url}
      echo "${inkling.sha256}  ${inkling.file}.part" | sha256sum -c -
      mv ${inkling.file}.part ${inkling.file}
    fi
  '';

  start = pkgs.writeShellScript "ninfer-inkling-start" ''
    set -eu
    cd ${ninfer}
    exec ./ninfer-serve ${inkling.models}/${inkling.file} \
      --model-id ${inkling.modelId} \
      --host ${localLLM.bindHost} --port ${toString (localLLM.portFor 13)} \
      --devices 0 \
      --kv-dtype ${cfg.inkling.kvDtype} --max-context ${toString cfg.inkling.contextSize} \
      --spec dflash2 --draft-tokens 7 --draft-min-p 0.7 \
      ${lib.optionalString cfg.inkling.vision "--vision --vision-residency overlay --vision-max-merged 512"} \
      ${lib.optionalString cfg.inkling.requestLog "--request-log-jsonl ${localLLM.logDir}/inkling.requests.jsonl"} \
      ${lib.escapeShellArgs cfg.inkling.extraArgs}
  '';
in
{
  options.bundles.local_LLM.ninfer = {
    enable = lib.mkEnableOption "NInfer-all model servers (C++/CUDA engine, OpenAI-compatible)";

    inkling = {
      enable = lib.mkEnableOption ''
        Inkling-2-Mini GSQ-RCO IQ3_S on NInfer, as `Inkling 2 Mini GSQ-RCO`. It runs on GPU 0
        (the 16 GB card) alone with every expert resident and DFlash 2 drafting: about 140-165
        tok/s on long prompts and 210-280 on code, with prefill near 2,900-3,300 tok/s
      '';

      contextSize = lib.mkOption {
        type = lib.types.int;
        default = 131072;
        description = "Context in tokens. mxfp8 KV at 131,072 leaves about 465 MiB free on a 16 GB card.";
      };

      kvDtype = lib.mkOption {
        type = lib.types.str;
        default = "mxfp8";
        example = "rk4v4";
        description = "KV storage (--kv-dtype). rk4v4 reaches about 229,376 tokens in the same memory.";
      };

      vision = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Accept images (--vision with --vision-residency overlay, at most 512 merged tokens per
          item). The tower stays in pinned host RAM and borrows a 77 MiB window plus about 216 MiB
          of workspace per image on GPU 0, so it costs about 96 MiB of the card's free memory
          (465 -> 369 MiB at 131K) and no measurable decode speed. NInfer cannot place the tower on
          a second GPU, and `cpu` residency is refused for Inkling 2.
        '';
      };

      requestLog = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          NInfer's structured request log, into
          `bundles.local_LLM.logDir/inkling.requests.jsonl`: full-precision token, cache,
          drafter and planner records per request, in one file that is never rotated. It holds
          no generated text (the router recorder keeps that) and never an API key.
        '';
      };

      extraArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Extra ninfer-serve arguments.";
      };
    };
  };

  config = lib.mkIf (llm.enable && cfg.enable && cfg.inkling.enable) {
    bundles.local_LLM.units.ninfer-inkling = {
      # The name Pi lists it under.
      routerName = "Inkling 2 Mini GSQ-RCO";
      provider = "NInfer";
      displayName = "Inkling-2-Mini · IQ3_S";
      aliases = [
        "NInfer/Inkling"
        "inkling-2-mini-iq3s"
      ];
      # Its template takes a thinking-effort number, which the NInfer server fills from the
      # request's reasoning_effort.
      thinkingFormat = null;
      portOffset = 13;
      useModelName = inkling.modelId;
      inherit (cfg.inkling) contextSize vision;
    };

    systemd.services.ninfer-inkling = {
      description = "NInfer server (Inkling-2-Mini GSQ-RCO IQ3_S)";
      environment.HOME = home;
      serviceConfig = {
        User = llm.user;
        # The first start downloads the 12 GiB model.
        ExecStartPre = [
          "${localLLM.waitGpuFree}"
          "${fetchModel}"
        ]
        ++ lib.optional cfg.inkling.requestLog "${localLLM.makeLogDir}";
        ExecStart = "${fhs}/bin/ninfer-fhs ${start}";
        TimeoutStartSec = localLLM.startTimeoutSec;
        TimeoutStopSec = "60s";
        Restart = "on-failure";
        RestartSec = "60s";
      };
    };
  };
}
