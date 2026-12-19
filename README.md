# opam-overlay — OCaml Windows ARM64 (MSVC)

An opam repository overlay adding experimental Windows ARM64 (MSVC toolchain)
support to OCaml 5.5.2, built from the `windows-arm64` branches of:

- [logseq/ocaml](https://github.com/logseq/ocaml) — compiler (dra27's 2024
  windows-on-arm64 work rebased onto 5.5.2, plus runtime/flexdll fixes)
- [logseq/flexdll](https://github.com/logseq/flexdll) — flexlink with arm64
  relocation support and alternatename semantics fixes
- [logseq/msvs-tools](https://github.com/logseq/msvs-tools) — MSVC environment
  detection with arm64 support (dra27's windows-on-arm64 branch)

## Prerequisites

- Windows ARM64 with Visual Studio 2022 including the ARM64 build tools
- **LLVM/clang-cl on PATH** — the OCaml arm64 runtime requires clang-cl
  (cl.exe cannot assemble the runtime's `.S` files); `msvs-detect` only
  injects the MSVC directories, so clang-cl must be independently available.
  GitHub's windows-11-arm runners have it preinstalled; on a user machine
  install LLVM or the VS "C++ Clang tools" component.
- Cygwin (opam's build recipes assume it on Windows)

## Usage (on Windows ARM64, native or x64-emulated opam)

```
opam repository add ocaml-arm64 https://github.com/logseq/opam-overlay.git --rank=1
opam switch create arm64 --packages=ocaml-base-compiler.5.5.2,arch-arm64,ocaml-env-msvcarm64
```

The explicit `--packages` opt-in is required: under x64 emulation opam reports
`arch=x86_64`, so automatic port selection cannot infer arm64 intent.

## Package inventory

| package | role |
|---|---|
| `ocaml.5.5.2` | virtual compiler package, adds `ocaml-env-msvcarm64` to the win32 env disjunction |
| `ocaml-compiler.5.5.2` | compiler build recipe; adds `--host=aarch64-pc-windows` selection and points at the fork sources |
| `arch-arm64.1` | port-selection marker (mirrors upstream `arch-x86_64`) |
| `ocaml-env-msvcarm64.1` | PATH/INCLUDE/LIB injection for the arm64 MSVC toolchain |
| `conf-msvcarm64.1` | runs `msvs-detect` for arm64 and records the environment |
| `msvs-detect.0.8.0+arm64` | detection scripts from the windows-on-arm64 branch |
| `flexdll.0.44+msvcarm64` | flexlink sources with arm64 relocations + alternatename fixes |

## Status

Experimental. Upstreaming of the compiler and flexdll changes is intended;
this overlay exists to unblock downstream consumers (Logseq) in the meantime.
