{ pkgs }:
# llama.cpp at the head of ggml-org/llama.cpp#33695 (Qwen4-35B-A3B DFlash2 drafting and the
# converter for RadixArk's drafter), CUDA for the Ada cards (sm_89) only, without the web UI
# (nixpkgs builds tools/ui with npm; this older tree has none).
(pkgs.llama-cpp.override { cudaSupport = true; }).overrideAttrs (old: {
  version = "pr33695-c57ff65";
  src = pkgs.fetchFromGitHub {
    owner = "n-belokopytov";
    repo = "llama.cpp";
    rev = "c57ff65f950d89a03d9f30aa3807ef6e964c81c1";
    hash = "sha256-yGbvYEbvUg0mkqG6ZqBbuMpt7c5hqnhS0Un6/kS1W5A=";
  };
  nativeBuildInputs = builtins.filter (
    p: !(builtins.elem (p.pname or "") [ "nodejs" ]) && (p.name or "") != "npm-config-hook"
  ) old.nativeBuildInputs;
  # This tree's ggml-cuda includes nvml.h, which nixpkgs' CUDA inputs for llama.cpp lack.
  buildInputs = old.buildInputs ++ [ pkgs.cudaPackages.cuda_nvml_dev ];
  # The JSON-schema converter takes a trailing `\$` for the end anchor and leaves a trailing
  # backslash (a 400 on pi-async's `^\$` tool parameter). With the patch such a pattern is
  # unsupported, which accepts any string, as the converter already does for other patterns.
  patches = (old.patches or [ ]) ++ [ ./json-schema-escaped-dollar.patch ];
  preConfigure = "";
  npmDeps = null;
  cmakeFlags = old.cmakeFlags ++ [ "-DCMAKE_CUDA_ARCHITECTURES=89" ];
})
