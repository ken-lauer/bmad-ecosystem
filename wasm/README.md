# Bmad and Tao in WebAssembly

Tao compiled to WebAssembly, with a small web page to run it in a browser: lattice files are
edited and parsed, tracked and plotted entirely on the user's machine, with nothing to install.

Status: experimental. All examples of `bmad-doc/tao_examples` run and agree with a native build.

## Building

Needs Emscripten (`emcc`), ninja, node, python3 and zstd. Tested on macOS (arm64) and Linux (x86-64)
with Emscripten 7.0.1.

```bash
wasm/fetch_toolchain.sh        # Downloads the Fortran compiler for WebAssembly and the libraries.
python3 wasm/gen_ninja.py      # Writes wasm/build/build.ninja
ninja -C wasm/build            # sim_utils, forest, bmad, tao -> wasm/build/tao.js, tao.wasm. ~10 min.
python3 wasm/build_web.py      # Assembles the web page in wasm/build/web
python3 -m http.server -d wasm/build/web     # Then open http://localhost:8000
```

The compiler and the libraries (LAPACK, LAPACK95, GSL, FGSL, FFTW, xraylib, HDF5) come from
https://github.com/ken-lauer/bmad-wasm-toolchain, where they are built and released: building the
compiler takes hours. `wasm/toolchain.env` names the release that is used. It is unpacked in
`$BMAD_WASM_TOOLCHAIN` (default `~/.cache/bmad-wasm-toolchain`). Emscripten has to be the version
that the release was built with (`share/VERSION` in that directory). If there is no compiler
for your machine in the release, build the toolchain from its sources into the same directory.
Nothing of the regular Bmad build system (`util/`) is used.

The GitHub workflow `.github/workflows/wasm-pages.yml` does all of this and publishes the page to
the `gh-pages` branch (replacing it), to be served with GitHub Pages. The objects of the last
build are cached, so only what changed is compiled: a full build takes about an hour.

## How it works

- **Compiler.** LLVM flang cannot generate WebAssembly out of the box. The R project maintains a
  patched LLVM that can (https://github.com/r-wasm/llvm-project). More patches were needed for
  Bmad and its libraries: they are in the toolchain repository. Linking is done by Emscripten.
- **Build.** `gen_ninja.py` scans the Fortran sources for module dependencies and writes a Ninja file.
- **Tao interface.** The page drives Tao through `tao_c_interface_mod` (as PyTao does): commands in,
  output lines out. Tao runs in a web worker (`web/tao_worker.js`), with its files in memory.
- **Plots.** The quick_plot Cairo backend (`sim_utils/plot/cairo_interface.f90`) is used unchanged.
  It encodes drawing as a display list. `src/qp_web.c` takes the place of `qp_cairo.c` and hands the
  list to JavaScript, where `web/qp_render.js` (a port of `qp_cairo_render.c`) draws it on a canvas.
- **Shims.** `src/web_shims.c` replaces readline (tab completion still works, through Tao's own
  completion engine), the display size query, and two things flang or the FFTW build lack.

## Changes to the Bmad sources

- `ACC_NO_QUAD_PRECISION` (set for this build): `quadp = rp`, since there is no quad precision in
  WebAssembly. The absolute time of a particle (`coord_struct%t`) is then double precision.
- Three small fixes that any compiler benefits from: a missing explicit interface for `err_exit`,
  `use omp_lib` without the OpenMP sentinel, and a `size_t` argument declared as `hsize_t`.

## The SDK

The workflow `.github/workflows/wasm-pages.yml` also packs what another program needs to build
against this Bmad for WebAssembly, and uploads it to the rolling release `wasm-sdk` as
`bmad-wasm-sdk-linux-x86_64.tar.zst`:

- `toolchain/`: the Fortran compiler (a Linux x86-64 binary), its modules and runtime, and
  `prefix/` with the libraries. This is the toolchain release that Bmad was built with.
- `bmad/`: `lib/` and `mod/` of `wasm/build`.
- `SDK_INFO`: the commit, the Bmad release, and the Emscripten and flang versions.

Lucifer's WebAssembly build is its user.

## Testing

```bash
node wasm/test/run_tao.mjs bmad-doc/tao_examples/fodo "-init tao.init" "show lattice"
python3 wasm/test/compare_native.py --native-tao <path to native tao>
node wasm/test/browser_check.mjs "http://localhost:8000/?example=cesr&start&cmd=show+universe" shot.png
```

The page takes `?example=<name>&start&cmd=<command>&cmd=...` to open in a given state.

## Limitations

- One thread (no OpenMP, no MPI) and 32 bit memory (4 GB at most).
- No quad precision (see above).
- Plot files (`write ps`, ...) cannot be made. HDF5 is built without zlib (no compressed data sets).
- Tao cannot be restarted in place: the page starts a new WebAssembly instance each time.
- Some old code calls `err_exit` without an explicit interface. In WebAssembly such a call traps
  instead of printing its message. Either way Tao stops.
- `help` needs the Tao documentation files, which are not bundled.
