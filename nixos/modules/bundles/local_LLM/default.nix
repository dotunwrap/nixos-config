_:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.bundles.local_LLM;

  # With the router on, it owns the public port and each unit sits on port + its offset.
  portFor = offset: if cfg.router.enable then cfg.port + offset else cfg.port;

  # Behind the router the units are reachable only through it (it swaps the GPUs between them), so
  # they stay on loopback; without it the unit is the public server.
  bindHost = if cfg.router.enable then "127.0.0.1" else cfg.host;

  # With the recorder on it owns the public port and the router moves behind it on loopback,
  # so the port clients use never changes and every request passes the recorder.
  routerPort = if cfg.router.record.enable then cfg.port + cfg.router.portOffset else cfg.port;
  routerHost = if cfg.router.record.enable then "127.0.0.1" else cfg.host;

  # The recorder and ninfer's request log refuse to start when their log directory is missing.
  makeLogDir = pkgs.writeShellScript "local-llm-log-dir" ''
    ${pkgs.coreutils}/bin/install -d -m 0700 ${cfg.logDir}
  '';

  llmLogs = pkgs.writeShellScriptBin "llm-logs" ''
    export PATH=${pkgs.jq}/bin:$PATH
    exec bash ${./llm-logs.sh} ${cfg.logDir} "$@"
  '';

  # vLLM profiles free VRAM once, at startup. Switching models stops one unit and starts another
  # while the first is still releasing its memory, and a start in that window sizes a KV pool
  # about 40% too small without any error. So each unit waits until every card is nearly empty
  # (under 1 GB used, up to two minutes) before it starts. Checks all cards, not just the first.
  # Polls every half second: the old unit usually frees its VRAM within a second or two of stopping.
  waitGpuFree = pkgs.writeShellScript "local-llm-wait-gpu-free" ''
    smi=${config.hardware.nvidia.package.bin}/bin/nvidia-smi
    for _ in $(${pkgs.coreutils}/bin/seq 1 240); do
      # An nvidia-smi failure or empty output is "unknown", not "free": keep waiting.
      busiest=$($smi --query-gpu=memory.used --format=csv,noheader,nounits 2>/dev/null \
        | ${pkgs.coreutils}/bin/sort -n | ${pkgs.coreutils}/bin/tail -n 1)
      [ -n "$busiest" ] && [ "$busiest" -lt 1000 ] && exit 0
      ${pkgs.coreutils}/bin/sleep 0.5
    done
    echo "local-llm: GPU memory still in use after 120s, starting anyway" >&2
  '';

  # How long a unit may take to become ready (TimeoutStartSec): a cold start compiles kernels,
  # captures CUDA graphs or loads a whole model. Every backend uses this, and the router waits a
  # little longer so a slow load is ended by systemd, not by the router stopping a unit that is
  # still loading.
  startTimeoutSec = 30 * 60;

  # Downloads pinned files into `dir`. Each file is written as <name>.part and moved into place only
  # once its SHA-256 matches, so a file that exists is a verified one. Resumes a partial download,
  # skips what is already there, and needs no network when everything is present.
  # files: [{ name = local file name; url = full URL; sha256 = hex; }]
  fetchFiles =
    { dir, files }:
    pkgs.writeShellScript "local-llm-fetch" ''
      set -eu
      export PATH=${
        lib.makeBinPath [
          pkgs.coreutils
          pkgs.curl
        ]
      }
      mkdir -p ${lib.escapeShellArg dir}
      cd ${lib.escapeShellArg dir}
      ${lib.concatMapStrings (f: ''
        if [ ! -e ${lib.escapeShellArg f.name} ]; then
          echo "downloading ${f.name}"
          curl -fL --retry 5 --retry-delay 5 -C - -o ${lib.escapeShellArg "${f.name}.part"} ${lib.escapeShellArg f.url}
          if ! echo "${f.sha256}  ${f.name}.part" | sha256sum -c -; then
            rm -f ${lib.escapeShellArg "${f.name}.part"}
            exit 1
          fi
          mv ${lib.escapeShellArg "${f.name}.part"} ${lib.escapeShellArg f.name}
        fi
      '') files}
    '';

  # Systemd pieces for a model's download. The fetch unit is wanted by multi-user.target, so a
  # rebuild that adds or changes a model starts the download at once, in the background; the
  # model's own unit requires it, so a start waits for the files instead of racing the download.
  fetchUnit = script: {
    description = "Download model files for a local LLM unit";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = cfg.user;
      ExecStart = "${script}";
      TimeoutStartSec = "infinity";
    };
  };

  unitNames = lib.attrNames cfg.units;
  othersOf = unit: map (u: "${u}.service") (lib.remove unit unitNames);

  # llama-swap runs this as the model's process: it starts the unit, stays alive while the
  # unit is up (so a crash looks like one to llama-swap) and stops the unit on SIGTERM.
  # systemctl needs no sudo here: see the polkit rule below.
  systemctl = "${config.systemd.package}/bin/systemctl";
  runUnit =
    unit:
    pkgs.writeShellScript "local-llm-run-${unit}" ''
      set -u
      trap '${systemctl} stop ${unit}.service; exit 0' TERM INT
      ${systemctl} start ${unit}.service || exit 1
      while ${systemctl} is-active --quiet ${unit}.service; do
        sleep 5 &
        wait $!
      done
      exit 1
    '';

  # How Pi switches thinking and the levels it offers, per unit. Pi's `qwen-chat-template` format
  # sends only `enable_thinking`, so for the Qwen units that share the Sharp chat template
  # (`bundles.local_LLM.chatTemplate`, which steers effort: low, medium, or xhigh with `high` as an
  # alias) a unit is advertised with the `chat-template` format instead, sending the template
  # `enable_thinking`, `preserve_thinking` and the `reasoning_effort` of the level Pi is set to
  # (left out when thinking is off). It goes through chat_template_kwargs because servers drop a
  # top-level reasoning_effort before the template sees it (the template's README). `minimal`
  # repeats `low`, so it is hidden. A unit's own `thinkingLevelMap` replaces this.
  # Without the shared template a `qwen-chat-template` unit keeps that format, which only switches
  # thinking on and off, so only off and on are offered.
  sharpTemplate = u: u.thinkingFormat == "qwen-chat-template" && cfg.chatTemplate != null;
  thinkingOf =
    u:
    if sharpTemplate u then
      {
        thinkingFormat = "chat-template";
        chatTemplateKwargs = {
          enable_thinking."$var" = "thinking.enabled";
          preserve_thinking = true;
          reasoning_effort = {
            "$var" = "thinking.effort";
            omitWhenOff = true;
          };
        };
        thinkingLevelMap = if u.thinkingLevelMap != null then u.thinkingLevelMap else { minimal = null; };
      }
    else
      lib.optionalAttrs (u.thinkingFormat != null) { inherit (u) thinkingFormat; }
      // lib.optionalAttrs (u.thinkingLevelMap != null || u.thinkingFormat == "qwen-chat-template") {
        thinkingLevelMap =
          if u.thinkingLevelMap != null then
            u.thinkingLevelMap
          else
            {
              minimal = null;
              low = null;
              medium = null;
            };
      };

  routerConfig = (pkgs.formats.yaml { }).generate "local-llm-router.yaml" {
    healthCheckTimeout = startTimeoutSec + 60;
    # While a backend starts, stream status into the response's reasoning_content so clients like
    # Pi show progress instead of waiting silently. Streaming requests only.
    sendLoadingState = true;
    models = lib.mapAttrs' (
      unit: u:
      lib.nameValuePair u.routerName {
        # Pi lists models by id (the model's title) with `name` (base model and quant) beside it and the
        # provider (backend) after.
        # Aliases keep retired ids routable without listing them.
        name = u.displayName;
        inherit (u) aliases;
        cmd = "${runUnit unit}";
        proxy = "http://127.0.0.1:${toString (portFor u.portOffset)}";
        checkEndpoint = "/v1/models";
        inherit (u) useModelName;
        # What /v1/models tells clients (Pi reads it): llama-swap can't discover this for a unit
        # that isn't running, and vLLM's window isn't relayed at all.
        capabilities = {
          "in" = [ "text" ] ++ lib.optional u.vision "image";
          out = [ "text" ];
          tools = true;
          context = u.contextSize;
        };
        # Appears as `meta.llamaswap` in /v1/models. Every unit serves a reasoning model, which
        # clients would otherwise guess from the name.
        # `provider` (the unit's backend) makes Pi's llama-swap extension list the model under
        # a Pi provider per backend, so pickers that group by provider show one group per backend.
        metadata = {
          reasoning = true;
        }
        // {
          inherit (u) provider;
        }
        // thinkingOf u;
        # Stays loaded until another model is requested.
        ttl = 0;
      }
    ) cfg.units;
  };
in
{
  # Backends: each registers its units in `bundles.local_LLM.units` and defines them.
  imports = [
    ./edge0
    ./hyperqwen
    ./ninfer
    ./llamacpp
    ./strata
    ./tabbyapi
  ];

  options.bundles.local_LLM = {
    enable = lib.mkEnableOption "The local LLM bundle: model servers that share the GPUs, one at a time.";

    user = lib.mkOption {
      type = lib.types.str;
      default = "nia";
      description = "User the servers run as. It owns their installs, model files and caches.";
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = ''
        Address the servers (or the router) bind to. There is no API key, so anything other than
        loopback relies on the firewall, which here trusts only Tailscale.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 18020;
      description = ''
        Port clients use: the router's when `router.enable` is set, otherwise the server's. Behind
        the router the units listen on this port plus their offset.
      '';
    };

    autostart = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Start a server at boot: the router when it is on, otherwise the default backend's first
        unit. The units conflict over the GPUs, so starting one stops the others.
      '';
    };

    logDir = lib.mkOption {
      type = lib.types.path;
      default = "/home/${cfg.user}/.local/state/llm-logs";
      description = ''
        Where the request log goes: one requests-YYYY-MM-DD.jsonl per local day, kept as is,
        mode 0700, owned by the service user.
      '';
    };

    chatTemplate = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Jinja chat template applied to every Qwen3.8 backend (HyperQwen, Strata, TabbyAPI),
        replacing each model directory's bundled chat_template.jinja. Null leaves each backend
        with its model's own template. Non-Qwen backends (such as NInfer's Inkling-2-Mini)
        ignore this and keep their own template.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        a llama-swap router that lists every enabled model and swaps the GPUs to whichever one
        a request names. The units then listen on port+1 and up, and the router starts at boot
        instead of them: on `port`, or on `port + router.portOffset` when the recorder is on
      '';

      portOffset = lib.mkOption {
        type = lib.types.ints.positive;
        default = 100;
        description = "Port the router moves to while the recorder owns `port`. Must differ from every unit's portOffset.";
      };

      record.enable = lib.mkEnableOption ''
        a request recorder (`local-llm-recorder.service`) on `port` in front of the router: it
        forwards every byte untouched and appends one JSONL record per request, carrying the
        prompt it was given, the text and tool calls it produced, token counts, time to first
        token and total time. No server here writes conversation text, so this is the only place
        a request can be reviewed later
      '';

      record.requests = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Whether a record also carries the request's own messages, base64 images replaced by
          their byte count. An agent resends its whole conversation every turn, so these bodies
          grow with the square of a session: off means answers and numbers only
        '';
      };
    };

    units = lib.mkOption {
      internal = true;
      default = { };
      description = "Units the backends define, keyed by systemd unit name. Set by the backends.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            routerName = lib.mkOption {
              type = lib.types.str;
              description = ''
                Model id the router lists the unit under: the model's title as its Hugging Face card
                gives it, without the repo's packaging words (GGUF, file sizes) or the quant type, and with
                Flash-Next written FN, e.g. `Qwen3.8-FN GSQ-RCO Coder`. The backend is not part of it
                (see `provider`) and the quant type goes in `displayName`.
              '';
            };
            provider = lib.mkOption {
              type = lib.types.str;
              description = ''
                Backend serving the unit (e.g. `Strata`). The router advertises it as
                `metadata.provider`, and Pi lists the unit under a provider of that name.
              '';
            };
            displayName = lib.mkOption {
              type = lib.types.str;
              description = "Base model and quant type, as `Base · quant` (e.g. `Qwen3.8-FN · IQ1_M`). Pi shows it in parentheses beside the id.";
            };
            aliases = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Other ids the router also accepts for this unit, unlisted (e.g. a former routerName).";
            };
            portOffset = lib.mkOption {
              type = lib.types.ints.positive;
              description = "Port offset from `port` behind the router.";
            };
            useModelName = lib.mkOption {
              type = lib.types.str;
              description = "API name the server answers to, whatever name the client asked for.";
            };
            contextSize = lib.mkOption {
              type = lib.types.ints.positive;
              description = "Context window in tokens, which the router advertises to clients.";
            };
            vision = lib.mkOption {
              type = lib.types.bool;
              description = "Whether the unit reads images, which the router advertises to clients.";
            };
            autostart = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether this unit starts at boot when there is no router.";
            };
            thinkingLevelMap = lib.mkOption {
              type = lib.types.nullOr (lib.types.attrsOf (lib.types.nullOr lib.types.str));
              default = null;
              example = {
                minimal = null;
                medium = null;
                xhigh = "xhigh";
              };
              description = ''
                Which thinking levels Pi offers for this model, advertised in /v1/models (Pi's
                `thinkingLevelMap`): null hides a level, a string is the effort value sent for it
                and turns on `xhigh` or `max`. For a chat template that takes fewer efforts than Pi
                offers, since the server answers an unsupported one with a 400.
              '';
            };
            thinkingFormat = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = "qwen-chat-template";
              description = ''
                How clients switch thinking for this model, advertised in /v1/models (Pi reads it).
                The Qwen models take enable_thinking through the chat template, which a client
                can't tell from the URL. Null for a model that needs no such override.
              '';
            };
          };
        }
      );
    };
  };

  config = lib.mkMerge [
    # What the backends need from this layer.
    {
      _module.args.localLLM = {
        inherit
          portFor
          bindHost
          makeLogDir
          waitGpuFree
          startTimeoutSec
          fetchFiles
          fetchUnit
          ;
        inherit (cfg) logDir;
      };
    }

    (lib.mkIf cfg.enable {
      environment.systemPackages = [ llmLogs ];

      # The router keys models by routerName, so two enabled units sharing one would silently
      # drop all but one of them.
      assertions = [
        {
          assertion =
            let
              names = lib.concatLists (lib.mapAttrsToList (_: u: [ u.routerName ] ++ u.aliases) cfg.units);
            in
            lib.length names == lib.length (lib.unique names);
          message = "bundles.local_LLM: enabled units share a routerName or alias; enable only one backend per model.";
        }
        {
          # Two units on one port would start fine and the router would reach whichever bound first.
          assertion =
            let
              offsets = lib.mapAttrsToList (_: u: u.portOffset) cfg.units;
            in
            lib.length offsets == lib.length (lib.unique offsets);
          message = "bundles.local_LLM: enabled units share a portOffset.";
        }
      ];

      # One unit per model: they share the GPUs (and the port without the router), so each
      # conflicts with the others and starting one stops the rest.
      systemd.services = lib.mapAttrs (unit: u: {
        after = [ "network.target" ];
        conflicts = othersOf unit;
        wantedBy = lib.optional (cfg.autostart && !cfg.router.enable && u.autostart) "multi-user.target";
      }) cfg.units;

      # Passwordless control of just these services, so benchmarking can restart them without a
      # terminal. Deliberately excludes nixos-rebuild.
      security.sudo.extraRules = [
        {
          users = [ cfg.user ];
          commands =
            map
              (cmd: {
                command = "/run/current-system/sw/bin/systemctl ${cmd}";
                options = [ "NOPASSWD" ];
              })
              (
                lib.concatMap (action: map (unit: "${action} ${unit}.service") unitNames) [
                  "start"
                  "stop"
                  "restart"
                ]
              );
        }
      ];
    })

    (lib.mkIf (cfg.enable && cfg.router.enable) {
      systemd.services.local-llm-router = {
        description = "llama-swap router for the local LLM servers";
        wantedBy = lib.optional cfg.autostart "multi-user.target";
        after = [ "network.target" ];
        serviceConfig = {
          User = cfg.user;
          ExecStart = "${lib.getExe pkgs.llama-swap} --config ${routerConfig} --listen ${routerHost}:${toString routerPort}";
          Restart = "on-failure";
          RestartSec = "10s";
        };
      };

      # The router's wrapper scripts start and stop the units as the service user, not through
      # sudo (the service has no setuid).
      security.polkit = {
        enable = true;
        extraConfig = ''
          polkit.addRule(function(action, subject) {
            if (action.id == "org.freedesktop.systemd1.manage-units" &&
                subject.user == "${cfg.user}" &&
                ${builtins.toJSON (map (u: "${u}.service") unitNames)}.indexOf(action.lookup("unit")) >= 0) {
              return polkit.Result.YES;
            }
          });
        '';
      };
    })

    (lib.mkIf (cfg.enable && cfg.router.enable && cfg.router.record.enable) {
      systemd.services.local-llm-recorder = {
        description = "Request recorder for the local LLM router: prompts, replies, tokens, timings";
        wantedBy = lib.optional cfg.autostart "multi-user.target";
        after = [ "network.target" ];
        before = [ "local-llm-router.service" ];
        serviceConfig = {
          User = cfg.user;
          ExecStartPre = "${makeLogDir}";
          ExecStart = lib.concatStringsSep " " [
            "${pkgs.python3}/bin/python3"
            "${./request-recorder.py}"
            "--listen ${cfg.host}:${toString cfg.port}"
            "--upstream 127.0.0.1:${toString routerPort}"
            "--log-dir ${lib.escapeShellArg cfg.logDir}"
            (if cfg.router.record.requests then "--request-bodies" else "--no-request-bodies")
          ];
          Restart = "on-failure";
          RestartSec = "10s";
        };
      };
    })
  ];
}
