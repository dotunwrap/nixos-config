{
  config,
  lib,
  pkgs,
  localLLM,
  ...
}:
let
  llm = config.bundles.local_LLM;
  cfg = llm.strata;

  home = "/home/${llm.user}";

  # Strata ships as a prebuilt Python + CUDA bundle, so it needs an FHS loader. Nix doesn't build
  # it: it fetches upstream's release tarballs (the same files `strata update` downloads, checked
  # against the release's SHA256SUMS.txt and the signed feed) and unpacks them into the store. A
  # release only re-ships the components that changed, so each one names the release it came from.
  # Bump the releases, versions and hashes together, taking them from the release's
  # strata-feed.json: Control (the Terminal, which holds the server) and the Qwen engine.
  controlRelease = "v0.2.23";
  controlVersion = "0.1.70";
  engineRelease = "v0.2.22";
  engineVersion = "0.1.69";
  engineFolder = "${engineVersion}-linux-x86_64-cuda-cuda13";

  fetchRelease =
    release: name: sha256:
    pkgs.fetchurl {
      url = "https://github.com/Niko1221/Strata/releases/download/${release}/${name}";
      inherit name sha256;
    };

  controlSha256 = "f38d85bd5bd19393808e2bd0c7867e34c4fed968065371d77f37c11c451eeb6a";
  controlSrc =
    fetchRelease controlRelease "strata-control-${controlVersion}-linux-x86_64.tar.gz"
      controlSha256;
  engineSrc =
    fetchRelease engineRelease "strata-engine-${engineVersion}-linux-x86_64-cuda-cuda13.tar.gz"
      "85e2cb1f1624269eeb42c21b2693400ee898625bccb5be994ff101d3474f083f";

  # The component folder (STRATA_COMPONENTS_DIR) as `strata update` would have left it. Control is
  # unpacked inside it rather than linked in: Strata refuses an active.json whose folder resolves
  # outside the control folder.
  components = pkgs.runCommand "strata-components-${controlVersion}" { } ''
    mkdir -p $out/control/${controlVersion} $out/engine/${engineFolder}
    tar -xzf ${controlSrc} -C $out/control/${controlVersion}
    tar -xzf ${engineSrc} -C $out/engine/${engineFolder}
    echo '${
      builtins.toJSON {
        version = controlVersion;
        folder = controlVersion;
        sha256 = controlSha256;
      }
    }' > $out/control/active.json
  '';
  control = "${components}/control/${controlVersion}";
  engine = "${components}/engine/${engineFolder}";

  fhs = pkgs.buildFHSEnv {
    name = "strata-fhs";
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

  # The PLE (n-gram) table the Gyro noPLE files lack. Any of Delgon's tables fits any Gyro file.
  pleTable = "${home}/models/qwen3.8-flash-next-ple/Qwen3.8-Flash-Next-PLE-IQ4_NL.gguf";

  # The tuned `strata launch` preset's dflash2 drafter. It is trained on Flash-Next, so every variant
  # that keeps Flash-Next's architecture and tokenizer loads it; only the acceptance rate differs
  # for the pruned, requantized and fine-tuned ones. --draft-conf 0.7 is upstream's tuned value and
  # measured best on the Coder here (0.35 was clearly slower; MTP --spec 3 sat in between).
  dflash2Draft = [
    "--draft"
    "dflash2"
    "--draft-model"
    "${home}/dflash2/qwen3.8-flash-next-dflash2.q4_0-selq4.pack"
    "--draft-fallback"
    "none"
    "--mtp-draft-vocab"
    "${home}/dflash2/draft_vocab.bin"
    "--spec"
    "6"
    "--draft-conf"
    "0.7"
  ];

  # One Strata server per model file set. Both read the same engine and share the GPUs, so the
  # router runs one at a time like every other unit.
  variants = {
    strata = {
      description = "Strata server (Qwen3.8-Flash-Next IQ3_XXS)";
      routerName = "Qwen3.8-FN GSQ-RCO";
      displayName = "Qwen3.8-FN · IQ3_XXS";
      aliases = [
        "Strata/Qwen"
        "FN-125b-a6b-iq3xxs"
        "fn125b-base-iq3xxs"
      ];
      portOffset = 4;
      modelName = "qwen3.8-flash-next-iq3_xxs";
      models = "${home}/models/ista-iq3xxs";
      files = "Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS";
      pleShard = true;
      mmproj = "mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      pack = "${home}/packs/iq3_xxs";
      profile = "expert-profile.bin";
      # 47 GB of experts do not fit in RAM, so they are read through the OS file cache.
      kv = "int8";
      experts = "--mmap-experts";
      extra = [ ];
      draft = dflash2Draft;
    };

    strata-coder = {
      description = "Strata server (Qwen3.8-Flash-Next Coder IQ1_M)";
      routerName = "Qwen3.8-FN GSQ-RCO Coder";
      displayName = "Qwen3.8-FN · IQ1_M";
      aliases = [
        "Strata/Coder"
        "FN-125b-a6b-coder-iq1m"
        "fn125b-coder-iq1m"
      ];
      portOffset = 5;
      modelName = "qwen3.8-flash-next-coder-iq1_m";
      models = "${home}/models/coder-iq1m";
      files = "Qwen3.8-Flash-Next-GSQ-RCO-IQ1_M";
      pleShard = true;
      mmproj = "mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      pack = "${home}/packs/coder_iq1_m";
      profile = "expert-profile-coder.bin";
      # The experts the GPU cache does not hold are read through the OS page cache, which uses
      # about 11 GB less RAM than --resident-experts (the Strata monitor's RAM tier stays empty).
      # Cold prompts read slower until the cache warms: 629-1,018 tok/s against 2,200+ resident
      # on a 5K-token first request, and about 18% slower at 16K; within 3% at 95K.
      kv = "int8";
      experts = "--mmap-experts";
      # Leave 300 MiB per card instead of the default 700, so the GPU expert cache gets the rest
      # (cards at about 95-97% instead of 91-94%).
      # --kv-resident keeps 32768 cells of K/V per layer in VRAM and the rest in pinned RAM, which
      # frees VRAM for expert slots (about 3.6 GB of RAM at 256K context with int8).
      extra = [
        "--vram-reserve-mib"
        "300"
        "--kv-resident"
        "32768"
        # Prompt chunks sized for the layer split, at the b/a ratio calibration measured best:
        # about 18% faster prompt reading on long prompts, decode unchanged.
        "--prefill-pipe"
        "1536"
      ];
      # The Coder's MTP draft layer, fetched once by `strata launch --family coder --model iq1_m
      # --mtp on --model-path ~/models/coder-iq1m` into ~/mtp/rt. A native (IQ) pack needs --spec
      # T (T >= 2). Measured 94 tok/s at 77% acceptance, against about 65 tok/s with prompt lookup.
      draft = dflash2Draft;
    };

    # Abiray's Orca-Abliterated Coder (GSQ-RCO IQ1_M): the same file layout as the ISTA Coder, so it
    # is served with the Coder's settings. Shard 2 (the PLE table) is the base model's, symlinked.
    strata-orca-coder = {
      description = "Strata server (Qwen3.8-Flash-Next Orca-Abliterated Coder IQ1_M)";
      routerName = "Qwen3.8-FN Orca-Abliterated GSQ-RCO Coder";
      displayName = "Qwen3.8-FN · IQ1_M";
      aliases = [
        "Strata/Coder-Orca"
        "FN-125b-a6b-orca-coder-uncensored-iq1m"
        "fn125b-coder-orca-unc-iq1m"
      ];
      portOffset = 10;
      modelName = "qwen3.8-flash-next-orca-coder-iq1_m";
      models = "${home}/models/orca-coder-iq1m";
      files = "Qwen3.8-Flash-Next-GSQ-RCO-IQ1_M";
      pleShard = true;
      mmproj = "mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      pack = "${home}/packs/orca_coder_iq1_m";
      profile = "expert-profile-coder.bin";
      kv = "int8";
      experts = "--mmap-experts";
      extra = [
        "--vram-reserve-mib"
        "300"
        "--kv-resident"
        "32768"
        "--prefill-pipe"
        "1536"
      ];
      draft = dflash2Draft;
    };

    strata-swift = {
      description = "Strata server (Swift 1.5 Qwen3.8-Flash-Next IQ3_XXS)";
      routerName = "Swift 1.5 Qwen3.8-FN GSQ-RCO";
      displayName = "Qwen3.8-FN · IQ3_XXS";
      aliases = [
        "Strata/Swift"
        "swift-1.5-FN-125b-a6b-iq3xxs"
        "fn125b-swift1.5-iq3xxs"
      ];
      portOffset = 7;
      modelName = "swift-1.5-qwen3.8-flash-next-iq3_xxs";
      models = "${home}/models/swift-1.5-iq3xxs";
      files = "Swift-Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS";
      # Swift's shards are a plain size split (layers 0-12 plus the PLE table in shard 1, layers
      # 13-47 in shard 2), so there is no separate PLE file: the engine finds the table in shard 1
      # and `--ple-gguf` is left out. Built with tools/iq_pack.py (see ~/packs/swift_iq3_xxs/build.log).
      pleShard = false;
      # Swift's own mmproj is not downloaded; the base model's picture reader is shared.
      mmproj = "../ista-iq3xxs/mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      pack = "${home}/packs/swift_iq3_xxs";
      # Swift is a fine-tune of the same model, so the base IQ3_XXS expert profile is reused.
      profile = "expert-profile.bin";
      kv = "int8";
      experts = "--mmap-experts";
      extra = [ ];
      # What `strata launch --family swift` picks: the MTP draft layer, with the same settings as
      # the setup-written IQ3_XXS config.
      draft = dflash2Draft;
    };

    # SC117's abliterated Swift 1.5 (GSQ-RCO IQ3_XXS): the same shard layout and quant as the plain
    # Swift above, so it is served the same way. Pack built with tools/iq_pack.py into
    # ~/packs/swift_uncensored_iq3_xxs.
    strata-swift-uncensored = {
      description = "Strata server (Swift 1.5 Abliterated Qwen3.8-Flash-Next IQ3_XXS)";
      routerName = "Swift 1.5 Qwen3.8-FN GSQ-RCO abliterated";
      displayName = "Qwen3.8-FN · IQ3_XXS";
      aliases = [
        "Strata/Swift-Uncensored"
        "swift-1.5-uncensored-FN-125b-a6b-iq3xxs"
        "fn125b-swift1.5-unc-iq3xxs"
      ];
      portOffset = 11;
      modelName = "swift-1.5-uncensored-qwen3.8-flash-next-iq3_xxs";
      models = "${home}/models/swift-1.5-uncensored-iq3xxs";
      files = "Swift-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-IQ3_XXS";
      pleShard = false;
      mmproj = "../ista-iq3xxs/mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      pack = "${home}/packs/swift_uncensored_iq3_xxs";
      profile = "expert-profile.bin";
      kv = "int8";
      experts = "--mmap-experts";
      extra = [ ];
      draft = dflash2Draft;
    };

    # agentionai's Gyro quants (trellis experts, Hadamard-rotated) are one noPLE file each: the
    # n-gram table is the separate PLE GGUF, passed with --ple-gguf. Strata's GYRO.md serves them as
    # --pack plus --native <file>, with the MTP head and the IQ3_XXS expert profile.
    strata-gyro-m = {
      description = "Strata server (Gyro-M TQ2_0 Qwen3.8-Flash-Next)";
      routerName = "Qwen3.8-FN Gyro";
      displayName = "Qwen3.8-FN · TQ2_0";
      aliases = [
        "Strata/Qwen-Gyro"
        "FN-125b-a6b-gyro-m-tq2"
        "fn125b-gyro-m-tq2"
      ];
      portOffset = 8;
      modelName = "gyro-m-qwen3.8-flash-next-tq2_0";
      models = "${home}/models/gyro-m";
      native = "${home}/models/gyro-m/Qwen3.8-Flash-Next-Gyro-M-TQ2_0-noPLE.gguf";
      pleGguf = pleTable;
      mmproj = "../ista-iq3xxs/mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      # The start script builds it when missing: tools/iq_pack.py --gguf <native> --compat-bf16
      pack = "${home}/packs/gyro_m";
      packFlags = [ "--compat-bf16" ];
      profile = "expert-profile.bin";
      # 29.9 GiB of experts do not all fit next to the KV cache; --expert-cache auto streams the
      # rest. Strata's GYRO.md serves the trellis packs without --mmap-experts.
      # Without the mmap flag the engine falls back from its full 29.9 GiB RAM arena (not enough
      # RAM) to a page-locked RAM copy of the experts the GPU cache lacks, read from the file
      # otherwise. --mmap-experts drops that copy: ready in 35-44 s instead of 83-88 s and no
      # swap, but the 12-16 GiB file tier does not stay in the page cache, so every long answer
      # still read 4-11 GB from the drive: decode 34-64 tok/s instead of 66-106, and a 30K-token
      # prompt took 40 s instead of 16 s. Not worth it for an agent client sending hundreds of
      # requests an hour.
      kv = "int8";
      experts = [ ];
      # The Coder's VRAM settings (KV past 32K cells in pinned RAM, 300 MiB reserve per card):
      # the GPU expert cache grows from 13.6 to 17.5 GiB of the 29.9, decode hits go from 82-92%
      # to 95-98%, and warm decode went from 66-94 to 66-123 tok/s on the same prompts. The RAM
      # copy shrinks from 19.8 to 16.6 GiB, which does not change the start time.
      extra = [
        "--vram-reserve-mib"
        "300"
        "--kv-resident"
        "32768"
      ];
      env = {
        # The full 29.9 GiB arena never fits in this machine's free RAM (about 24.5 GiB at most),
        # yet the engine waited 20 s for it on every start before falling back to the RAM copy.
        STRATA_ARENA_RAM_WAIT_S = "0";
        # Leave 3 GiB free instead of 4 so the RAM copy grows (16.6 -> 17.5 GiB) and fewer experts
        # come from the file. With both: ready 88 -> 70 s, a 30K-token prompt 15.5 -> 11.9 s,
        # decode about the same (66-123 -> 77-117 tok/s).
        STRATA_RESIDENT_HEADROOM_GIB = "3";
      };
      draft = dflash2Draft;
    };

    strata-gyro-coder = {
      description = "Strata server (Gyro-Coder-L TQ3_0 Qwen3.8-Flash-Next)";
      routerName = "Qwen3.8-FN Gyro-Coder";
      displayName = "Qwen3.8-FN · TQ3_0";
      aliases = [
        "Strata/Coder-Gyro"
        "FN-125b-a6b-gyro-coder-l-tq3"
        "fn125b-gyro-coder-l-tq3"
      ];
      portOffset = 9;
      modelName = "gyro-coder-l-qwen3.8-flash-next-tq3_0";
      models = "${home}/models/gyro-coder-l";
      native = "${home}/models/gyro-coder-l/Qwen3.8-Flash-Next-Gyro-Coder-L-TQ3_0-noPLE.gguf";
      pleGguf = pleTable;
      mmproj = "../ista-iq3xxs/mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      pack = "${home}/packs/gyro_coder_l";
      packFlags = [ "--compat-bf16" ];
      profile = "expert-profile-coder.bin";
      kv = "int8";
      experts = [ ];
      extra = [ ];
      draft = dflash2Draft;
      # Server-side sampling defaults; a request's own fields still win.
      sampling = {
        temperature = 0.6;
        top_p = 0.95;
        top_k = 20;
        min_p = 0.05;
      };
    };

    # agentionai's Signal 2 (Qwen3.8-Flash-Next tuned on agentic coding sessions, then Gyro-quantized).
    # Strata has no Signal 2 entry; its card says to load the file as Gyro-M, so this mirrors strata-gyro-m.
    strata-signal-m = {
      description = "Strata server (Signal-2 Gyro-M TQ2_0 Qwen3.8-Flash-Next)";
      routerName = "Signal 2 FN Gyro";
      displayName = "Qwen3.8-FN · TQ2_0";
      aliases = [
        "Strata/Signal-2"
        "FN-125b-a6b-signal2-gyro-m-tq2"
        "fn125b-signal2-gyro-m-tq2"
      ];
      portOffset = 12;
      modelName = "signal-2-gyro-m-qwen3.8-flash-next-tq2_0";
      models = "${home}/models/signal-2-flash-next-gyro-m";
      native = "${home}/models/signal-2-flash-next-gyro-m/Signal-2-Flash-Next-Gyro-M-TQ2_0-noPLE.gguf";
      pleGguf = pleTable;
      mmproj = "../ista-iq3xxs/mmproj-Qwen3.8-Flash-Next-BF16.gguf";
      # The start script builds it when missing: tools/iq_pack.py --gguf <native> --compat-bf16
      pack = "${home}/packs/signal_m";
      packFlags = [ "--compat-bf16" ];
      profile = "expert-profile.bin";
      kv = "int8";
      experts = [ ];
      # Gyro-M's VRAM settings, measured on this model too: GPU expert cache 13.6 -> 17.5 GiB,
      # decode hits 90-95% -> 95-98%, warm decode 65-82 -> 80-121 tok/s, a 30K-token prompt
      # 18.3 -> 12.4 s, ready 83 -> 64 s, and swap after the test 3.7 -> 0.5 GB.
      extra = [
        "--vram-reserve-mib"
        "300"
        "--kv-resident"
        "32768"
      ];
      draft = dflash2Draft;
      # The card's recommended sampling; a request's own fields still win.
      sampling = {
        temperature = 0.6;
        top_p = 0.95;
        top_k = 20;
        min_p = 0.05;
      };
    };

    # Unsloth's Qwen4-35B-A3B (UD-IQ4_XS), the same qwen4exp architecture as Flash-Next at a smaller
    # size (41 blocks, 256 experts, hidden 2048). Shard 2 holds only the PLE table, as in the IQ sets
    # above. Nothing in the pinned engine or Strata's feed names this model, and the Flash-Next
    # expert profile and dflash2 drafter do not fit it, so it runs with neither. The pack comes from
    # `iq_pack.py --compat-bf16`, which Strata uses for ordinary Qwen4Exp GGUFs.
    # DOES NOT WORK with Strata 0.1.70 (nor 0.2.25's engines): the pack build stops at the tokenizer
    # step with "UnknownPreTokenizer: ... ('qwen4')". Strata refuses a pre-tokenizer rule it lacks on
    # purpose. Kept for when upstream adds it; NInfer (`ninfer-qwen4`) serves this model today.
    strata-qwen4 =
      let
        hf =
          file:
          "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/${file}";
      in
      {
        description = "Strata server (Qwen4-35B-A3B UD-IQ4_XS)";
        routerName = "Qwen4-35B-A3B UD";
        displayName = "Qwen4-35B-A3B · IQ4_XS";
        aliases = [
          "Strata/Qwen4"
          "qwen4-35b-a3b-iq4xs"
        ];
        portOffset = 16;
        modelName = "qwen4-35b-a3b-ud-iq4_xs";
        models = "${home}/models/qwen4-35b-a3b-iq4xs";
        files = "Qwen4-35B-A3B-UD-IQ4_XS";
        pleShard = true;
        mmproj = "mmproj-BF16.gguf";
        pack = "${home}/packs/qwen4_35b_a3b_iq4_xs";
        packFlags = [ "--compat-bf16" ];
        # No recorded expert profile for this model: the engine's default applies.
        profile = null;
        kv = "int8";
        experts = "--mmap-experts";
        extra = [ ];
        draft = [ ];
        # Qwen4 ships its own chat template in the GGUF; the shared Qwen Sharp one is for Qwen3.8.
        sharedTemplate = false;
        # The card's sampling (the GGUF's general.sampling.*); a request's own fields still win.
        sampling = {
          temperature = 1.0;
          top_p = 0.95;
          top_k = 20;
        };
        # Downloaded when the system is rebuilt (see the fetch unit below).
        download = [
          {
            name = "Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf";
            url = hf "UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf";
            sha256 = "513d029c8c267ee07c9d6742dd9958629bb73d4046604524ce3a6734b813120c";
          }
          {
            name = "Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf";
            url = hf "UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf";
            sha256 = "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4";
          }
          {
            name = "mmproj-BF16.gguf";
            url = hf "mmproj-BF16.gguf";
            sha256 = "db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e";
          }
        ];
      };

  };

  mkVariant =
    unit: v:
    let
      # The two-shard IQ sets name `files`; the Gyro quants give the single file as `native`.
      native = v.native or "${v.models}/${v.files}-00001-of-00002.gguf";
      ple = v.pleGguf or (if v.pleShard then "${v.models}/${v.files}-00002-of-00002.gguf" else null);

      # Engine arguments as the tuned `strata launch` preset ran them (int8 KV).
      qwenArgs = [
        "--pack"
        v.pack
        "--native"
        native
      ]
      # With a two-shard --native the engine needs the real second shard beside shard 1 (it checks
      # the shard's split.count/split.no metadata), so a standalone PLE file such as Delgon's
      # Qwen3.8-Flash-Next-PLE-GGUF cannot stand in for it. A single noPLE file takes the table
      # as its own file.
      ++ lib.optionals (ple != null) [
        "--ple-gguf"
        ple
      ]
      ++ lib.optionals (v.profile != null) [
        "--expert-profile"
        "${cfg.terminalPath}/data/${v.profile}"
      ]
      ++ [
        "--expert-cache"
        "auto"
        "--prefill"
        "auto"
        "--max-context"
        (toString cfg.contextSize)
        "--kv"
        v.kv
      ]
      ++ lib.toList v.experts
      ++ v.draft
      ++ v.extra
      ++ [
        "--layer-split"
        "auto"
      ]
      ++ lib.optional cfg.vision "--vision";

      # The picture reader (llama.cpp mtmd + the model's mmproj) runs on the CPU: the cards are
      # under 24 GB, where Strata's own rule picks the CPU reader too. Its program ships in the
      # engine component, whose folder name carries the engine version, so the start script adds
      # `exe` at run time.
      visionSection = {
        mmproj = "${v.models}/${v.mmproj}";
        model = native;
        gpu = false;
        max_tokens = 300;
        threads = 8;
      };

      # The shared chat template is Qwen3.8's; a variant of another model keeps its own.
      useTemplate = llm.chatTemplate != null && (v.sharedTemplate or true);

      launchConfig = pkgs.writeText "${unit}-launch.json" (
        builtins.toJSON (
          {
            exe = "component:strata-engine";
            args = qwenArgs;
            cwd = cfg.terminalPath;
            tokenizer = "${v.pack}/tokenizer";
            model_name = v.modelName;
            log = "${home}/.local/state/strata/launch/${unit}.engine.log";
            lib_dirs = [ ];
            gpu = [
              1
              0
            ];
            gpus_asked = true;
            layer_split = "auto";
            gpu_order = "as_given";
            gpu_roles = {
              "0" = "main";
              "1" = "helper";
            };
            host = "127.0.0.1";
            open_browser = false;
          }
          // lib.optionalAttrs cfg.vision { vision = visionSection; }
          // lib.optionalAttrs (v ? sampling) { inherit (v) sampling; }
        )
      );

      start = pkgs.writeShellScript "${unit}-start" ''
        set -euo pipefail
        cd ${lib.escapeShellArg cfg.terminalPath}
        pack=${lib.escapeShellArg v.pack}
        if [ ! -e "$pack" ]; then
          ${
            if v ? packFlags then
              ''
                # Build the pack from the model file. It goes to a scratch folder first and is
                # renamed into place only when iq_pack.py succeeds, so a failed or interrupted
                # build never leaves a half-built pack that later starts would trust.
                echo "pack $pack is missing; building it with tools/iq_pack.py"
                mkdir -p "$(dirname "$pack")"
                tmp="$pack.partial"
                rm -rf "$tmp"
                mkdir "$tmp"
                python/bin/python3.12 tools/iq_pack.py --gguf ${lib.escapeShellArg native} \
                  --out "$tmp" ${lib.escapeShellArgs v.packFlags} 2>&1 | tee "$tmp.log"
                mv "$tmp.log" "$tmp/build.log"
                mv "$tmp" "$pack"
              ''
            else
              ''
                echo "pack $pack is missing; build it with Strata's tools/iq_pack.py" >&2
                exit 1
              ''
          }
        fi
        if [ ! -e "$pack/index.txt" ] || [ ! -e "$pack/tokenizer/vocab.json" ]; then
          echo "pack $pack is incomplete (no index.txt or tokenizer/vocab.json); remove it to rebuild" >&2
          exit 1
        fi
        config=${launchConfig}
        ${lib.optionalString (cfg.vision || useTemplate) ''
          config="$RUNTIME_DIRECTORY/launch.json"
          install -m 0644 ${launchConfig} "$config"
        ''}
        ${lib.optionalString cfg.vision ''
          # Add the picture reader's program, from the engine component.
          ${lib.getExe pkgs.jq} --arg exe ${engine}/strata-vision '.vision.exe = $exe' "$config" > "$config.tmp"
          mv "$config.tmp" "$config"
        ''}
        ${lib.optionalString useTemplate ''
          # Overlay the pack's tokenizer directory in $RUNTIME_DIRECTORY so Strata loads the
          # Nix-managed chat template without modifying ~/packs on disk.
          tok_dir="$RUNTIME_DIRECTORY/tokenizer"
          rm -rf "$tok_dir"
          mkdir -p "$tok_dir"
          for f in ${lib.escapeShellArg "${v.pack}/tokenizer"}/*; do
            [ -e "$f" ] || continue
            ln -s "$f" "$tok_dir/$(basename "$f")"
          done
          ln -sf ${llm.chatTemplate} "$tok_dir/chat_template.jinja"
          ${lib.getExe pkgs.jq} --arg tok "$tok_dir" '.tokenizer = $tok' "$config" > "$config.tmp"
          mv "$config.tmp" "$config"
        ''}
        exec python/bin/python3.12 -m serve.server --engine strata \
          --config "$config" --host ${localLLM.bindHost} --port ${toString (localLLM.portFor v.portOffset)} \
          --ready-file "$RUNTIME_DIRECTORY/ready.json" --shutdown-timeout 30.0
      '';
    in
    {
      unit = {
        inherit (v) routerName displayName portOffset;
        provider = "Strata";
        aliases = v.aliases or [ ];
        useModelName = v.modelName;
        inherit (cfg) contextSize vision;
      };
      fetch = lib.optionalAttrs (v ? download) {
        "${unit}-fetch" = localLLM.fetchUnit (
          localLLM.fetchFiles {
            dir = v.models;
            files = v.download;
          }
        );
      };
      service = {
        inherit (v) description;
        # The model's files download when the system is rebuilt; a start waits for that to end.
        requires = lib.optional (v ? download) "${unit}-fetch.service";
        after = lib.optional (v ? download) "${unit}-fetch.service";
        environment = {
          HOME = home;
          STRATA_COMPONENTS_DIR = "${components}";
        }
        // lib.optionalAttrs llm.router.enable {
          # The unit listens on loopback behind the router, which forwards the client's Host header
          # (`dosei:18020`). Strata's DNS-rebinding check rejects any Host that isn't loopback unless
          # it is listed here.
          STRATA_ALLOWED_HOSTS = lib.concatStringsSep "," [
            config.networking.hostName
            "${config.networking.hostName}:${toString llm.port}"
          ];
        }
        // (v.env or { });
        serviceConfig = {
          User = llm.user;
          RuntimeDirectory = unit;
          ExecStartPre = [ "${localLLM.waitGpuFree}" ];
          ExecStart = "${fhs}/bin/strata-fhs ${start}";
          # The engine took ~16 minutes to become ready on the first start.
          TimeoutStartSec = localLLM.startTimeoutSec;
          TimeoutStopSec = "60s";
          Restart = "on-failure";
          RestartSec = "60s";
        };
      };
    };

  enabled = lib.filterAttrs (
    unit: _:
    {
      strata = cfg.enable;
      strata-coder = cfg.coder.enable;
      strata-swift = cfg.swift.enable;
      strata-swift-uncensored = cfg.swiftUncensored.enable;
      strata-orca-coder = cfg.orcaCoder.enable;
      strata-gyro-m = cfg.gyroM.enable;
      strata-gyro-coder = cfg.gyroCoder.enable;
      strata-signal-m = cfg.signalM.enable;
      strata-qwen4 = cfg.qwen4.enable;
    }
    .${unit}
  ) variants;
  built = lib.mapAttrs mkVariant enabled;
in
{
  options.bundles.local_LLM.strata = {
    enable = lib.mkEnableOption ''
      Strata serving Qwen3.8-Flash-Next (IQ3_XXS, dflash2 drafter), with or without the other
      backends. The router lists it as `Qwen3.8-FN GSQ-RCO`. Strata itself comes from Nix (see
      the release pinned at the top of this file)
    '';

    terminalPath = lib.mkOption {
      type = lib.types.str;
      default = "${control}";
      description = "Strata Control (the Terminal) that the unit runs from: the release tarball, unpacked into the store.";
    };

    coder.enable = lib.mkEnableOption ''
      ISTA-DASLab's Qwen3.8-Flash-Next Coder (IQ1_M: half the experts, kept for code, tools and
      images) as a second Strata model, listed by the router as `Qwen3.8-FN GSQ-RCO Coder`. It has no dflash2
      drafter. Its files and pack go in ~/models/coder-iq1m and ~/packs/coder_iq1_m
    '';

    orcaCoder.enable = lib.mkEnableOption ''
      Abiray's Qwen3.8-Flash-Next Orca-Abliterated Coder (GSQ-RCO IQ1_M) as a Strata model, listed
      by the router as `Qwen3.8-FN Orca-Abliterated GSQ-RCO Coder`. Its files go in ~/models/orca-coder-iq1m and its pack
      in ~/packs/orca_coder_iq1_m
    '';

    swift.enable = lib.mkEnableOption ''
      UkisAI's Swift 1.5 (a fine-tune of Qwen3.8-Flash-Next that thinks shorter; IQ3_XXS) as a
      third Strata model, listed by the router as `Swift 1.5 Qwen3.8-FN GSQ-RCO`. Its shards go in
      ~/models/swift-1.5-iq3xxs and its pack, built with Strata's tools/iq_pack.py, in
      ~/packs/swift_iq3_xxs
    '';

    swiftUncensored.enable = lib.mkEnableOption ''
      SC117's abliterated Swift 1.5 (IQ3_XXS) as a Strata model, listed by the router as
      `Swift 1.5 Qwen3.8-FN GSQ-RCO abliterated`. Its shards go in ~/models/swift-1.5-uncensored-iq3xxs
      and its pack, built with Strata's tools/iq_pack.py, in ~/packs/swift_uncensored_iq3_xxs
    '';

    gyroM.enable = lib.mkEnableOption ''
      agentionai's Gyro-M (TQ2_0, about IQ3_XXS quality with 20% less GPU memory) as a Strata
      model, listed by the router as `Qwen3.8-FN Gyro`. Its noPLE file goes in ~/models/gyro-m, the
      PLE table in ~/models/qwen3.8-flash-next-ple, and its pack (tools/iq_pack.py --compat-bf16)
      in ~/packs/gyro_m
    '';

    gyroCoder.enable = lib.mkEnableOption ''
      agentionai's Gyro-Coder-L (TQ3_0, tuned for code) as a Strata model, listed by the router as
      `Qwen3.8-FN Gyro-Coder`. Its noPLE file goes in ~/models/gyro-coder-l and its pack in
      ~/packs/gyro_coder_l. agentionai's card says Coder-L needs their Strata branch, so check the
      pack's `--load-check` (native_expert_parity) before relying on it
    '';

    signalM.enable = lib.mkEnableOption ''
      agentionai's Signal 2 Gyro-M (TQ2_0, Qwen3.8-Flash-Next tuned for agentic coding, fewer output
      tokens) as a Strata model, listed by the router as `Signal 2 FN Gyro`. Its noPLE
      file goes in ~/models/signal-2-flash-next-gyro-m and its pack (tools/iq_pack.py --compat-bf16)
      in ~/packs/signal_m. It leans towards action, so keep the harness's approval gates on
    '';

    qwen4.enable = lib.mkEnableOption ''
      Unsloth's Qwen4-35B-A3B (UD-IQ4_XS, no drafter) as a Strata model, listed by the router as
      `Qwen4-35B-A3B UD`. Its two shards and mmproj download into ~/models/qwen4-35b-a3b-iq4xs when the
      system is rebuilt and its pack (tools/iq_pack.py --compat-bf16) is built on the first start
      in ~/packs/qwen4_35b_a3b_iq4_xs. Does not work yet: Strata has no tokenizer rule for Qwen4, so the
      pack build fails (`ninfer-qwen4` serves this model)
    '';

    vision = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Let the model read images: the mmproj file (mmproj-Qwen3.8-Flash-Next-BF16.gguf, 0.9 GB,
        next to the model files) and a CPU picture reader, about 0.9 GB of RAM.
      '';
    };

    contextSize = lib.mkOption {
      type = lib.types.int;
      default = 262144;
      description = "Maximum context for the Strata engine (--max-context).";
    };
  };

  config = lib.mkIf llm.enable {
    bundles.local_LLM.units = lib.mapAttrs (_: b: b.unit) built;
    systemd.services =
      lib.mapAttrs (_: b: b.service) built // lib.foldl' (a: b: a // b.fetch) { } (lib.attrValues built);
  };
}
