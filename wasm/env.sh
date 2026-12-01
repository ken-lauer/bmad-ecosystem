# Common settings for the WebAssembly build. Source this file.
#
# BMAD_WASM_TOOLCHAIN: Directory of the toolchain (the Fortran compiler for WebAssembly and the
# libraries Bmad needs). wasm/fetch_toolchain.sh downloads it.

export BMAD_WASM_TOOLCHAIN=${BMAD_WASM_TOOLCHAIN:-$HOME/.cache/bmad-wasm-toolchain}
TC=$BMAD_WASM_TOOLCHAIN
FLANG=$TC/build/bin/flang
RTLIB=$TC/wasm/lib/libflang_rt.runtime.a
PREFIX=$TC/prefix
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN)}

# Compiler settings of the environment (EG an activated conda environment) are for native builds.
unset CC CXX FC F77 F90 AR LD RANLIB NM STRIP CFLAGS CXXFLAGS CPPFLAGS FFLAGS FCFLAGS LDFLAGS
unset SDKROOT MACOSX_DEPLOYMENT_TARGET CMAKE_ARGS CMAKE_PREFIX_PATH CONDA_BUILD_SYSROOT

for tool in emcc emar ninja node; do
  if ! command -v $tool >/dev/null; then
    echo "ERROR: $tool not found. Install emscripten, ninja and node." >&2
    return 1 2>/dev/null || exit 1
  fi
done

if [ ! -x "$FLANG" ]; then
  echo "ERROR: no Fortran compiler in $TC. Run wasm/fetch_toolchain.sh." >&2
  return 1 2>/dev/null || exit 1
fi
