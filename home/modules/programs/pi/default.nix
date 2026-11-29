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

  # Entries the harness already provides; dropped from settings.json so they do not load twice (a
  # duplicate makes every extension fail with "Tool ... conflicts"). Any pi-llama-swap entry is
  # dropped too, whichever package or store path it names: the harness registers that provider.
  # Any other source for the harness itself (a git:, https: or ssh: URL, with or without a ref,
  # which `pi install` writes) is dropped as well; only its Nix store path, added by the harness's
  # Home Manager module, is kept.
  bundledPiPackages = [
    "npm:pi-web-access"
    "npm:pi-open-tui"
  ];

  # Model Pi starts with, set only while settings.json has none so /model choices stick.
  defaultModel = "FN-125b-a6b-coder-iq1m";

  # graphify (PyPI `graphifyy`) is installed with uv against Nix's Python, since uv's
  # own downloaded interpreters cannot run on NixOS. Pinned: bump only after review.
  graphifyVersion = "0.9.107";

  # Pi runs inside bubblewrap: $HOME is an empty tmpfs with only what Pi needs bound back in, the
  # project (the git toplevel of the working directory, else the directory itself) is the only
  # writable path outside ~/.pi, and ~/.ssh, ~/.gnupg, browser profiles and the rest of $HOME are
  # simply absent. The network is shared (llama-swap, web access, npm). Setuid binaries such as
  # sudo cannot elevate (bwrap sets no_new_privs). The nix daemon socket stays reachable through
  # /nix, which the harness's nix tool needs; it also means Pi can ask the daemon to build.
  # PI_NO_SANDBOX=1 in the invoking shell runs Pi unsandboxed.
  harnessDir = config.programs.pi.harness.package;

  # Guardrail extensions are loaded by the wrapper with -e, from the read-only store, so Pi
  # cannot unload them by editing settings.json (settings cannot disable an -e extension, and
  # removing the harness package or its filter leaves them loaded). They are filtered out of the
  # package so they do not load twice.
  lockedArgs = lib.concatMapStringsSep " " (
    e: "-e ${lib.escapeShellArg "${harnessDir}/extensions/${e}.ts"}"
  ) cfg.lockedHarnessExtensions;
  filteredHarnessExtensions = lib.unique (
    cfg.excludedHarnessExtensions ++ cfg.lockedHarnessExtensions
  );

  sandboxedPi = pkgs.writeShellApplication {
    name = "pi";
    runtimeInputs = [
      pkgs.bubblewrap
      pkgs.coreutils
      pkgs.git
    ];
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

      if [ -n "''${PI_NO_SANDBOX:-}" ]; then
        exec ${lib.getExe pkgs.pi-coding-agent} ${lockedArgs} "$@"
      fi

      cwd="$(pwd -P)"
      root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)"
      root="''${root:-$cwd}"
      if [ "$root" = "$HOME" ] || [ "$root" = / ]; then
        echo "pi: refusing to sandbox with $root as the project; cd into a project directory (or set PI_NO_SANDBOX=1)" >&2
        exit 1
      fi

      mkdir -p "$HOME/.pi"

      args=(
        --unshare-all --share-net --die-with-parent
        --proc /proc --dev /dev --tmpfs /tmp
        --ro-bind /nix /nix
        --ro-bind /etc /etc
        --ro-bind-try /run/current-system /run/current-system
        --tmpfs "$HOME"
        --symlink "$(readlink "$HOME/.nix-profile" || echo /nonexistent)" "$HOME/.nix-profile"
        --ro-bind-try "$HOME/.local/state/nix" "$HOME/.local/state/nix"
        --ro-bind-try "$HOME/.local/bin" "$HOME/.local/bin"
        --ro-bind-try "$HOME/.local/share/uv" "$HOME/.local/share/uv"
        --ro-bind-try "$HOME/.config/git" "$HOME/.config/git"
        --ro-bind-try "$HOME/.gitconfig" "$HOME/.gitconfig"
        --ro-bind-try "$HOME/.config/nix" "$HOME/.config/nix"
        --bind-try "$HOME/.cache/nix" "$HOME/.cache/nix"
        --bind-try "$HOME/.npm" "$HOME/.npm"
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

      exec bwrap "''${args[@]}" ${lib.getExe pkgs.pi-coding-agent} ${lockedArgs} "$@"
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

    excludedHarnessExtensions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "permission-gate"
        "protected-paths"
      ];
      description = ''
        Extensions from pi-harness-config (files in its `extensions/` directory, without `.ts`) that
        Pi should not load. Pi's package filter is used, so the extensions stay in the store but
        are never loaded. With a non-empty list this module writes the harness's settings.json entry
        itself (as an object with an extension filter) instead of the harness's own module.
      '';
    };

    lockedHarnessExtensions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "protected-paths" ];
      description = ''
        Guardrail extensions from pi-harness-config (names without `.ts`) that the `pi` wrapper loads
        itself with `-e` from the Nix store. Pi cannot turn them off through settings.json, and the
        store is read-only, so they stay in force whatever Pi or its tools change. They are also left
        out of the harness package entry so they do not load twice. Needs `sandbox.enable` (the
        wrapper).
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
    # Adds pi-harness-config's store path to settings.json (see its Home Manager module), unless
    # extensions are excluded; then piHarnessPackage below writes the filtered entry instead.
    programs.pi.harness.enable = filteredHarnessExtensions == [ ];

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
          if [ -s "$auth" ] && ${lib.getExe pkgs.jq} -e '(.["llama-swap"].key // null) == ""' "$auth" >/dev/null 2>&1; then
            tmp="$(mktemp)"
            ${lib.getExe pkgs.jq} 'del(.["llama-swap"])' "$auth" > "$tmp" && run install -m 600 "$tmp" "$auth"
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

        # Same merge as the harness module's piHarnessPackage, but the entry is an object whose
        # `extensions` filter drops the excluded extensions. Any older string, git: or npm: entry for
        # the harness (or pi-web-access, which the store path provides) is replaced.
        piHarnessPackage = lib.mkIf (filteredHarnessExtensions != [ ]) (
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            settings="$HOME/.pi/agent/settings.json"
            run mkdir -p "$(dirname "$settings")"
            [ -s "$settings" ] || echo '{}' > "$settings"
            tmp="$(mktemp)"
            ${lib.getExe pkgs.jq} \
              --arg pkg ${lib.escapeShellArg "${config.programs.pi.harness.package}"} \
              --argjson excluded ${
                lib.escapeShellArg (builtins.toJSON (map (e: "!extensions/${e}.ts") filteredHarnessExtensions))
              } \
              'def src: if type == "string" then . else (.source // "") end;
               .packages = (((.packages // []) | map(select(src | test("pi-harness-config|pi-web-access") | not)))
                 + [{source: $pkg, extensions: $excluded}])' \
              "$settings" > "$tmp" && run install -m 644 "$tmp" "$settings"
            rm -f "$tmp"
          ''
        );

        # Pi's settings.json is Pi-owned (it also holds model and thinking choices), so merge
        # instead of replacing the file: set the defaults and router URL, and drop stale package
        # entries (named apart from the harness module's own piHarnessPackage).
        piSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          settings="$HOME/.pi/agent/settings.json"
          run mkdir -p "$(dirname "$settings")"
          [ -s "$settings" ] || echo '{}' > "$settings"
          tmp="$(mktemp)"
          ${lib.getExe pkgs.jq} \
            --arg model ${lib.escapeShellArg defaultModel} \
            --arg url ${lib.escapeShellArg (toString cfg.llamaSwapUrl)} \
            --argjson bundled ${lib.escapeShellArg (builtins.toJSON bundledPiPackages)} \
            'def id: if type == "string" then sub("@[^@/]*$"; "") else . end;
             (if .defaultProvider == "llama.cpp" then del(.defaultProvider, .defaultModel) else . end) |
             (if .defaultProvider == "local-llm" then del(.defaultProvider, .defaultModel) else . end) |
             .enabledModels = ["llama-swap/*"] |
             .defaultProvider //= "llama-swap" | .defaultModel //= $model |
             (if $url != "" then .["llama-swap"].url = $url else . end) |
             .packages = ((.packages // []) | map(select(
               (id as $i | ($bundled | map(id) | index($i)) == null)
               and ((type == "string" and test("pi-llama-swap")) | not)
               and ((type == "string" and test("pi-harness-config") and (startswith("/nix/store/") | not)) | not)
             )))' \
            "$settings" > "$tmp" && run install -m 644 "$tmp" "$settings"
          rm -f "$tmp"
        '';

        # Install the graphify CLI, then its Pi skill (written to ~/.pi/agent/skills/graphify).
        # Needs network on first run; a failure only warns so activation still succeeds.
        graphify = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          export UV_PYTHON_DOWNLOADS=never UV_PYTHON=${lib.getExe pkgs.python3}
          if ${lib.getExe pkgs.uv} tool install --quiet "graphifyy==${graphifyVersion}" \
            && "$HOME/.local/bin/graphify" install --platform pi >/dev/null; then
            :
          else
            echo "warning: graphify install failed; rerun home-manager switch with network" >&2
          fi
        '';
      };

      packages = [
        (if cfg.sandbox.enable then sandboxedPi else pkgs.pi-coding-agent)
        pkgs.uv
      ];

      sessionPath = [ "$HOME/.local/bin" ];
    };
  };
}
