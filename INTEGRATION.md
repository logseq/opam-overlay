# Windows ARM64 integration notes (Logseq native port)

Accumulated findings for porting the Logseq opam dependency cone and native
build to aarch64-pc-windows (MSVC). Status: analysis complete, empirical
validation pending.

## Dependency cone C-library exposure

The direct opam dependencies of deps/ui + deps/db-worker are almost entirely
pure OCaml or self-contained:

| package | C exposure | arm64 plan |
|---|---|---|
| digestif, yojson, ptime, mtime, uri, markup | none (pure OCaml / self-contained stubs) | none |
| dune, ocamlfind, melange, ppx chain | none | none |
| logseq-native-http | none (POSIX sockets) | none |
| ocaml-signal, rrbvec, melange-transit, melange-edn | none | none |
| lui | platform C bridge code — but compiled by Logseq's own build, not opam | review at build time |
| **sqlite3** | **external C library** | **needs source build + conf shim** |

## sqlite3 — the one hard nut

- `conf-sqlite3` upstream is mingw-only: hard-depends on
  `conf-mingw-w64-sqlite3-x86_64` and uses pkgconf personality
  `x86_64-w64-mingw32`. No MSVC variant exists.
- sqlite.org ships no win-arm64 prebuilt DLL (x64/x86 only) — the existing
  Logseq x64 Windows flow downloads `sqlite-dll-win-x64-*.zip` and swaps it
  into the mingw sysroot. That flow cannot work for arm64.
- The sqlite amalgamation is a single extremely portable C file; compiling it
  with clang-cl for aarch64 takes seconds.
- Plan: build sqlite3.dll + import lib from the amalgamation in the Logseq
  install-opam-deps flow (mirroring the SDL3 build procedure), drop a
  pkg-config `.pc` file into a private dir on PKG_CONFIG_PATH, and overlay a
  `conf-sqlite3` variant without the mingw constraints (or shadow it via
  pkgconf personality files).

## Binary dependencies

| dep | arm64 status |
|---|---|
| pdfium | `pdfium-win-arm64.tgz` exists in bblanchon/pdfium-binaries releases; `PDFIUM_WINDOWS_ARCHIVES` in deps/ui/ocaml_host/build.py needs an `arm64` entry (machine detection already handles arm64) |
| WebView2Loader | nuget package ships `runtimes/win-arm64/native/WebView2Loader.dll`; select by arch |
| SDL3 | build from source per windows-logseq-native-lui skill (same procedure, arm64 toolchain) |
| libwebp | build from source (skill documents binary package procedure) |

## opam-the-tool on arm64 windows

- opam 2.6.1 ships x64 binaries only; runs fine emulated on windows-11-arm.
- Under emulation `opam var arch` reports x86_64, so automatic port selection
  cannot infer arm64 — hence the explicit `--packages=...,arch-arm64,ocaml-env-msvcarm64`
  opt-in documented in the README.
- OCaml upstream has zero support for aarch64-w64-mingw32; the MSVC port
  (aarch64-pc-windows) is the only route, which is why existing mingw-based
  Windows flows (sqlite DLL swap, mingw sysroot paths) all need rethinking
  rather than tweaking.

## Validation status of the compiler itself

- world.opt full bootstrap: PASS (windows-11-arm CI, zero link errors)
- flexlink end-to-end link pipeline: PASS (bytecode + native toolchains)
- runtime validation suite (fiber growth, effects, GC, VEH stack overflow):
  in CI
- native dynlink (cmxs) relocation engine: bit-level fixes in
  flexdll `msvcarm64-work`; first empirical test in CI
