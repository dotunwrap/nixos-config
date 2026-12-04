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
  release = "2026-12-04.1";
  build = "ninfer-linux-x64-cuda13.4-sm75-80-86-89-120a-cd09a9043d63";
  src = pkgs.fetchurl {
    url = "https://github.com/iamwavecut/ninfer-all/releases/download/${release}/${build}.tar.gz.001";
    name = "${build}.tar.gz";
    sha256 = "d357682948ed70647569fc4c514f760d250aca8e7ec58673209714cf0250f6b3";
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

  # Qwen4-35B-A3B on NInfer: Unsloth's UD-IQ4_XS GGUF (about 19 GiB of weights with the MTP block;
  # its second shard is only the n-gram table), converted here to an NInfer v3 artifact with the Vision
  # tower and the MTP block. WaveCut publishes no IQ4_XS artifact (only IQ1_S, Q4_K_M and Q8_0), so
  # the rebuild converts it with NInfer-all's own converter, from the commit the release above is
  # built from: about 45 s and 3 GB of RAM (the output differs byte for byte between runs, so no hash is pinned). The n-gram table
  # is WaveCut's IQ4_NL artifact, which is the table shard of every Unsloth quant from UD-IQ1_S to
  # UD-Q4_K_XL, so it fits any of them.
  ninferSource = pkgs.fetchFromGitHub {
    owner = "iamwavecut";
    repo = "ninfer-all";
    rev = "cd09a9043d639a0eeadd315f60e6db1c4c4542f1";
    hash = "sha256-3aYPrrK3PLpJNsm+G8ds1LjBEPDfMkO2LbexGHjXyfE=";
  };

  converterPython = pkgs.python3.withPackages (ps: [
    ps.numpy
    ps.torch
    ps.gguf
    ps.safetensors
  ]);

  # What the converter's `--model` needs of Qwen/Qwen4-35B-A3B: the configuration, the processor
  # files and the tokenizer-compat folder (revision 849378c8), not the safetensors.
  qwenConfig = pkgs.linkFarm "qwen4-35b-a3b-config" (
    map
      (f: {
        inherit (f) name;
        path = pkgs.fetchurl {
          url = "https://huggingface.co/Qwen/Qwen4-35B-A3B/resolve/849378c8/${f.name}";
          name = lib.replaceStrings [ "/" ] [ "-" ] f.name;
          inherit (f) hash;
        };
      })
      [
        {
          name = "config.json";
          hash = "sha256-FPGnQw0a9kHFRa1Uv/PAVBmU3FqAYc1YJF/29ISgsbo=";
        }
        {
          name = "configuration.json";
          hash = "sha256-j6IJ7xisU96gxHz41vTpLJB1ZaSXG+5BPBdy4xSiUfo=";
        }
        {
          name = "generation_config.json";
          hash = "sha256-/XrtpLHFwjyAOBqzKga95modqaAmajrnXv9zlcg6Cfw=";
        }
        {
          name = "preprocessor_config.json";
          hash = "sha256-h/Ic9bwsVNOTKub5waenuuT6CPYip4uSJC/ykfGqrTs=";
        }
        {
          name = "processor_config.json";
          hash = "sha256-fZp4NP5vGxUQFC+ZAC1RzvFlR2GXaSVkLwiZe03Cdq8=";
        }
        {
          name = "tokenizer_config.json";
          hash = "sha256-kFykENeS5qw1DIswR/SepRq16aLoPwVCJqaM9FgRLRU=";
        }
        {
          name = "video_preprocessor_config.json";
          hash = "sha256-yE6cXnnT0Ft83Rk2KgPZtBzBzBr0xBt92r45nBYoqFo=";
        }
        {
          name = "tiktoken.model";
          hash = "sha256-CWKnBeMbvkoifv0oAXJArZc3ilrrFuoPoLgYBI3acxU=";
        }
        {
          name = "tokenizer-compat/chat_template.jinja";
          hash = "sha256-M9j+HLxJszIK9K/lSwC5yxTb8mdF4ihPpgG79G65WOA=";
        }
        {
          name = "tokenizer-compat/merges.txt";
          hash = "sha256-yBbY93BTz1LE4/fsoTBGCz9sxywerDG7AlHbOKhqdd0=";
        }
        {
          name = "tokenizer-compat/tokenizer.json";
          hash = "sha256-rPuLXxrv5bZwXLM/S9guBSXvzWwmZY8moVOXaWmDJi4=";
        }
        {
          name = "tokenizer-compat/tokenizer_config.json";
          hash = "sha256-MW7KgHW+3bB6ezE1feJS0KIIueVQ1E7HI0WeRsja/ak=";
        }
        {
          name = "tokenizer-compat/vocab.json";
          hash = "sha256-rwCqgK8cdZa4E/b0Ej/8cHka6vz5A/ZtxVBs+Nk7e0I=";
        }
      ]
  );

  qwen4 =
    let
      unsloth =
        file:
        "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/${file}";
      tableRepo = "WaveCut/Qwen4-35B-A3B-ngram-table-NInfer-v3";
    in
    rec {
      models = "${home}/models/qwen4-35b-a3b-ninfer";
      # Unsloth's files, which the converter reads (the same ones the Strata variant would use).
      sourceDir = "${home}/models/qwen4-35b-a3b-iq4xs";
      file = "Qwen4-35B-A3B-UD-IQ4_XS-ninfer-v3.ninfer";
      table = "Qwen4-35B-A3B-ngram-table-IQ4_NL-ninfer-v3.ninfer";
      modelId = "qwen4-35b-a3b-ud-iq4_xs";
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
      tableFiles = [
        {
          name = table;
          url = "https://huggingface.co/${tableRepo}/resolve/cdc3c11e343bb7dbe941dcbc80b13638f8ef34e5/${table}";
          sha256 = "3e80ff27db61a06ada8e8357b68be81318159396b86e38254c9fa235d56c7c24";
        }
      ];
    };

  # Converts the artifact when it is missing. It is written as .part and moved into place only when
  # the converter succeeds, so an artifact that exists is a complete one. Delete it to rebuild it.
  qwen4Convert = pkgs.writeShellScript "ninfer-qwen4-convert" ''
    set -eu
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    export PYTHONDONTWRITEBYTECODE=1
    out=${lib.escapeShellArg "${qwen4.models}/${qwen4.file}"}
    if [ ! -e "$out" ]; then
      echo "converting $out from Unsloth's UD-IQ4_XS"
      rm -f "$out.part" "$out.part.conversion.json"
      cd ${ninferSource}
      ${converterPython}/bin/python3 -m tools.convert --model ${qwenConfig} \
        --recipe qwen3_8_flash_next_gguf --components text,vision,mtp \
        --source gguf=${qwen4.sourceDir}/${qwen4.shard1} \
        --source ngram=${qwen4.sourceDir}/${qwen4.shard2} \
        --source vision=${qwen4.sourceDir}/${qwen4.mmproj} \
        --device cpu --rows-per-chunk 65536 \
        --name qwen4-35b-a3b --out "$out.part"
      mv "$out.part.conversion.json" "$out.conversion.json"
      mv "$out.part" "$out"
    fi
  '';

  # What the oneshot fetch unit runs: download the pinned inputs, then convert.
  qwen4Prepare = pkgs.writeShellScript "ninfer-qwen4-prepare" ''
    set -eu
    ${localLLM.fetchFiles {
      dir = qwen4.sourceDir;
      files = qwen4.sources;
    }}
    ${localLLM.fetchFiles {
      dir = qwen4.models;
      files = qwen4.tableFiles;
    }}
    ${qwen4Convert}
  '';

  qwen4Start = pkgs.writeShellScript "ninfer-qwen4-start" ''
    set -eu
    cd ${ninfer}
    exec ./ninfer-serve ${qwen4.models}/${qwen4.file} \
      --ngram-table ${qwen4.models}/${qwen4.table} \
      --model-id ${qwen4.modelId} \
      --host ${localLLM.bindHost} --port ${toString (localLLM.portFor 15)} \
      ${
        if lib.length cfg.qwen4.devices == 1 then
          "--device ${toString (lib.head cfg.qwen4.devices)}"
        else
          "--devices ${lib.concatMapStringsSep "," toString cfg.qwen4.devices}"
      } \
      --expert-residency ${cfg.qwen4.expertResidency} \
      --kv-dtype ${cfg.qwen4.kvDtype} --max-context ${toString cfg.qwen4.contextSize} \
      --spec mtp --draft-tokens 3 \
      ${lib.optionalString cfg.qwen4.vision "--vision --vision-max-merged 512"} \
      ${lib.optionalString cfg.qwen4.requestLog "--request-log-jsonl ${localLLM.logDir}/qwen4.requests.jsonl"} \
      ${lib.escapeShellArgs cfg.qwen4.extraArgs}
  '';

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
    qwen4 = {
      enable = lib.mkEnableOption ''
        Qwen4-35B-A3B (Unsloth UD-IQ4_XS, converted to an NInfer artifact) on NInfer, as
        `Qwen4-35B-A3B`, with MTP drafting and the Vision tower. When the system is rebuilt the
        inputs download (Unsloth's GGUF, 33 GB, into ~/models/qwen4-35b-a3b-iq4xs, and the n-gram
        table, 12 GB) and the artifact (21 GB) is converted into ~/models/qwen4-35b-a3b-ninfer
      '';

      devices = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [
          0
          1
        ];
        description = ''
          CUDA devices (one pipeline stage each when there are several). The default is both cards
          with every expert on the GPUs: measured 137-169 tok/s decode with MTP, 131k context and
          vision, 3.5 GiB of VRAM left and only about 7 GiB of host RAM in use. The 22.8 GiB
          UD-Q4_K_M artifact did not fit this way (out of memory at startup) and needed the experts
          in host RAM, which pins about 20 GB of RAM.
        '';
      };

      expertResidency = lib.mkOption {
        type = lib.types.enum [
          "device"
          "host"
          "disk"
        ];
        default = "device";
        description = ''
          Where the MoE experts live (--expert-residency): on the GPUs, in pinned host RAM (a device
          cache holds the hot ones; slower to decode and about 20 GB of RAM), or read from disk.
        '';
      };

      contextSize = lib.mkOption {
        type = lib.types.int;
        default = 131072;
        description = "Context in tokens.";
      };

      kvDtype = lib.mkOption {
        type = lib.types.str;
        default = "int8";
        description = "KV storage (--kv-dtype). int8 halves bf16, which matters with only about 430 MiB of the card free.";
      };

      vision = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Accept images (--vision, at most 512 merged tokens per item). Qwen4-35B-A3B runs its Vision
          tower resident on the device only: NInfer refuses the overlay and cpu residencies, so
          this takes about 1 GB of VRAM plus workspace.
        '';
      };

      requestLog = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "NInfer's structured request log, into `bundles.local_LLM.logDir/qwen4.requests.jsonl`.";
      };

      extraArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Extra ninfer-serve arguments.";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (llm.enable && cfg.enable && cfg.inkling.enable) {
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
    })

    (lib.mkIf (llm.enable && cfg.enable && cfg.qwen4.enable) {
      bundles.local_LLM.units.ninfer-qwen4 = {
        routerName = "Qwen4-35B-A3B";
        provider = "NInfer";
        displayName = "Qwen4-35B-A3B · UD-IQ4_XS";
        aliases = [
          "NInfer/Qwen4"
          "qwen4-35b-a3b-iq4xs"
        ];
        # The template takes a reasoning effort (xhigh|high|low|off) through the system message,
        # which the NInfer server fills from the request's reasoning_effort, as for Inkling.
        thinkingFormat = null;
        portOffset = 15;
        useModelName = qwen4.modelId;
        inherit (cfg.qwen4) contextSize vision;
      };

      # The model's files download when the system is rebuilt, not on first use; the unit
      # requires the download, so a start before it ends waits for it.
      systemd.services.ninfer-qwen4-fetch = lib.recursiveUpdate (localLLM.fetchUnit qwen4Prepare) {
        environment.HOME = home;
      };

      systemd.services.ninfer-qwen4 = {
        description = "NInfer server (Qwen4-35B-A3B UD-IQ4_XS)";
        environment.HOME = home;
        requires = [ "ninfer-qwen4-fetch.service" ];
        after = [ "ninfer-qwen4-fetch.service" ];
        serviceConfig = {
          User = llm.user;
          ExecStartPre = [
            "${localLLM.waitGpuFree}"
          ]
          ++ lib.optional cfg.qwen4.requestLog "${localLLM.makeLogDir}";
          ExecStart = "${fhs}/bin/ninfer-fhs ${qwen4Start}";
          TimeoutStartSec = localLLM.startTimeoutSec;
          TimeoutStopSec = "60s";
          Restart = "on-failure";
          RestartSec = "60s";
        };
      };
    })
  ];
}
