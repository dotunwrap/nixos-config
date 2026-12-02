#!/usr/bin/env bash
# Builds the edge0-strata environment and downloads Edge0-145B-q3k if missing.
# Runs inside edge0-setup-fhs (see default.nix), which provides gcc 15, uv, cmake and ninja.
set -euo pipefail

: "${EDGE0_DIR:?}"
: "${EDGE0_REV:?}"
: "${EDGE0_LLAMA_REV:?}"
: "${EDGE0_MODEL_DIR:?}"
: "${EDGE0_MODEL_REV:?}"
: "${EDGE0_CUDA_ARCHS:=89}"

say() { printf '\n== %s\n' "$*"; }

export CC=/usr/bin/gcc CXX=/usr/bin/g++ CUDAHOSTCXX=/usr/bin/g++ NVCC_CCBIN=/usr/bin/g++

say "checkout"
mkdir -p "$(dirname "$EDGE0_DIR")"
if [ ! -d "$EDGE0_DIR/.git" ]; then
  git clone --depth 1 https://github.com/Edge0-AI/Edge0.git "$EDGE0_DIR"
fi
if [ -n "$EDGE0_REV" ] && [ "$(git -C "$EDGE0_DIR" rev-parse HEAD)" != "$EDGE0_REV" ]; then
  git -C "$EDGE0_DIR" fetch --depth 1 origin "$EDGE0_REV"
  git -C "$EDGE0_DIR" checkout -q "$EDGE0_REV"
fi

STRATA_DIR="$EDGE0_DIR/edge0-strata"
cd "$STRATA_DIR"

say "ggml (pinned llama.cpp)"
if [ ! -f third_party/llama.cpp/CMakeLists.txt ]; then
  mkdir -p third_party/llama.cpp
  curl -fL "https://github.com/ggml-org/llama.cpp/archive/${EDGE0_LLAMA_REV}.tar.gz" |
    tar -xz --strip-components=1 -C third_party/llama.cpp
fi

say "venv and CUDA 13 wheels"
PY="$STRATA_DIR/.venv/bin/python"
[ -x "$PY" ] || uv venv --python 3.12 .venv
uv pip install --python "$PY" -r requirements.txt \
  huggingface_hub \
  nvidia-cuda-nvcc==13.0.88 \
  nvidia-cuda-crt==13.0.88 \
  nvidia-cuda-cccl==13.0.85 \
  nvidia-nvvm==13.0.88 \
  nvidia-cuda-runtime==13.0.96 \
  nvidia-cublas==13.1.1.3

say "CUDA header (glibc rsqrt)"
"$PY" - <<'PY'
import pathlib, shutil, sys, sysconfig

h = pathlib.Path(sysconfig.get_paths()["purelib"]) / "nvidia/cu13/include/crt/math_functions.h"
if not h.exists():
    sys.exit(f"{h} not found")
s = h.read_text()
if "__EDGE0_RSQ_EXC" in s:
    print("already patched")
    sys.exit(0)
shutil.copy(h, h.with_name(h.name + ".orig"))
guard = (
    "#if !defined(__EDGE0_RSQ_EXC)\n#if defined(__THROW)\n#define __EDGE0_RSQ_EXC __THROW\n"
    "#else\n#define __EDGE0_RSQ_EXC\n#endif\n#endif\n"
)
dbl = "extern __DEVICE_FUNCTIONS_DECL__ __device_builtin__ double                 rsqrt(double x);"
flt = "extern __DEVICE_FUNCTIONS_DECL__ __device_builtin__ float                  rsqrtf(float x);"
for old in (dbl, flt):
    if s.count(old) != 1:
        sys.exit(f"unexpected header layout, expected one of: {old}")
s = s.replace(dbl, guard + dbl[:-1] + " __EDGE0_RSQ_EXC;")
s = s.replace(flt, flt[:-1] + " __EDGE0_RSQ_EXC;")
h.write_text(s)
print("patched", h)
PY

say "CUDA 13 toolkit layout"
CU_SRC="$STRATA_DIR/.venv/lib/python3.12/site-packages/nvidia/cu13"
CU="$STRATA_DIR/.cuda13"
rm -rf "$CU"
mkdir -p "$CU/bin" "$CU/lib64"
for f in "$CU_SRC"/bin/*; do
  ln -s "$f" "$CU/bin/$(basename "$f")"
done
for d in include lib nvvm; do
  ln -s "$CU_SRC/$d" "$CU/$d"
done
for f in "$CU_SRC"/lib/*; do
  b=$(basename "$f")
  ln -s "$f" "$CU/lib64/$b"
  if [[ "$b" == *.so.* ]]; then
    base="${b%%.so.*}.so"
    [ -e "$CU/lib64/$base" ] || ln -s "$f" "$CU/lib64/$base"
  fi
done

say "build edge0-strata"
if [ ! -x "$STRATA_DIR/build/strata" ] || [ "${EDGE0_REBUILD:-0}" = "1" ]; then
  export PATH="$CU/bin:$PATH"
  export CUDAToolkit_ROOT="$CU"
  export LD_LIBRARY_PATH="$CU/lib64:${LD_LIBRARY_PATH:-}"
  export NIX_ENFORCE_NO_NATIVE=0
  cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_CUDA_COMPILER="$CU/bin/nvcc" \
    -DCUDAToolkit_ROOT="$CU" \
    -DCMAKE_CUDA_ARCHITECTURES="$EDGE0_CUDA_ARCHS" \
    -DSTRATA_ENABLE_CUDA=ON \
    -DSTRATA_GGML_DIR="$STRATA_DIR/third_party/llama.cpp"
  cmake --build build --target strata
fi

say "model weights"
if [ ! -f "$EDGE0_MODEL_DIR/model.json" ]; then
  mkdir -p "$EDGE0_MODEL_DIR"
  "$STRATA_DIR/.venv/bin/hf" download Edge0/Edge0-145B-q3k \
    --revision "$EDGE0_MODEL_REV" \
    --exclude "assets/*" \
    --local-dir "$EDGE0_MODEL_DIR"
else
  echo "model already present at $EDGE0_MODEL_DIR"
fi

echo "edge0-strata ready at $STRATA_DIR"
