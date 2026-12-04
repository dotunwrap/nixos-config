_:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.pi;

  # The llama-swap provider extension and the shared system prompt come with pi-harness-config
  # (extensions/llama-swap.ts, system/append.md); its own Home Manager module adds it to
  # settings.json as a store path.

  # Model Pi starts with, set only while settings.json has none so /model choices stick.
  defaultModel = "Qwen3.8-FN GSQ-RCO Coder";
  defaultProvider = "Strata";

  # The router's backends, each of which the llama-swap extension registers as its own Pi provider
  # (from the router's `metadata.provider`), so pickers show one group per backend. Pi's model scope
  # (enabledModels) lists exactly these: Pi warns about a pattern that matches no model, so the
  # base `llama-swap` provider (models the router gives no backend; none today) is left out.
  # Keep in sync with the units' `provider` (nixos/modules/bundles/local_LLM).
  llamaSwapProviders = [
    "Edge0"
    "HyperQwen"
    "LlamaCpp"
    "NInfer"
    "Strata"
    "TabbyAPI"
  ];
  localProviders = [ "llama-swap" ] ++ llamaSwapProviders;

  # The Pi provider each router id is listed under (the unit's `provider`): ids no longer carry
  # it, so a saved defaultModel moved to a new id gets its provider from here.
  modelProviders = {
    "Qwen3.8-27B AutoRound" = "HyperQwen";
    "Swift 1.5 HyperQwen" = "HyperQwen";
    "Swift Qwen3.8-27B Uncensored" = "HyperQwen";
    "Qwen3.8-FN GSQ-RCO Coder" = "Strata";
    "Qwen3.8-FN Gyro-Coder" = "Strata";
    "Qwen3.8-FN Gyro" = "Strata";
    "Qwen3.8-FN Orca-Abliterated GSQ-RCO Coder" = "Strata";
    "Qwen3.8-FN GSQ-RCO" = "Strata";
    "Signal 2 FN Gyro" = "Strata";
    "Swift 1.5 Qwen3.8-FN GSQ-RCO" = "Strata";
    "Swift 1.5 Qwen3.8-FN GSQ-RCO abliterated" = "Strata";
    "Qwen3.8-FN EXL3" = "TabbyAPI";
    "Edge0-145B" = "Edge0";
    "Inkling 2 Mini GSQ-RCO" = "NInfer";
    "Qwen4-35B-A3B" = "NInfer";
    "Qwen4-35B-A3B UD" = "Strata";
    "Qwen4-35B-A3B DFlash2" = "LlamaCpp";
  };

  # The router's ids before they were renamed to the models' titles (2026-12). The router still accepts
  # these as unlisted aliases, but Pi can't select an id it doesn't list, so a saved defaultModel
  # still set to one moves to its new id.
  renamedModels = {
    "FN-125b-a6b-iq3xxs" = "Qwen3.8-FN GSQ-RCO";
    "FN-125b-a6b-exl3-2.68bpw" = "Qwen3.8-FN EXL3";
    "FN-125b-a6b-coder-iq1m" = "Qwen3.8-FN GSQ-RCO Coder";
    "FN-125b-a6b-orca-coder-uncensored-iq1m" = "Qwen3.8-FN Orca-Abliterated GSQ-RCO Coder";
    "FN-125b-a6b-gyro-coder-l-tq3" = "Qwen3.8-FN Gyro-Coder";
    "FN-125b-a6b-gyro-m-tq2" = "Qwen3.8-FN Gyro";
    "FN-125b-a6b-signal2-gyro-m-tq2" = "Signal 2 FN Gyro";
    "swift-1.5-FN-125b-a6b-iq3xxs" = "Swift 1.5 Qwen3.8-FN GSQ-RCO";
    "swift-1.5-uncensored-FN-125b-a6b-iq3xxs" = "Swift 1.5 Qwen3.8-FN GSQ-RCO abliterated";
    "qwen3.8-27b-w4a16" = "Qwen3.8-27B AutoRound";
    "swift-1.5-27b-w4a16" = "Swift 1.5 HyperQwen";
    "swift-1.5-27b-uncensored-w4a16" = "Swift Qwen3.8-27B Uncensored";
    "edge0-145b-q3k" = "Edge0-145B";
    "inkling-2-mini-iq3s" = "Inkling 2 Mini GSQ-RCO";
    # The first rename's ids, live briefly on 2026-12-02.
    "fn125b-base-iq3xxs" = "Qwen3.8-FN GSQ-RCO";
    "fn125b-gyro-m-tq2" = "Qwen3.8-FN Gyro";
    "fn125b-coder-iq1m" = "Qwen3.8-FN GSQ-RCO Coder";
    "fn125b-coder-orca-unc-iq1m" = "Qwen3.8-FN Orca-Abliterated GSQ-RCO Coder";
    "fn125b-gyro-coder-l-tq3" = "Qwen3.8-FN Gyro-Coder";
    "fn125b-signal2-gyro-m-tq2" = "Signal 2 FN Gyro";
    "fn125b-swift1.5-iq3xxs" = "Swift 1.5 Qwen3.8-FN GSQ-RCO";
    "fn125b-swift1.5-unc-iq3xxs" = "Swift 1.5 Qwen3.8-FN GSQ-RCO abliterated";
    "fn125b-base-exl3-2.68bpw" = "Qwen3.8-FN EXL3";
    "q27b-base-w4a16" = "Qwen3.8-27B AutoRound";
    "q27b-swift1.5-w4a16" = "Swift 1.5 HyperQwen";
    "q27b-swift1.5-unc-w4a16" = "Swift Qwen3.8-27B Uncensored";
    # The Backend/Type ids, live 2026-12-02 to 2026-12-04.
    "HyperQwen/Qwen" = "Qwen3.8-27B AutoRound";
    "HyperQwen/Swift" = "Swift 1.5 HyperQwen";
    "HyperQwen/Swift-Uncensored" = "Swift Qwen3.8-27B Uncensored";
    "Strata/Qwen" = "Qwen3.8-FN GSQ-RCO";
    "Strata/Qwen-Gyro" = "Qwen3.8-FN Gyro";
    "Strata/Coder" = "Qwen3.8-FN GSQ-RCO Coder";
    "Strata/Coder-Gyro" = "Qwen3.8-FN Gyro-Coder";
    "Strata/Coder-Orca" = "Qwen3.8-FN Orca-Abliterated GSQ-RCO Coder";
    "Strata/Swift" = "Swift 1.5 Qwen3.8-FN GSQ-RCO";
    "Strata/Swift-Uncensored" = "Swift 1.5 Qwen3.8-FN GSQ-RCO abliterated";
    "Strata/Signal-2" = "Signal 2 FN Gyro";
    "TabbyAPI/Qwen" = "Qwen3.8-FN EXL3";
    "Edge0/Edge0" = "Edge0-145B";
    "NInfer/Inkling" = "Inkling 2 Mini GSQ-RCO";
  };

  # Pi runs inside bubblewrap: $HOME is an empty tmpfs with only what Pi needs bound back in, the
  # project (the git toplevel of the working directory, else the directory itself) is the only
  # writable path outside ~/.pi, and ~/.ssh, ~/.gnupg, browser profiles and the rest of $HOME are
  # simply absent. The network is shared (llama-swap, web access, npm). Setuid binaries such as
  # sudo cannot elevate (bwrap sets no_new_privs). The nix daemon socket stays reachable through
  # /nix, which the harness's nix tool needs; it also means Pi can ask the daemon to build.
  # PI_NO_SANDBOX=1 in the invoking shell runs Pi unsandboxed.
  harnessDir = config.programs.pi.harness.package;
  inherit (config.programs.pi.harness) devPath;

  # Guardrail extensions are loaded by the wrapper with -e, from the read-only store, so Pi
  # cannot unload them from its own session by editing settings.json (settings cannot disable an
  # -e extension). Subagent sessions do not get -e flags; they load extensions from settings.json
  # (the harness package), so the guardrails stay in the harness package too and load twice in the
  # main session, which is harmless for a tool_call guard.
  lockedArgs = lib.concatMapStringsSep " " (
    e: "-e ${lib.escapeShellArg "${harnessDir}/extensions/${e}.ts"}"
  ) cfg.lockedHarnessExtensions;

  sandboxedPi = pkgs.writeShellApplication {
    name = "pi";
    runtimeInputs = [
      pkgs.bubblewrap
      pkgs.coreutils
      pkgs.findutils
      pkgs.git
    ]
    # Pi reads the clipboard through wl-paste (and writes it through wl-copy) on Wayland.
    ++ lib.optional cfg.sandbox.clipboard pkgs.wl-clipboard;
    text = ''
      # --allow-nix-changes is this wrapper's own flag (same as PI_SANDBOX_ALLOW_NIX_CHANGES=1);
      # it is removed before the remaining arguments reach Pi.
      pi_args=()
      for arg in "$@"; do
        if [ "$arg" = --allow-nix-changes ]; then
          PI_SANDBOX_ALLOW_NIX_CHANGES=1
        else
          pi_args+=("$arg")
        fi
      done
      set -- "''${pi_args[@]}"

      # The sandbox's $HOME is a tmpfs with only ~/.pi bound back; keep pi-lens state there.
      export PI_LENS_HOME="$HOME/.pi/pi-lens"
      # pi-lens reads its global config from here (the harness module writes it): ~/.pi-lens is on the
      # sandbox's tmpfs, but ~/.pi is bound back.
      export PI_LENS_CONFIG_PATH="$HOME/.pi/pi-lens/config.json"
      # uvx (the freecad MCP server) needs a writable cache and tool dir; ~/.local/share/uv is bound
      # read-only below (for uv's pythons), so keep both with the rest of Pi's state.
      export UV_CACHE_DIR="$HOME/.pi/uv-cache"
      export UV_TOOL_DIR="$HOME/.pi/uv-tools"
      export UV_TOOL_BIN_DIR="$HOME/.pi/uv-tools/bin"

      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (name: path: ''
          if [ -s ${lib.escapeShellArg path} ]; then
            ${name}="$(cat ${lib.escapeShellArg path})"
            export ${name}
          fi
        '') cfg.secretEnv
      )}

      # The guardrail -e flags go before the arguments, which hides Pi's subcommands (list,
      # install, ...) from it: Pi would take "list" as a prompt. Subcommands load no extensions,
      # so they get no flags.
      locked=(${lockedArgs})
      case "''${1:-}" in
        install | remove | uninstall | update | list | config | auth | mcp) locked=() ;;
      esac

      if [ -n "''${PI_NO_SANDBOX:-}" ]; then
        exec ${lib.getExe pkgs.pi-coding-agent} "''${locked[@]}" "$@"
      fi

      cwd="$(pwd -P)"
      root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)"
      root="''${root:-$cwd}"
      if [ "$root" = "$HOME" ] || [ "$root" = / ]; then
        echo "pi: refusing to sandbox with $root as the project; cd into a project directory (or set PI_NO_SANDBOX=1)" >&2
        exit 1
      fi

      mkdir -p "$HOME/.pi"

      # Without the display sockets, wl-copy, wl-paste and xclip cannot work. With the variables
      # unset Pi sees a headless session and copies through the terminal (OSC 52) instead, and
      # cannot paste images; with them set and the sockets missing, its native copy just fails.
      # X11 is never bound (DISPLAY stays unset); Wayland is only bound with sandbox.clipboard.
      display_args=(--unsetenv WAYLAND_DISPLAY --unsetenv DISPLAY)
      ${lib.optionalString cfg.sandbox.clipboard ''
        wl_sock="''${WAYLAND_DISPLAY:-}"
        case "$wl_sock" in
          "") ;;
          /*) ;;
          *) wl_sock="''${XDG_RUNTIME_DIR:-}/$wl_sock" ;;
        esac
        if [ -n "$wl_sock" ] && [ -S "$wl_sock" ]; then
          display_args=(--unsetenv DISPLAY --dir "$(dirname "$wl_sock")" --bind "$wl_sock" "$wl_sock")
        fi
      ''}

      args=(
        --unshare-all --share-net --die-with-parent
        --proc /proc --dev /dev --tmpfs /tmp
        "''${display_args[@]}"
        --ro-bind /nix /nix
        --ro-bind /etc /etc
        # /bin/sh: pi-async spawns tasks through the hardcoded /bin/sh, which NixOS only provides
        # as a symlink into /nix; without it every async_run fails with "Failed to start detached task".
        --ro-bind-try /bin /bin
        # /usr/bin/env: npm-installed tools (pi-lens's tsc, biome, oxlint) use `#!/usr/bin/env node`; without it
        # they fail with "bad interpreter", so pi-lens cannot verify typescript and never starts the TS server.
        --ro-bind-try /usr/bin /usr/bin
        --ro-bind-try /run/current-system /run/current-system
        --tmpfs "$HOME"
        --symlink "$(readlink "$HOME/.nix-profile" || echo /nonexistent)" "$HOME/.nix-profile"
        --ro-bind-try "$HOME/.local/state/nix" "$HOME/.local/state/nix"
        --ro-bind-try "$HOME/.local/bin" "$HOME/.local/bin"
        --ro-bind-try "$HOME/.local/share/uv" "$HOME/.local/share/uv"
        --ro-bind-try "$HOME/.config/git" "$HOME/.config/git"
        --ro-bind-try "$HOME/.gitconfig" "$HOME/.gitconfig"
        --ro-bind-try "$HOME/.config/nix" "$HOME/.config/nix"
        # MCP servers for pi-mcp-adapter (declared below; read-only so Pi cannot add servers).
        --ro-bind-try "$HOME/.config/mcp" "$HOME/.config/mcp"
        --bind-try "$HOME/.cache/nix" "$HOME/.cache/nix"
        --bind-try "$HOME/.npm" "$HOME/.npm"
        # Claude Code's login and session files for pi-claude-bridge. Read-write: the bridge keeps
        # its sessions under ~/.claude/projects. This exposes the Claude login to the sandbox.
        --bind-try "$HOME/.claude" "$HOME/.claude"
        --bind "$HOME/.pi" "$HOME/.pi"
        --bind "$root" "$root"
        --ro-bind-try "$root/.git/hooks" "$root/.git/hooks"
        --ro-bind-try "$root/.git/config" "$root/.git/config"
        --chdir "$cwd"
      )
      ${lib.concatMapStringsSep "
" (
        p: ''args+=(--ro-bind-try "${p}" "${p}")''
      ) cfg.sandbox.readOnlyPaths}
      ${lib.optionalString (devPath != null) ''
        # programs.pi.harness.devPath: Pi loads the harness from this working copy. Read-only
        # (Pi must not edit its own guardrails), unless it is inside the project, which is
        # already bound read-write above.
        dev=${lib.escapeShellArg devPath}
        case "$dev/" in
          "$root"/*) ;;
          *) args+=(--ro-bind-try "$dev" "$dev") ;;
        esac
      ''}
      ${lib.concatMapStringsSep "
" (
        p:
        ''args+=(--bind-try "${p}" "${p}" --ro-bind-try "${p}/.git/hooks" "${p}/.git/hooks" --ro-bind-try "${p}/.git/config" "${p}/.git/config")''
      ) cfg.sandbox.readWritePaths}

      # Read-only unless PI_SANDBOX_ALLOW_NIX_CHANGES is set for this launch.
      if [ -n "''${PI_SANDBOX_ALLOW_NIX_CHANGES:-}" ]; then mode=--bind-try; else mode=--ro-bind-try; fi
      ${lib.concatMapStringsSep "\n" (
        p:
        ''args+=("$mode" "${p}" "${p}" --ro-bind-try "${p}/.git/hooks" "${p}/.git/hooks" --ro-bind-try "${p}/.git/config" "${p}/.git/config")''
      ) cfg.sandbox.switchablePaths}

      # Pi compiles the harness extensions' TypeScript with jiti and caches the output in /tmp/jiti,
      # which is a fresh tmpfs on every launch: without help each start recompiles everything (~10 s).
      # Warm a cache once per pi/harness version, in a run that only loads the store extensions
      # (--list-models, no model, no prompt), then overlay it read-only under /tmp/jiti. Writes land
      # in the throwaway overlay, so the sandboxed Pi cannot poison the cache that later launches
      # (including the locked guardrail extensions) load compiled code from.
      jiti="$HOME/.cache/pi-jiti"
      stamp=${lib.escapeShellArg "${pkgs.pi-coding-agent}:${harnessDir}"}
      ${lib.optionalString (devPath != null) ''
        # programs.pi.harness.devPath: the extensions load from the working copy, and jiti's cache
        # is keyed on their path, so the store-package cache never hits. Fold a fingerprint of the
        # checkout into the stamp: it re-warms after the harness is edited, not on every launch.
        dev=${lib.escapeShellArg devPath}
        stamp="$stamp:$dev:$(find "$dev/extensions" "$dev/package.json" "$dev/package-lock.json" \
          -type f -printf '%T@ %p\n' 2>/dev/null | sort | sha1sum | cut -d' ' -f1)"
      ''}
      if [ "$(cat "$jiti/stamp" 2>/dev/null || true)" != "$stamp" ]; then
        echo "pi: warming the extension cache (first launch after an update)..." >&2
        rm -rf "$jiti"
        mkdir -p "$jiti/cache"
        if bwrap "''${args[@]}" --bind "$jiti/cache" /tmp/jiti \
          ${lib.getExe pkgs.pi-coding-agent} "''${locked[@]}" --list-models >/dev/null 2>&1; then
          echo "$stamp" > "$jiti/stamp"
        fi
      fi
      if [ -d "$jiti/cache" ]; then
        args+=(--overlay-src "$jiti/cache" --tmp-overlay /tmp/jiti)
      fi

      exec bwrap "''${args[@]}" ${lib.getExe pkgs.pi-coding-agent} "''${locked[@]}" "$@"
    '';
  };
in
{
  options.programs.pi = {
    llamaSwapUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "http://dosei:18020/v1";
      description = ''
        Base URL of a llama-swap router (one that starts and stops local backends as models are
        requested). It is written to the `llama-swap` section of ~/.pi/agent/settings.json, and
        pi-llama-swap registers the router's models as Pi's `llama-swap` provider, used as the
        default. Null leaves the section alone.
      '';
    };

    secretEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        OPENALEX_API_KEY = "/run/user/1000/secrets/openalex_api_key";
      };
      description = ''
        Environment variables the `pi` wrapper exports, each read from the file at the given path
        when it exists and is non-empty. For secrets the wrapper should not have in the store.
      '';
    };

    lockedHarnessExtensions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "protected-paths" ];
      description = ''
        Guardrail extensions from pi-harness-config (names without `.ts`) that the `pi` wrapper loads
        itself with `-e` from the Nix store. Pi cannot turn them off through settings.json, and the
        store is read-only, so they stay in force in Pi's own session whatever Pi or its tools change.
        Subagent sessions do not receive these flags and load extensions from settings.json, so the
        extension must also stay in the harness package; it then loads twice in the main session.
        Needs `sandbox.enable` (the wrapper).
      '';
    };

    sandbox = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Run `pi` inside a bubblewrap sandbox (see `sandboxedPi`): only the project directory and
          ~/.pi are writable, and most of $HOME (SSH and GPG keys, browser profiles) is not visible.
          Set `PI_NO_SANDBOX=1` to bypass it for one run.
        '';
      };
      clipboard = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Bind the Wayland socket into the sandbox and put `wl-clipboard` on its PATH, so Pi can
          paste clipboard images (ctrl+v) and copy through the real clipboard. Off by default
          because the socket is not clipboard-only: Pi can then read the clipboard at any time
          (passwords copied from a manager included) and use whatever other protocols the
          compositor offers its clients, not just the clipboard. X11 is never bound.
        '';
      };
      readOnlyPaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "$HOME/Documents/reference" ];
        description = "Extra paths bound read-only into the sandbox (skipped when missing; `$HOME` expands).";
      };
      readWritePaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "$HOME/.cache/uv" ];
        description = "Extra paths bound read-write into the sandbox (skipped when missing; `$HOME` expands). A git repo's .git/hooks and .git/config stay read-only.";
      };
      switchablePaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "/etc/nixos" ];
        description = ''
          Paths bound read-only into the sandbox, and read-write only for a launch with
          `PI_SANDBOX_ALLOW_NIX_CHANGES=1` set (e.g. `PI_SANDBOX_ALLOW_NIX_CHANGES=1 pi`) or with `pi --allow-nix-changes`. Skipped when missing; `$HOME`
          expands. A git repo's .git/hooks and .git/config stay read-only either way.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Adds pi-harness-config's store path to settings.json (see its Home Manager module). Extension
    # management (which extensions load) is the harness's own option, programs.pi.harness
    # .excludedExtensions. The locked guardrails are deliberately not excluded from it, so
    # subagent sessions load them too.
    programs.pi.harness.enable = true;

    # The harness's scholar_search tool takes the OpenAlex and Semantic Scholar keys from the environment,
    # and pi-web-access takes EXA_API_KEY for unthrottled Exa search. Edit them with
    # `sops secrets/pi.yaml`; the age key is ~/.config/sops/age/keys.txt.
    sops = {
      age.keyFile = "${config.xdg.configHome}/sops/age/keys.txt";
      defaultSopsFile = ../../../../secrets/pi.yaml;
      secrets = {
        openalex_api_key = { };
        semantic_scholar_api_key = { };
        exa_api_key = { };
      };
    };
    programs.pi.secretEnv = {
      OPENALEX_API_KEY = config.sops.secrets.openalex_api_key.path;
      SEMANTIC_SCHOLAR_API_KEY = config.sops.secrets.semantic_scholar_api_key.path;
      EXA_API_KEY = config.sops.secrets.exa_api_key.path;
    };

    # MCP servers Pi's adapter (pi-mcp-adapter, from the harness) loads from ~/.config/mcp/mcp.json.
    xdg.configFile."mcp/mcp.json".text = builtins.toJSON {
      mcpServers = { inherit (import ../claude-code/mcp.nix { inherit pkgs; }) freecad; };
    };

    home = {
      activation = {
        # The router's models used to be a local-llm provider in models.json; pi-llama-swap
        # provides them now, so drop the stale copy.
        piDropLocalLlm = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          models="$HOME/.pi/agent/models.json"
          if [ -s "$models" ] && ${lib.getExe pkgs.jq} -e '.providers["local-llm"]' "$models" >/dev/null 2>&1; then
            tmp="$(mktemp)"
            ${lib.getExe pkgs.jq} 'del(.providers["local-llm"])' "$models" > "$tmp" && run install -m 644 "$tmp" "$models"
            rm -f "$tmp"
          fi
        '';

        # The router's models used to get per-model overrides here, to tell Pi how to switch
        # thinking. The router advertises that now, so drop the stale overrides, and the provider
        # entry with them once nothing else is in it (Pi rejects an empty provider entry).
        piLlamaSwapModels = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          models="$HOME/.pi/agent/models.json"
          if [ -s "$models" ]; then
            tmp="$(mktemp)"
            ${lib.getExe pkgs.jq} '
              del(.providers["llama-swap"].modelOverrides)
              | if .providers["llama-swap"] == {} then del(.providers["llama-swap"]) else . end' \
              "$models" > "$tmp" && run install -m 644 "$tmp" "$models"
            rm -f "$tmp"
          fi
        '';

        # An empty `llama-swap` credential in auth.json (left by an abandoned /login) overrides the
        # extension's own key, so Pi fails with "No API key found for llama-swap". Drop it only
        # while its key is empty; a real key is left alone.
        piDropEmptyLlamaSwapAuth = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          auth="$HOME/.pi/agent/auth.json"
          providers=${lib.escapeShellArg (builtins.toJSON localProviders)}
          if [ -s "$auth" ] && ${lib.getExe pkgs.jq} -e --argjson p "$providers" \
            'any($p[] as $k | .[$k]; (.key // null) == "")' "$auth" >/dev/null 2>&1; then
            tmp="$(mktemp)"
            ${lib.getExe pkgs.jq} --argjson p "$providers" \
              'reduce $p[] as $k (.; if (.[$k].key // null) == "" then del(.[$k]) else . end)' \
              "$auth" > "$tmp" && run install -m 600 "$tmp" "$auth"
            rm -f "$tmp"
          fi
        '';

        # Pi pulls models only from the llama-swap router: a `llama.cpp` login in auth.json would
        # add a second provider, so drop it. (settings.json also scopes enabledModels to the router.)
        piOnlyLlamaSwapAuth = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          auth="$HOME/.pi/agent/auth.json"
          if [ -s "$auth" ] && ${lib.getExe pkgs.jq} -e 'has("llama.cpp")' "$auth" >/dev/null 2>&1; then
            tmp="$(mktemp)"
            ${lib.getExe pkgs.jq} 'del(.["llama.cpp"])' "$auth" > "$tmp" && run install -m 600 "$tmp" "$auth"
            rm -f "$tmp"
          fi
        '';

        # Pi's settings.json is Pi-owned (it also holds model and thinking choices), so merge
        # instead of replacing the file: set the defaults and router URL. Extension entries
        # (`packages`) are the harness module's alone; nothing here touches them.
        piSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          settings="$HOME/.pi/agent/settings.json"
          run mkdir -p "$(dirname "$settings")"
          [ -s "$settings" ] || echo '{}' > "$settings"
          tmp="$(mktemp)"
          ${lib.getExe pkgs.jq} \
            --arg model ${lib.escapeShellArg defaultModel} \
            --arg url ${lib.escapeShellArg (toString cfg.llamaSwapUrl)} \
            --arg provider ${lib.escapeShellArg defaultProvider} \
            --argjson renamed ${lib.escapeShellArg (builtins.toJSON renamedModels)} \
            --argjson providers ${lib.escapeShellArg (builtins.toJSON llamaSwapProviders)} \
            --argjson modelProviders ${lib.escapeShellArg (builtins.toJSON modelProviders)} \
            '(if .defaultProvider == "llama.cpp" then del(.defaultProvider, .defaultModel) else . end) |
             (if .defaultProvider == "local-llm" then del(.defaultProvider, .defaultModel) else . end) |
             (if (.defaultProvider as $dp | $dp == "llama-swap" or any($providers[]; . == $dp))
                and ($renamed[.defaultModel // ""] != null)
              then .defaultModel = $renamed[.defaultModel] else . end) |
             (if (.defaultProvider as $dp | $dp == "llama-swap" or any($providers[]; . == $dp))
                and ($modelProviders[.defaultModel // ""] != null)
              then .defaultProvider = $modelProviders[.defaultModel] else . end) |
             .enabledModels = [$providers[] | . + "/*"] |
             .defaultProvider //= $provider | .defaultModel //= $model |
             (if $url != "" then .["llama-swap"].url = $url else . end)' \
            "$settings" > "$tmp" && run install -m 644 "$tmp" "$settings"
          rm -f "$tmp"
        '';
      };

      packages = [ (if cfg.sandbox.enable then sandboxedPi else pkgs.pi-coding-agent) ];

      # The browser backend for the harness's agent_browser tool: agent-browser drives Firefox
      # (over WebDriver BiDi) instead of downloading Chrome, which the sandbox could not keep
      # anyway: ~/.agent-browser is on the sandbox's tmpfs $HOME.
      sessionVariables = {
        AGENT_BROWSER_ENGINE = "firefox";
        AGENT_BROWSER_EXECUTABLE_PATH = lib.getExe pkgs.firefox;
      };
    };
  };
}
