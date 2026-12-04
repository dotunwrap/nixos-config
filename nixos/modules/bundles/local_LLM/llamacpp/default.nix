{
  config,
  lib,
  pkgs,
  localLLM,
  ...
}:
let
  llm = config.bundles.local_LLM;
  cfg = llm.llamacpp;

  home = "/home/${llm.user}";

  llamaCpp = import ./package.nix { inherit pkgs; };

  qwenConfig = import ../qwen4-config.nix { inherit lib pkgs; };

  # The converter's imports: torch and transformers only read the tokenizer and write tensors.
  converterPython = pkgs.python3.withPackages (ps: [
    ps.numpy
    ps.torch
    ps.gguf
    ps.safetensors
    ps.transformers
    ps.sentencepiece
    ps.protobuf
  ]);

  qwen4 =
    let
      unsloth =
        file:
        "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/${file}";
      radixark =
        file:
        "https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2/resolve/cb9d9b21871526620506c9a6fb4d3f5ffff1bdc7/${file}";
    in
    rec {
      # Unsloth's files, shared with the NInfer variant (its converter reads the same ones), so a
      # host that runs both downloads them once.
      sourceDir = "${home}/models/qwen4-35b-a3b-iq4xs";
      shard1 = "Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf";
      shard2 = "Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf";
      mmproj = "mmproj-BF16.gguf";
      sources = [
        {
          name = shard1;
          url = unsloth "UD-IQ4_XS/${shard1}";
          sha256 = "513d029c8c267ee07c9d6742dd9958629bb73d4046604524ce3a6734b813120c";
        }
        {
          name = shard2;
          url = unsloth "UD-IQ4_XS/${shard2}";
          sha256 = "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4";
        }
        {
          name = mmproj;
          url = unsloth mmproj;
          sha256 = "db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e";
        }
      ];

      # RadixArk's DFlash2 drafter as published (BF16 safetensors), and the GGUF made from it.
      draftSourceDir = "${home}/models/qwen4-35b-a3b-dflash2";
      draftSources = [
        {
          name = "config.json";
          url = radixark "config.json";
          sha256 = "62812584d0cb5a1824a8141d7996cd546a97df952fe785a8e6e0c07e96a0801f";
        }
        {
          name = "model.safetensors";
          url = radixark "model.safetensors";
          sha256 = "50dd263ecee4e8e8ec26c1a7c3d3b9630450305483c35cad2f4b60cb7ad3dc9d";
        }
      ];
      models = "${home}/models/qwen4-35b-a3b-llamacpp";
      draft = "Qwen4-35B-A3B-DFlash2-Q8_0.gguf";
    };

  # Converts the drafter with the PR's own converter when the GGUF is missing (about 10 s and 2 GB
  # of RAM). Written as .part and moved into place only on success.
  convertDraft = pkgs.writeShellScript "llamacpp-qwen4-convert-draft" ''
    set -eu
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    export PYTHONDONTWRITEBYTECODE=1
    mkdir -p ${lib.escapeShellArg qwen4.models}
    out=${lib.escapeShellArg "${qwen4.models}/${qwen4.draft}"}
    if [ ! -e "$out" ]; then
      echo "converting $out"
      rm -f "$out.part"
      cd ${llamaCpp.src}
      ${converterPython}/bin/python3 convert_hf_to_gguf.py ${qwen4.draftSourceDir} \
        --target-model-dir ${qwenConfig} --outtype q8_0 --outfile "$out.part"
      mv "$out.part" "$out"
    fi
  '';

  prepare = pkgs.writeShellScript "llamacpp-qwen4-prepare" ''
    set -eu
    ${localLLM.fetchFiles {
      dir = qwen4.sourceDir;
      files = qwen4.sources;
    }}
    ${localLLM.fetchFiles {
      dir = qwen4.draftSourceDir;
      files = qwen4.draftSources;
    }}
    ${convertDraft}
  '';

  start = pkgs.writeShellScript "llamacpp-qwen4-start" ''
    set -eu
    exec ${llamaCpp}/bin/llama-server \
      -m ${qwen4.sourceDir}/${qwen4.shard1} \
      ${lib.optionalString cfg.qwen4.vision "--mmproj ${qwen4.sourceDir}/${qwen4.mmproj}"} \
      -md ${qwen4.models}/${qwen4.draft} \
      --spec-type draft-dflash2 --spec-draft-n-max ${toString cfg.qwen4.draftTokens} \
      -ngl 99 -ngld 99 -ts ${cfg.qwen4.tensorSplit} \
      -c ${toString cfg.qwen4.contextSize} -fa on \
      -ctk ${cfg.qwen4.kvType} -ctv ${cfg.qwen4.kvType} \
      --jinja --alias ${cfg.qwen4.modelId} \
      --host ${localLLM.bindHost} --port ${toString (localLLM.portFor 17)} \
      ${lib.escapeShellArgs cfg.qwen4.extraArgs}
  '';
in
{
  options.bundles.local_LLM.llamacpp = {
    enable = lib.mkEnableOption "llama.cpp servers (built from a pull request, CUDA for sm_89)";

    qwen4 = {
      enable = lib.mkEnableOption ''
        Qwen4-35B-A3B on llama.cpp (Unsloth UD-IQ4_XS) with RadixArk's DFlash2 drafter
        (ggml-org/llama.cpp#33695), split over both cards, as `Qwen4-35B-A3B DFlash2`. A rebuild
        downloads the files, converts the drafter and builds llama.cpp from the pull request
      '';

      contextSize = lib.mkOption {
        type = lib.types.int;
        default = 163840;
        description = ''
          Context in tokens. With vision on, 163,840 fits (15.5 and 11.2 GB used of the 16 and 12 GB
          cards); 196,608 and above run out of memory.
        '';
      };

      kvType = lib.mkOption {
        type = lib.types.str;
        default = "q8_0";
        description = "KV cache type (-ctk and -ctv).";
      };

      tensorSplit = lib.mkOption {
        type = lib.types.str;
        default = "16,12";
        description = "Share of the model for each card (-ts), in card order.";
      };

      draftTokens = lib.mkOption {
        type = lib.types.ints.between 1 7;
        default = 5;
        description = "Drafts per round (--spec-draft-n-max); the drafter verifies 8 tokens a step.";
      };

      vision = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Load Unsloth's BF16 vision projector (--mmproj), about 1 GB of VRAM.";
      };

      modelId = lib.mkOption {
        type = lib.types.str;
        default = "qwen4-35b-a3b-ud-iq4_xs-dflash2";
        description = "The id the server reports for itself (--alias).";
      };

      extraArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Extra llama-server arguments.";
      };
    };
  };

  config = lib.mkIf (llm.enable && cfg.enable && cfg.qwen4.enable) {
    bundles.local_LLM.units.llamacpp-qwen4 = {
      routerName = "Qwen4-35B-A3B DFlash2";
      provider = "LlamaCpp";
      displayName = "Qwen4-35B-A3B · UD-IQ4_XS · DFlash2";
      aliases = [
        "LlamaCpp/Qwen4"
        "qwen4-35b-a3b-dflash2"
      ];
      # The template takes a reasoning effort through the system message; the server's own
      # chat_template_kwargs reach it as sent.
      thinkingFormat = null;
      # The template takes low, high and xhigh (and off); llama-server answers any other
      # reasoning_effort with a 400.
      thinkingLevelMap = {
        minimal = null;
        medium = null;
        xhigh = "xhigh";
      };
      portOffset = 17;
      useModelName = cfg.qwen4.modelId;
      inherit (cfg.qwen4) contextSize vision;
    };

    # The model's files download when the system is rebuilt, not on first use; the unit requires
    # the download, so a start before it ends waits for it.
    systemd.services.llamacpp-qwen4-fetch = lib.recursiveUpdate (localLLM.fetchUnit prepare) {
      environment.HOME = home;
    };

    systemd.services.llamacpp-qwen4 = {
      description = "llama.cpp server (Qwen4-35B-A3B UD-IQ4_XS, DFlash2)";
      environment.HOME = home;
      requires = [ "llamacpp-qwen4-fetch.service" ];
      after = [ "llamacpp-qwen4-fetch.service" ];
      serviceConfig = {
        User = llm.user;
        ExecStartPre = [ "${localLLM.waitGpuFree}" ];
        ExecStart = "${start}";
        TimeoutStartSec = localLLM.startTimeoutSec;
        TimeoutStopSec = "60s";
        Restart = "on-failure";
        RestartSec = "60s";
      };
    };
  };
}
