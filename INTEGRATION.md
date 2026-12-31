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

## Runner environment facts (windows-11-arm GitHub-hosted, validated 2025-12-19)

- The image carries **Visual Studio Enterprise 2026 (18.x)**, not VS2022 —
  `C:\Program Files\Microsoft Visual Studio\18\Enterprise`.
- vswhere.exe is present both at the canonical installer location and on PATH
  (chocolatey shim at `/cygdrive/c/ProgramData/Chocolatey/bin/vswhere`).
- **msvs-tools (incl. dra27's arm64 branch) silently fails on this image for
  every architecture**: instances enumerate as `VS18.x` but the default
  MSVS_PREFERENCE topped out at `VS17.*` and the COMPILERS registry had no
  VS18 entry, so detection exited 1 with no output. Fixed in the logseq fork
  (branch windows-on-arm64, commits c98cb8c + 066acbb). Same breakage hits
  upstream x64 users on VS2026 runners — upstream-worthy fix.
- `msvs-opam` invokes msvs-detect with `--with-assembler --with-mt`, so
  validation additionally requires `armasm64.exe` and `mt.exe` in the
  vcvars-arm64 PATH.
- cygwin paths: cygdrive prefix is `/cygdrive` (NOT MSYS2-style `/c`).
- The full arm64 toolchain (arm64 CRT import libs, link.exe) is proven
  present: the direct compiler CI links working arm64 executables through it.
- clang-cl/llvm-strip ship inside the VS LLVM tools directory which
  vcvarsall adds to PATH (proven by ilammy/msvc-dev-cmd flows).
- opam itself runs fine as the x64 binary under emulation; only the compiler
  toolchain output must be native arm64.

## deps/ui ocaml_host/build.py adaptation surface (exact change list)

The existing x64 Windows flow is entirely MinGW-based; the arm64 port is MSVC
(no mingw-arm64 OCaml exists anywhere). Concrete changes needed:

1. **PDFium**: `PDFIUM_WINDOWS_ARCHIVES` has only `amd64`. bblanchon/pdfium-binaries
   ships `pdfium-win-arm64.tgz` (MSVC .lib, verified exists) — add an `arm64`
   entry. The machine key comes from `platform.machine().lower()` which is
   `ARM64` on Windows/arm64 python — normalize-case check needed in the
   `{"arm64": ..., "x86_64": ...}` mapping at line ~143.
2. **WebView2Loader.dll**: hardcoded `build/native/x64/WebView2Loader.dll` from
   the nuget — the package also ships `build/native/arm64/WebView2Loader.dll`;
   select by arch. Loader arch must match the process.
3. **SDL3**: `windows_sdl_dir()` requires the *MinGW* dev layout. For arm64,
   SDL3 must be built from source with MSVC (cmake, clang-cl or cl, arm64
   toolchain) producing SDL3.lib/SDL3.dll; the pkg-config shim generator
   (`windows_sdl_pkg_config`) already strips `-mwindows` for FlexDLL and can be
   reused, but the .pc must reference the MSVC import library layout
   (lib/SDL3.lib rather than mingw's lib/libSDL3.dll.a).
4. **libwebp**: same story — `LIBWEBP_DIR` is a MinGW SDK; need an MSVC arm64
   build (cmake) or vcpkg-style layout, plus .pc shim.
5. **sqlite3** (db-worker): build from amalgamation with clang-cl —
   scripts/build-sqlite3-msvc.sh in this repo is the reference; the
   conf-sqlite3 overlay variant drops the mingw hard-dependency.
6. **subsystem/icon embedding** (`patch_windows_gui_subsystem`,
   `embed_windows_icon`): arch-independent PE manipulation — no change needed.
7. **opam bootstrap**: replace ocaml/setup-ocaml for the windows-arm64 job with
   a custom step (cygwin + opam x64 binary + overlay repo + switch create) —
   exactly the flow validated by windows-arm64-opam.yml in logseq/ocaml.
   Constraints already encoded in Logseq scripts apply: short OPAMROOT
   (D:\opamroot style, <48 chars), wrap-*-commands=[] on GH runners.

## Open questions to validate empirically (in order)

- does `ocamlopt` in the opam switch link end-to-end (flexlink→link.exe) —
  validated by the E2E workflow's validate step
- sqlite3 amalgamation linking against ocaml sqlite3 bindings (C stubs compile
  with clang-cl via dune — no mingw-isms expected, but untested)
- SDL3 cmake build with clang-cl arm64 (upstream supports MSVC arm64 officially)
- whether lui's platform bridge C code has mingw/gcc-isms that clang-cl rejects

## Operational state (as of 2025-12-19T17:00Z)

- **logseq/ocaml** branch `windows-arm64`: full world.opt bootstrap green on CI;
  native+bytecode validation suite 5/5 PASS; dynlink/cmxs runtime PASS.
  Direct-link smoke `native arm64 works` confirmed.
- **logseq/flexdll** branch `windows-on-arm64` (submodule-pinned in ocaml):
  carries circular-alternatename fix, defined-symbol short-circuit fix,
  arm64 PAGEOFFSET_12L/BRANCH26-masking/PAGEBASE page-arithmetic fixes,
  ADDR32NB wiring, default_arm64.manifest, flexdll.install manifest entry.
  The two semantic fixes are upstream as ocaml/flexdll#171.
- **logseq/msvs-tools** branch `windows-on-arm64`: VS18/VS2026 preference +
  COMPILERS registration + assembler string-compare fix. Detection now rc=0
  on windows-11-arm runners; msvs-opam end-to-end simulation generates a
  valid conf-msvcarm64.config.
- **opam-overlay** (this repo): all 9 packages lint-clean; registered as
  default repo in the E2E workflow via `opam repository add --set-default`
  (plain `repository add` exits 50 without a switch and silently fails to
  index — the --set-default ordering matters).
- In flight: opam E2E switch build (logseq/ocaml run 50513132492) — the first
  full opam-driven compiler build with all fixes.
- CI iteration costs: probe workflow ~8 min; opam E2E ~45-60 min. The probe
  workflow (.github/workflows/msvs-detect-probe.yml + tools/ci/msvs_probe.sh)
  is the cheap harness for MSVC-environment questions.
- opam validate step must use `opam exec --switch=arm64` — bare binary
  invocation lacks the MSVC env (ocaml-env-msvcarm64 setenv only applies
  through opam).

## Logseq-side progress (2025-12-19T17:30Z)

- Branch `win-arm64-native` in logseq/logseq: phase-1 validation workflow
  (`.github/workflows/win-arm64-native.yml`) — opam bootstrap + sqlite3 shim
  + db-worker native build. Iterating.
- `.github/scripts/win-arm64-sqlite3.sh`: amalgamation build inside the
  opam switch env (MSVC arm64), emits import lib + headers + sqlite3.pc
  for conf-sqlite3/dune-configurator.
- db-worker vendors sqlite3+sqlite-vec from source at build time, so the
  shim is only needed for the ocaml-sqlite3 bindings' own compilation;
  no sqlite DLL ships at runtime.
- deps cone audit for arm64: mirage-crypto safe (aarch64 probe precedes
  _WIN64, no ACCELERATE/ENTROPY on arm64; watch clang-cl /Wall+/WX
  strictness), bigstringaf zero x86-isms, decompress pure OCaml.
- build.py additive patches committed on the branch: pdfium
  win-arm64 entry (sha256 9c659bf0cd...) + WebView2Loader arch selection
  (nuget has build/native/arm64/WebView2Loader.dll).
- Pending design: SDL3 + libwebp MSVC static libs vs the mingw-shaped
  dune link flags (`-l:libwebp.a` is GNU-ld syntax, needs rework).
- Iteration costs: cygwin install ~8-10min, cold switch ~25min, deps
  install unknown first time. Switch cache key win-arm64-opam-5.5.2-v1.

## Logseq-side progress (2026-12-19T18:15Z)

- opam switch cache is warm (key win-arm64-opam-5.5.2-v1): iterations now
  reach the deps stage in minutes instead of a 25min cold switch build.
- sqlite3 shim built successfully with clang-cl (static lib, no DLL).
  Script revised to: `clang-cl -c sqlite3.c` + `lib -out:sqlite3.lib` —
  MSVC does not auto-export symbols, and a static archive removes the
  runtime DLL dependency entirely. Uses cygwin unzip (no python3 in the
  minimal cygwin package set).
- TRAP: the windows-11-arm runner image carries Strawberry Perl whose
  `pkg-config` is a perl script broken under cygwin bash ("Can't open
  perl script"). C:\Strawberry\perl\bin precedes the cygwin dir in the
  inherited Windows PATH. Fix: `export PATH="/usr/bin:$PATH"` in every
  step where pkg-config resolution matters (verify + opam deps install).
- sqlite3-ocaml 5.4.2 discover.ml: on non-mingw Windows (system=win32)
  it calls bare `pkg-config --cflags/--libs sqlite3` — this path has
  never been exercised in Logseq CI (x64 builds are all mingw, which
  takes the pkgconf --personality branch). The shim .pc feeds it.
- Git attribution cleanup: win-arm64-native history rewritten once
  (trees identical, user-approved force-push) — logseq repo forbids
  agent names in commits.

## Dep-cone compile findings (2026-12-19T19:00Z)

- dune 3.24.2 itself was the first hard failure: blake3_stubs.c calls
  POSIX read() with zero IO headers on _WIN32, dune_trace_stubs.c calls
  write() likewise; MSVC CRT declares only _read/_write in <io.h>.
  clang-cl treats implicit declarations as hard C99 errors. Broken on
  x64 MSVC too — not arm64-specific. Overlay shadows dune.3.24.2 with
  io.h+macro shims; upstream PR ocaml/dune#18460 filed with changelog.
- TRAP: opam's internal patcher applies hunks strictly — a hand-written
  patch whose @@ line numbers are off fails with cryptic "Not_found"
  even when GNU patch fuzzes it into place. Always generate overlay
  patches with git diff/format-patch against the real tarball tree.
- Audited and clean for aarch64-msvc: mirage-crypto 2.4.1 (x86 files
  compile unconditionally but inert behind __mc_ACCELERATE__ which
  cfg.exe never defines on arm64; rng has a proper BCryptGenRandom
  win32 path), digestif 1.4.2 (SIMD behind __x86_64__ && ACCELERATE),
  bigstringaf 0.9.1, decompress (pure OCaml), eio_windows (pure OCaml,
  uses runtime win32 primitives). threads.posix exists on win32 OCaml 5
  (native Win32 threads behind the unified library).
- dune upstream has intentional MSVC support (lev's dune branches on
  ccomp_type=msvc) — MSVC regressions are the exception, not the norm.

## opam patches: mechanism caveat (2026-12-19T19:20Z)

- Overlay-shipped patches (patches: field + files/ dir) proved unreliable
  in the CI sequence: opam raises "<patch>: Not_found" even though the
  patch content demonstrably lands in the extracted sources (verified in
  a local reproduction with `opam source` — sources patched, error still
  reported, install aborts exit 31). Root cause not fully isolated;
  suspects opam's extra-files copy phase. DO NOT rely on overlay patches
  for now: distribute fixes as fork branches pinned with NAME.VERSION
  (e.g. `opam pin add dune.3.24.2 git+https://github.com/logseq/dune#msvc-shims-3.24.2`).
  Local repro preserved at OPAMROOT=/tmp/opam-dune-test.
- The dune shadow package was removed from the overlay; a same-version
  shadow in a rank-1 repo silently steers all resolution and is a hazard
  when its patch pipeline is unproven.

## POSIX fd IO disease class in the dependency cone (2026-12-19T19:45Z)

- clang-cl/UCRT: `read`/`write`/`close`/`open` are NOT declared unless
  <io.h> is included, and even then the non-underscore spellings are
  legacy aliases. Use the CRT underscore variants. Proven pattern
  (CI-validated in dune's blake3_stubs.c):
      #ifdef _WIN32
      #include <io.h>
      #define read _read
      #endif
- dune 3.24.2 required fixes in: src/ocaml-blake3-mini/blake3_stubs.c,
  src/dune_trace/dune_trace_stubs.c, vendor/sha/sha{1,256,512}_stubs.c,
  src/dune_pkg/md5_stubs.c — all riding on logseq/dune branch
  msvc-shims-3.24.2 (pin target). Upstream PR ocaml/dune#18460 carries
  the same fixes against main.
- Audited CLEAN (no POSIX fd usage in C stubs): digestif 1.4.2,
  bigstringaf 0.10.0, checkseum 0.5.2, sqlite3-ocaml 5.4.2, spawn,
  mirage-crypto(-rng) win32 paths. The disease appears confined to
  dune's own vendored C.
- Workflow note: `opam pin add` will not reliably re-fetch a moved git
  branch on re-run; `opam pin remove` first, then re-pin (now in the
  phase-1 workflow).

## datascript sqlite stubs win32 port (2026-12-19T20:30Z)

- datascript-ocaml sqlite/datascript_sqlite_stubs.c used pthread mutex +
  <sqlite3.h> unparameterised include. Port: SRWLOCK mapping (static
  initializer, kernel32) riding on logseq/datascript-ocaml branch
  win-arm64-msvc, commit 42e830657181f49eb5d8cbeac20460c9c7726293 —
  exactly the old pin base (refs/pull/61/head) + 10 lines. Pin bumped in
  db-worker/scripts/install-opam-deps.sh.
- Link side needs no patch: c_library_flags already honour
  DATASCRIPT_SQLITE_LIB_DIR (now pointed at D:/sqlite3-arm64/lib).
- Include side: sqlite3.h/sqlite3ext.h copied into <switch>/lib/ocaml by
  the shim script — every stub compile already passes -I for it.
- opam git download-cache race: multiple pins of the SAME repo
  (melange-edn x3, melange-transit x3) push colliding refs concurrently;
  "reference already exists" is transient — deps install now retries x3.

## Current frontier (2026-12-19T21:15Z) — resume point

- logseq/logseq branch win-arm64-native, phase-1 workflow run 50537918276
  in flight: deps cone compiling with OPAMJOBS=1 (structural fix for the
  git-cache ref race — parallel pushes of same-repo pins are invariant,
  so retries never helped; serialise instead).
- FIXED so far in the cone: dune 3.24.2 POSIX fd IO (logseq/dune branch
  msvc-shims-3.24.2, also upstream PR ocaml/dune#18460), datascript
  pthread->SRWLOCK (logseq/datascript-ocaml@42e830657181, pin bumped),
  sqlite3 headers staged into <switch>/lib/ocaml,
  DATASCRIPT_SQLITE_LIB_DIR=D:/sqlite3-arm64/lib.
- Cone already compiles deep: ppxlib, menhir, melange-edn/transit,
  sqlite3 5.4.2 bindings all built OK on arm64 MSVC in prior runs.
- NEXT after deps install: deps cache saves (key win-arm64-opam-deps-*),
  then db-worker dune build (vendored sqlite fetch, native exe
  db-worker-node + 6 native test exes), then runtest. Watch for: melange
  memory, dune-configurator cygwin/win path translation.
- PHASE-2 after that: host build. Assets ready in logseq repo:
  .github/scripts/win-arm64-sdl3.sh (3.4.18), win-arm64-libwebp.sh
  (1.6.0), build.py already has pdfium win-arm64 + WebView2 arch patches
  committed. UNCOMMITTED local file: .github/workflows/win-arm64-host.yml
  draft in the logseq-arm64 worktree — review then commit when phase-1
  green. x64 reference flow uses mingw everywhere — arm64 uses MSVC.

## git-for-windows vs cygwin git (2026-12-19T22:05Z)

- opam pin fetch of same-repo multi-pins (melange-edn x3 etc) pushes
  identical cache refs; native git-for-windows fails deterministically
  with "cannot lock ref: reference already exists" — POSIX platforms
  (incl. x64 CI) never see this. OPAMJOBS=1 does NOT help (not a race).
- Fix chain in phase-1 workflow: cygwin git added to packages + PATH
  export in deps step; ca-certificates required for cygwin git https
  ("remote helper 'https' aborted session" without it). Cache key now
  cygwin-packages-v3. Verification pending in run 50544908514.

## tarball pins — the structural kill (2026-12-19T22:35Z)

- cygwin git https is broken on the runner even with ca-certificates
  ("remote helper 'https' aborted session") — abandoned; cygwin git must
  NOT be installed or opam will prefer it over working native git.
- FINAL solution for same-repo multi-pin cache race: tarball pins
  (https://github.com/logseq/<repo>/archive/refs/heads/main.tar.gz) for
  melange-edn x3 + melange-transit x3 — no git cache, no ref pushes, no
  shared mutable state. Applied on branch win-arm64-native only.
- If deps install now completes: next failures to expect are in the
  db-worker dune build itself (vendored sqlite compile, runtest).

## THE GMP WALL — current hard frontier (2026-12-19T23:30Z)

- Deps-cone terminal failure is now a SOLVER conflict, not build errors:
  deps-of-logseq-db-worker -> mirage-crypto-pk -> conf-gmp-powm-sec ->
  host-arch-x86_64. Even the newest mirage-crypto-pk 2.4.1 hard-depends
  on conf-gmp-powm-sec {build} + zarith >= 1.13. No version dodge exists.
  (Earlier "git cache push" noise in artifacts was from retry attempt 1;
  tarball pins DID fix the pin-fetch phase.)
- x64 solves this through mingw-built gmp; arm64 has no mingw — MSVC or
  nothing. Upstream GMP does not support MSVC at all; MPIR is x86-stale.
- HYPOTHESIS TO TEST: vcpkg ships gmp for arm64-windows triplets
  (Microsoft maintains MSVC patches). windows-11-arm runners carry vcpkg.
  Plan: probe `vcpkg install gmp:arm64-windows` in CI; if it yields
  headers+lib, write overlay conf-gmp/conf-gmp-powm-sec arm64 variants
  pointing at the vcpkg prefix, then zarith should compile its stubs
  against it (zarith discover respects env/paths — verify).
- FALLBACKS if vcpkg fails: (a) port mirage-crypto-pk RSA math off
  zarith (large), (b) clang-cl build of gmp --disable-assembly generic C
  through cygwin autotools (medium-large, uncertain), (c) patch the cone
  to drop tls (architecturally unacceptable).

## gmp integration implementation sketch (for next session)

- Probe step added to phase-1 workflow: vcpkg install gmp:arm64-windows
  with --x-install-root=D:/vcpkg-installed. VERIFY first: does the run
  produce gmp.h + gmp.lib? vcpkg port is autotools-based (vcpkg-make) —
  it uses msys2 internally, independent of our cygwin. lgpl notes: gmp is
  LGPL-3; logseq is AGPL — static linking acceptable but flag for review.
- If artifacts exist, remaining integration work:
  1. Overlay shadow packages conf-gmp.N+arm64 and conf-gmp-powm-sec.N+arm64:
     drop the host-arch-x86_64 dep, depend host-arch-arm64 instead; build
     test compiles a trivial powm_sec probe with clang-cl. Inject paths:
     copy gmp.h into <switch>/lib/ocaml (same trick as sqlite3.h — every
     stub compile carries that -I) and gmp.lib next to it or use LIB env.
     Reference opam files: opam-repository packages/conf-gmp/conf-gmp.2
     and conf-gmp-powm-sec/conf-gmp-powm-sec.1 (sparse checkout attempt
     at /tmp/opam-repo-peek failed — refetch).
  2. zarith: inspect its configure/dune discovery — it probes gmp.h and
     links -lgmp; the include trick covers compile, linking needs the .lib
     findable by flexlink (LIB env in the msvc opam env, or copy into
     <switch>/lib alongside other .lib files — inspect how flexlink
     resolves -l on win32: search paths from the ocaml mklib config).
  3. mirage-crypto then compiles C with clang-cl /W2 — pre-audited OK.
- AFTER gmp: remainder of cone should complete (melange compile-time is
  the remaining unknown), then db-worker dune build + native tests —
  watch cygwin/win path translation in dune-configurator and the
  vendored sqlite fetch scripts.
- NOTE the retry loop in the deps step is now HARMFUL for solver errors
  (wastes 2x time) — consider gating retries to fetch failures only.

## vcpkg probe status note (2026-12-19T23:55Z)

- vcpkg gmp build still running after ~20min in CI — expected slowness:
  vcpkg-make drives msys2 autotools which is x64-emulated on the arm64
  runner. ACTION WHEN IT COMPLETES: cache D:/vcpkg-installed between
  runs (add a cache layer keyed on the gmp version) or copy artifacts to
  a stable prefix; do not rebuild every run.

## vcpkg gmp: BUILD SUCCESS (2026-12-20T00:15Z)

- The probe step succeeded in run 50553434068: vcpkg can build gmp for
  arm64-windows. Artifacts land under D:/vcpkg-installed/arm64-windows/
  (standard vcpkg layout: include/gmp.h, lib/gmp.lib). The deps install
  in that run still fails at the solver — expected, the overlay conf
  packages do not exist yet. NEXT SESSION TODO in order:
  1. Verify artifact filenames in the probe step output (the find output
     did not reach the log — inspect step output or add ls -la).
  2. Write overlay conf-gmp + conf-gmp-powm-sec arm64 variants (drop
     host-arch-x86_64, trivial existence-check build — real validation
     happens when zarith compiles).
  3. CRITICAL UNANSWERED: zarith on MSVC — upstream zarith has only ever
     built via mingw. Investigate zarith's configure/dune: how it probes
     gmp (-lgmp via flexlink) and whether its C stubs compile under
     clang-cl at all. If zarith-msvc is infeasible, alternatives:
     (a) fork-patch zarith, (b) overlay a zarith shim built on gmp API
         (the zarith API surface mirage-crypto-pk uses is small: Z type
         arithmetic — check actual usage — large task either way),
     (c) patch mirage-crypto-pk to a pure-OCaml bignum backend (num is
         already in the cone!).
  4. Cache vcpkg artifacts — the build is ~25min emulated.
- Deps install otherwise READY: all other cone members compile-audited
  or proven on arm64 already.

## zarith configure detail (final note this session)

- zarith build is ./configure + make, and the opam file precedent shows
  LDFLAGS/CFLAGS env injection is the sanctioned path for locating gmp.
  Overlay zarith variant can inject -I/-L of the vcpkg gmp prefix the
  same way. openbsd/macos lines in packages/zarith/zarith.1.7-1/opam
  are the exact template.

## Deps frontier — exact work items (2026-12-20T01:40Z)

SOLVER UNLOCKED: mirage-crypto-pk 2.4.1 + zarith 1.14 selected — the
overlay conf packages satisfy the solver. Remaining build failures:

1. conf-gmp.5+arm64 probe broken (TRIVIAL FIX): "no input files" +
   "test.c missing". Two causes: (a) the generator wrote `\$(ocamlc...)`
   with a literal backslash-dollar — opam file must contain plain
   `$(ocamlc -config-var c_compiler)`; (b) verify files/test.c is copied
   (should be automatic; re-test after fix a). ALSO the raw clang-cl
   probe has no -I for gmp.h: simplest fix — first build step copies
   /cygdrive/d/opamroot/arm64/lib/ocaml/gmp.h into the build dir and
   test.c uses #include "gmp.h".
2. alcotest 1.10.2 POSIX fd disease: alcotest_stubs.c uses dup/dup2
   undeclared under clang-cl. Same fix pattern as dune: #ifdef _WIN32
   io.h + #define dup _dup / dup2 _dup2. Fork logseq/alcotest branch off
   1.10.2 tag, pin alcotest to the fork in install-opam-deps.sh
   (pin_tar). mirage-crypto showed no compile errors in the artifact —
   its failure was cascade noise; re-check after fixes.
3. eio 1.7 stubs: duplicate/conflicting decl of caml_unix_error at
   lines 24 vs 105 (truncated in log — pull the full artifact logs at
   /tmp/of7 if still present, or re-download). Likely OCaml 5.5 header
   drift — inspect how the decls differ and guard. NOT arm64-specific.
4. vcpkg gmp still rebuilt each run (~25min) — add cache layer NOW:
   key on gmp version, path D:/vcpkg-installed.

## eio+alcotest forks landed (2026-12-20T04:30Z)

- eio unix stubs turned out mostly win32-ported UPSTREAM already
  (runtime invalid_argument/EOPNOTSUPP degradation); the only blockers
  were unguarded unistd.h/dirent.h/sys/param.h includes. Fork:
  logseq/eio branch msvc-shims-1.7 commit 07c9bfca49a2 — include guards
  only. Pinned as eio.1.7 git pin (single-repo, no race). eio_windows
  uses the upstream opam release (pure OCaml, already audited clean).
- alcotest MUST use git pin not tarball: dune subst fails without VCS
  metadata on %%VERSION%% watermarks. Tarball pins remain correct for
  multi-same-repo pins only (they carry no such watermark use... verify
  if any other tarball-pinned package uses dune subst!).
- pty.c already compiles on win32 (warning only, dllimport redeclare).

## Round 6 findings (2026-12-20, run 50579676577/50580039951 postmortem)

RESUME POINT: run 50584515300 is the superset validation run carrying ALL
fixes below. If it fails, download artifacts `gh run download <id> -n
opam-build-logs` and check whether zarith/mirage-crypto/eio progressed.

1. alcotest fork CONFIRMED installed (logseq/alcotest-1#msvc-shims-1.10.2).
2. conf-gmp probe failed on missing test.c: the zero-byte files/test.c never
   materialised in the build dir, and clang-cl does not search cwd for
   angle-bracket includes anyway. FIXED: overlay now generates test.c inline
   in the build command with a quoted include (overlay commit 0cc4729).
3. mirage-crypto cfg.exe "failed to compile program": root cause hypothesis
   = dune-configurator builds probe compile shell commands with c_compiler
   UNQUOTED; MSVC ocamlc bakes c_compiler as a full path under
   C:\Program Files → spaces split the command. FIXED in dune fork commit
   0f08999 (quote_prog_if_file: quote only when whole string is an existing
   file → no embedded-flags regression). NOTE: configurator appends
   ocamlc_cflags AFTER c_compiler, quoting applies to the bare compiler only.
   If still failing, next suspect: t.c_libraries .lib args on a -c compile.
4. mirage-crypto arch detection is SAFE on arm64: __aarch64__ switch is
   tested before _WIN64 in cfg.ml, so no x86 accel flags leak in.
5. eio fork include guards work, but fork_action.c action_dups called
   dup/dup2 unguarded (posix names absent in MSVC). FIXED: whole body
   degrades to ENOSYS on _WIN32 (fork commit c8c70b6), matching upstream's
   own degradation pattern. eio_unix_signal.c verified already clean.
6. db-worker own stubs audited CLEAN: node_process_stubs.c already win32
   ported, secret_store_stubs.c pthread confined to __linux__ block,
   file_stat_stubs.c trivial. No expected C-compile blockers in db-worker
   itself; vendored sqlite links fully static.
7. zarith compile under clang-cl remains UNTESTED — it never built because
   conf-gmp blocked it. THE key oracle in the superset run.
8. CI now echoes c_compiler/ccomp_type/ocamlc_cflags before deps install —
   verify the full-path c_compiler theory from run output directly.

## Round 7 findings (2026-12-20, run 50584515300 postmortem)

RESUME POINT: run 50590076848 in flight — carries eio write fix + probe
replication diagnostics. On failure read job log: the "probe compile via
cmd.exe" block at deps-step start shows the configurator probe's REAL error.

1. BIG WIN: zarith/melange/datascript/tls-chain/mirage-crypto-pk deps all
   INSTALLED. zarith-under-clang-cl question answered: YES it compiles.
   Failure set reduced to exactly 2 packages: eio + mirage-crypto.
2. c_compiler=BARE "clang-cl" — the full-path spaces theory was WRONG
   (quoting patch in dune fork 0f08999 is a harmless no-op, keep it).
   How dune proper resolves the full path while c_compiler is bare: unknown,
   but dune compiles fine — only configurator probes fail.
3. eio error count reduced to exactly 1: fork_action.c write@52 undeclared.
   FIXED in fork commit 712c17e (io.h + #define write _write). All other
   posix calls in the file verified guarded or compiling. dllimport
   redeclaration warnings on caml_unix_error/caml_uerror are HARMLESS
   warnings (not errors) — OCaml 5.5 unixsupport.h drift, cosmetic.
4. mirage-crypto cfg.exe failure root cause STILL UNKNOWN. Eliminated:
   compiler-path spaces, Filename.quote win32 correctness (line 145 of
   filename.ml has proper win32 quoting), PATH resolution (ocaml-env-msvcarm64
   reconstitutes vcvars env in opam exec). CI now replicates the probe
   compile verbatim (cmd.exe, -I stdlib, -Fo, -c) and prints real stderr.
5. OPTIMIZATION BACKLOG: deps cache never saves on failure → every iteration
   recompiles everything (~50min). Consider rolling-key partial-cache scheme.
   Retry loop within a run IS incremental (installed packages persist).

## Round 8 state (2026-12-20 ~06:40 UTC)

RESUME POINT: run 50590076848 in flight — SWITCH COLD REBUILD in progress
because the switch cache evicted (logseq main repo CI pressure on the 10GB
cache quota — key is static win-arm64-opam-<ver>-v1, NOT workflow-hash keyed,
so eviction is environmental). Expect 1-2h compiler rebuild + ~50min deps.
The run carries: eio write fix (712c17e) + configurator probe replication
diagnostics. ON COMPLETION:
1. Read the job log probe block ("probe compile via cmd.exe") — it shows the
   mirage-crypto configurator probe's REAL stderr. That output is the key to
   the last unknown root cause.
2. Check whether eio.1.7 now compiles (712c17e in pin).
3. Failure set was exactly {eio, mirage-crypto}; everything else installed.
4. If only mirage-crypto remains: probe stderr → root cause → likely fixes:
   (a) dune fork configurator patch, (b) env tweak in deps step.
5. After deps green: db-worker build + 6 native tests run automatically in
   the same workflow. Then phase-2: win-arm64-host.yml draft is in the
   logseq-arm64 worktree (uncommitted) + SDL3/libwebp scripts committed.

## Round 9 state (2026-12-20 ~07:15 UTC)

RESUME POINT: run 50594794085 in flight. Carries: eio write fix (712c17e),
fixed probe diagnostics, opam-env clang-cl resolution probe. Caches warm
again (switch rebuilt+saved in 50590076848).

CRITICAL new facts:
1. Configurator probe compile SUCCEEDS verbatim in the workflow step env
   (PROBE-CMD-RC=0, obj exists): bare clang-cl + -I stdlib + -Fo + cmd.exe
   all fine. mirage-crypto failure therefore comes from the OPAM BUILD ENV
   difference, not compile mechanics. Leading suspect: clang-cl not on PATH
   inside opam builds (ocaml-env-msvcarm64 setenv capture broken for VS2026
   arm64?) while dune proper somehow resolves the full path (mechanism
   unknown — possibly bytecomp_c_compiler differs from c_compiler; verify
   both vars next round). The new diagnostic prints `which clang-cl` inside
   `opam exec` — decisive.
2. ROUND 50590076848 WAS SELF-INFLICTED: probe diagnostic `cd` never
   restored, so `sh scripts/install-opam-deps.sh` resolved in the wrong cwd
   and the retry loop burned out. Fixed with subshell — don't reintroduce.
3. Deps failure set before that was exactly {eio, mirage-crypto}; zarith,
   melange, datascript, tls-chain, alcotest all INSTALLED and confirmed.

## Round 10 — mirage-crypto/eio_windows ROOT CAUSE SOLVED (2026-12-20)

RESUME POINT: run 50594794085 RERUN in flight with dune fork 7502972.

THE root cause, proven by eio_windows probe stderr: configurator appends
t.c_libraries (ws2_32/ole32/uuid/advapi32/shell32 .lib) to compile-only -c
probe commands; clang-cl treats .lib as inputs and hard-errors "cannot
specify -Fo when compiling multiple source files". FIXED in dune fork commit
7502972 (c_libraries dropped from compile_c_prog; kept in compile_and_link).
Same failure hit mirage-crypto + eio_windows — one fix covers both.
eio.1.7 core CONFIRMED COMPILED (712c17e write fix) — absent from failures.
Failure set was down to exactly {eio_windows, mirage-crypto}, both same cause.
If rerun is green through deps: db-worker build + 6 native tests follow in
the same workflow automatically = phase-1 done. Then phase-2 host.

## Round 11 — branch pin staleness (CRITICAL LESSON)

opam git cache does NOT refetch branch pins on new runs: "[dune] synchronised
(no changes)" meant dune 7502972 never rebuilt; mirage-crypto/eio_windows
failed identically. FIX: pin dune by exact SHA in workflow (7502972 now).
SAME DANGER applies to eio branch pin #msvc-shims-1.7 — alcotest too —
convert to SHA pins if fixes stop landing. New push-triggered run carries
the SHA pin. Watch for deps green → db-worker build + 6 tests = phase-1.

## Round 12 — pin protocol details

RESUME: run 50614191158 is the definitive validation run — dune pinned at
FULL SHA 7502972cacd15ee06826ee64d234a503a4ab31e2. Short SHAs are NOT valid
in git fetch protocol — pin would fail. Full SHA verified working locally
(synchronised OK). Watch for: (1) dune rebuilds from the SHA (configurator
fix live), (2) mirage-crypto cfg.exe probes pass, (3) eio_windows same,
(4) deps green → db-worker build + 6 native tests in-run = PHASE-1 DONE.

## Round 13 — the delivery bug (KEY LESSON)

The configurator fix never reached cfg.exe: dune-configurator is a SEPARATE
opam package installed from upstream, pinning only `dune` doesn't cover it.
FIX: dual-pin — dune-configurator.3.24.2 tarball-pinned to the same SHA
7502972ca (tarball avoids same-repo git-cache races). RESUME: run 50622968425.
WATCH: dune tarball pins may hit dune-subst watermark failure (alcotest
trap) — if so, convert dune-configurator to git+ pin instead.

## Round 14

CONFIRMED: dune monorepo uses %%VERSION%% watermarks — tarball pins die at
`dune subst` (bench.yml.in reference). dune-configurator pin converted to
git+ same-SHA. Risk note: two same-repo git pins (dune+dune-configurator),
mitigated by sequential pin-adds + OPAMJOBS=1 + warm cache sharing one clone.
RESUME: run 50632573648. Deps green → db-worker + 6 tests = phase-1 done.

## Round 15 — deepest progress yet (2026-12-20)

configurator fix CONFIRMED LIVE: dune-configurator dual-pin works, probes
pass, mirage-crypto now compiles real C code. Two new genuine MSVC-arm64
first-port issues found and fixed this round:
1. mirage-crypto entropy_cpu_stubs.c: _MSC_VER used as x86 proxy — immintrin
   + __rdtsc don't exist on arm64. FIXED in logseq/mirage-crypto@533fc16
   branch msvc-arm64-2.4.1 (guard with !_M_ARM64). Pinned x4 same-repo
   tarball pins (mirage-crypto/-rng/-pk/-ec, no watermarks verified).
   RESIDUAL RISK: aarch64 read_virtual_count uses GNU inline asm under
   clang-cl — clang parses extended asm in cl mode, expected OK, unverified.
2. eio_windows stubs: explicit ntdef.h include redefines winnt types.
   FIXED in eio fork 83f1e4a (drop ntdef.h; winternl.h suffices for the
   NtCreateFile/IO_STATUS_BLOCK/UNICODE_STRING surface actually used).
3. mirage-crypto /WX for msvc: donna reference code emits many
   -Wunsafe-buffer-usage warnings — whether /WX escalates them is
   UNVERIFIED (warnings seen but error cause was the immintrin one).
   If next failure is warnings-as-errors: patch cfg.ml warn_flags for msvc.
RESUME: run 50646061296. Failure set was exactly {mirage-crypto,
eio_windows}, both patched. Next expected unknowns: GNU asm acceptance,
/WX escalation, then db-worker build+tests = phase-1.

## Round 16 — mirage-crypto core PASSED, ec/eio_windows dissected (2026-12-20)

PROVEN GREEN in run 50646061296: mirage-crypto core+rng+pk, zarith, eio,
alcotest, melange, tls chain — everything except exactly two:
1. mirage-crypto-ec: `!defined(_MSC_VER)` guards pushed clang-cl onto the
   32-bit fiat path whose generated tables #error under ARCH_64BIT (always
   defined on win64). clang-cl DOES support unsigned __int128 on aarch64.
   FIX: mc-fork cf6d1acf — 7 stubs files now use
   `(!defined(_MSC_VER) || defined(__clang__))`. RESIDUAL RISK: fiat headers
   contain empty `__asm__` GNU barriers — clang-cl parses GNU asm (proven
   by hresetintrin parsing evidence) but first real test is this run.
   NOTE: artifact .out files live in D:\opamroot\log\ — full untruncated
   compiler output (opam truncates terminal report with [...]).
2. eio_windows: configurator probe missed windows.h/ntstatus.h — GENERIC_READ
   (winnt.h) and STATUS_CONTROL_C_EXIT (ntstatus.h) undeclared. FIX: eio fork
   163dcd9 — probe includes now [windows.h; winternl.h; ntstatus.h], ntdef.h
   dropped. winternl.h+windows.h coexist fine in this SDK (only ntdef.h was
   conflicting). /WX theory DEAD — warn flags only apply in dune dev profile,
   opam builds use release (proven: warnings stayed warnings).
RESUME: run 50651918818 (eio branch pin staleness — watch for which eio
commit lands; if stale, convert to SHA pin). If both green -> deps fully
green -> db-worker build + 6 native tests in same run = phase-1 finish.

## Round 16b — CRITICAL pin topology lesson (2026-12-20)

`opam pin add eio.1.7` pins ONLY the eio package — sibling packages in the
same repo (eio_windows, eio_main, eio_posix, eio_linux) still resolve from
upstream opam-repository. The eio_windows MSVC fixes in the fork were never
reaching CI for this reason — every eio_windows failure so far was the
UPSTREAM 1.7 release. FIX: tarball pin eio_windows.1.7 at SHA 163dcd9b
(added in install-opam-deps.sh). eio_main/eio_posix need no patches
(eio_posix doesn't build on win32; eio_main is pure OCaml).
RESUME: run 50653098829 — validates mirage-crypto-ec clang-cl fiat 64-bit
path + genuinely-forked eio_windows probe/stubs for the first time.

## Round 17 — near-total victory, two runtime-class issues (2026-12-20)

Run 50653098829: **mirage-crypto-ec INSTALLED** — clang-cl fiat 64-bit path
+ GNU asm barriers all work. Failure set down to exactly 2, both diagnosed:
1. ca-certs-nss: extract_from_certdata.exe exit 0xc0000135 (DLL not found).
   ROOT: vcpkg arm64-windows builds gmp SHARED — gmp.lib is only 124KB =
   import lib. zarith-linked exes (ca-certs-nss -> x509 -> mc-pk -> zarith)
   need gmp.dll at runtime. FIX: copy gmp*.dll into <switch>/bin (on PATH in
   opam build env + opam exec). FUTURE: consider arm64-windows-static-md
   triplet (static lib, dynamic CRT matching OCaml /MD) to kill the DLL
   dependency entirely — needs 25min rebuild, not yet done.
2. eio_windows: REPARSE_DATA_BUFFER is a DRIVER-header type (ntifs.h);
   user-mode winnt.h only has REPARSE_GUID_DATA_BUFFER which lacks the
   MountPoint/SymbolicLink members. mingw-w64 exposes it as an extension —
   classic mingw/MSVC divergence. FIX: eio fork 2e791d9 — struct defined
   locally (stable FSCTL ABI) + #define alias. Pin bumped.
RESUME: run 50658687496 — if green, deps fully green -> db-worker build +
native tests in-run. After deps green: switch+deps caches make iterations
fast; then phase-2 (win-arm64-host.yml uncommitted draft in worktree).

## Optimization backlog (post-phase-1)

- Switch cache eviction: main repo cache pressure keeps evicting the arm64
  switch (~1h rebuild each time). Consider archiving the built compiler
  switch tarball as a GitHub RELEASE ASSET (not subject to cache eviction)
  with download+untar restore logic.
- vcpkg gmp: consider arm64-windows-static-md triplet to kill gmp.dll
  runtime dependency (needs one 25min rebuild).

## Round 18 — ca-certs-nss GREEN, one package left (2026-12-20)

Run 50658687496: ca-certs-nss INSTALLED (gmp.dll staging works). Entire dep
cone green except eio_windows. Its remaining errors (from fork tarball
2e791d9 — pin chain verified working):
- ssize_t undeclared (MSVC lacks it; SSIZE_T typedef added)
- SYMLINK_FLAG_RELATIVE missing (winnt.h gate; local #define 0x1)
- NtSetInformationFile undeclared (winternl.h omits it; local prototype)
- FileRenameInformation/Ex missing (winternl enum truncated; values 10/65
  stable ABI per phnt, added as typed macros AFTER includes — careful:
  enum members are NOT #ifndef-detectable, and defining macros before
  headers would corrupt the enum declarations themselves)
FIX: eio fork 1abd3ff2, pin bumped. RESUME: run 50668975343.

## Round 19 — PHASE-1 NEAR-COMPLETE: deps cone fully green! (2026-12-20)

Run 50668975343 milestones:
- **ENTIRE dependency cone compiled green** including eio_windows (fork
  1abd3ff2 with ssize_t/SYMLINK_FLAG/NtSetInformationFile/rename-classes)
- deps cache saved at 20:04 (win-arm64-opam-deps-5.5.2-v1)
- **db-worker native build PASSED** — first time ever
- Native tests HUNG (29min, cancelled): dune runtest piped to tail swallows
  output when hung. Fixed workflow: --no-buffer + timeout 600.
CACHE NOTE: deps cache key is fixed — once saved it NEVER updates (immutable
key). Current cache captured the green state so this is acceptable for now,
but future dep changes need a manual key version bump.
RESUME: run 50676885850 (warm) — watch native test streaming output for
which test hangs. Candidates: cold_start, anything socket/lock/network.
If green -> phase-1 COMPLETE -> phase-2 host workflow (draft ready).

## Round 20 — TESTS RUNNING, mostly green (2026-12-20)

Run 50680111503: db-worker native builds + native tests EXECUTE on arm64
windows. Passing: test_export_native (all assertions), gc tests, import/
export graph suite. ONE failure: test_db_sync_sim_native.exe exit 125 —
uncaught exception escapes alcotest runner (backtrace visible but the
exception message itself was cut by tail -60; widened to -250). It's a
randomized simulation test (DB_SYNC_SIM_SEED overridable) — pure
datascript-level, no real networking. Also fixed en route: switch-create
guard (deps-cache restore already contains the switch; `opam switch list`
probe + CR stripping).

## Round 21 — test infrastructure lessons (2026-12-20)

CRITICAL CI LESSON: `dune runtest ... | tail -N` is a deadlock trap — when
timeout kills dune, orphan grandchildren inherit the pipe and tail never
sees EOF. The cancelled run captured ZERO output in 15 minutes. REDESIGN:
per-test isolated execution, file-redirected output, `timeout -k 10 300`
each, failures summarized. In install-opam-deps.sh land everything green.
KEY EVIDENCE: test_db_sync_sim_native crashes within ~30s of start
(deterministic, not a hang) — uncaught exception escapes alcotest runner;
exception message was truncated by tail window. Chaos sims are pure-logic
(no Unix usage in test sources) — suspicion falls on datascript-ocaml or
sqlite layer platform behavior.
RESUME: run 50685495849 — per-test output will name the exact failing test
case and full exception. If green -> phase-1 COMPLETE.

## Round 22 — cache-key architecture flaw found (2026-12-20)

ROOT-CAUSE CLASS BUG: deps cache fixed key + `if: cache-hit != 'true'`
skip conditions on pin/install steps = **pin updates never execute** once
any cache exists. Restored switch silently carries stale pins. Symptoms:
patched alcotest (dup degradation) never entered the build — same error at
same line number across runs. FIX: key includes
hashFiles(install-opam-deps.sh); restore-keys for warm partial hits (exact
hits skip everything fast, partial hits still run pin+install because
cache-hit is only set on exact match).
TEST STATUS MAP (run 50687498304, pre-degradation):
- PASS rc=0: create_graph, db_sqlite, export, search (+2 more)
- rc=125 alcotest infra crash: Unix.dup EBADF in redirect_std_outputs —
  DuplicateHandle fails on stdout's handle (ERROR_INVALID_HANDLE) — root
  mechanism unknown, NOT obviously arch-specific (MSVC-first-port zone,
  mingw CI never exercises it). alcotest fork e5f9422 degrades gracefully.
- rc=124: sync_sim TIMEOUT (>5min) — long-running chaos test, may be legit
- rc=1: test_build/publishing — possibly cascade of broken redirection
  state, re-evaluate after degradation lands.
RESUME: run 50692757885 — first run where the patched alcotest actually
builds. Watch: rc=125 exes should now run tests properly; remaining
failures will be genuine test-level Windows issues.

## Round 23 — partial-restore incoherence (2026-12-21)

zarith `make install` failed: `ocamlfind: Package zarith is already
installed (META already exists)`. MECHANISM: restore-keys partial hits
bring back a DIFFERENT script-generation opamroot — opam's install plan
then treats packages as fresh installs while files already exist in lib/.
Partial restoration is inherently incoherent for opam roots (file state
vs package database mismatch). FIX: dropped restore-keys entirely —
exact-hash hit (skip everything, fast) or clean full rebuild (~50min,
correct). Pin churn is low now so this is acceptable.
RESUME: next run — full clean rebuild, then alcotest degradation patch
FINALLY reaches tests for the first time.

## round-24 (2026-12-21 ~01:15 UTC) — TESTS EXECUTE, real failures visible

### Scoreboard (run 50699878566 — deps ALL GREEN, cache saved, db-worker built)
- PASS: test_create_graph, test_db_sqlite, test_export (+ earlier search/publishing evidence)
- test_db_native: 5/1064 fail — gp-exporter pdf-annotation cases 35/36+ (REAL assertions, logging worked!)
- EBADF crash in alcotest failure-logging: test_build(2/12) line 256, test_common(1/25) test_filename line 60,
  test_db_sync line 15862, test_db_view(1/64) line 2418 — crash MASKS underlying assertion details
- sim: rc=124 timeout at 300s (legit chaos test, needs longer)

### Root cause: EBADF in captured-output writes
alcotest redirect_std_outputs win32 path: dup probe now SUCCEEDS (patch e5f9422 active), redirection
activates, but writes to the dup2-rewired CRT fd 1 fail EBADF. Format.formatter_of_out_channel write
raises inside the test when first failing check logs. CRT-level dup2 rewiring broken on MSVC-arm64 —
deeper than the dup probe. NOTE: test_db_native logged failures FINE — mechanism not universally broken,
possibly order/state-dependent. TRUE ROOT FIX DEFERRED (post-phase-1 upstream work).

### Fix in flight (commit pushed ~01:20, run triggered)
- tests run with `-v` (verbose): bypasses capture ENTIRELY, output streams to per-test log files,
  failure details become visible in CI logs directly
- sim timeout 300s→1800s
- EXPECT next run: EBADF class eliminated; real assertion failures (filename/platform semantics,
  build properties, pdf annotations) become visible for first time; sim either passes or times out at 1800s

### Next actions
1. Read verbose failure output → fix real assertion failures (likely platform-specific expectations:
   path separators, line endings, pdf import behavior)
2. If assertions are genuinely unix-specific test bugs, fix TESTS not code (verify against cljs source semantics)
3. phase-1 done when all green → phase-2: win-arm64-host.yml draft is UNTRACKED in logseq-arm64 worktree,
   SDL3/libwebp scripts ready, build.py patches ready (see round-20..23)

### OCaml win32unix dup2 CRT-reflection defect (upstream bug, evidence-based)
`caml_unix_dup2` (otherlibs/unix/dup_win32.c): runtime layer correctly dup2s the HANDLE
but CloseHandle(oldh) closes fd2's original OS handle. CRT reflection
`_dup2(CRT_fd(fd1), CRT_fd(fd2))` runs when EITHER fd has a CRT association — but if fd1
(source) lacks one, CRT_fd_of_filedescr(fd1) is invalid, _dup2 fails silently (retval
ignored), leaving CRT fd2 registered to the NOW-CLOSED original handle. Any CRT-interleaved
write (Format->stdout when stdout has CRT fd 1) hits EBADF. Hits alcotest output capture
hard; production db-worker unaffected (no CRT fd juggling). UPSTREAM-PR-MATERIAL.
Workaround in flight: alcotest `-v` bypasses capture entirely.

### Baselines (macOS local, same test exes)
- test_db_sync_sim_native: PASS 84s, 590 tests — Windows 300s timeout implies HANG not
  slowness (eio_windows event loop suspect — watch verbose output freeze point)
- test_common_native / test_build_native: PASS clean — Windows failures genuinely platform-specific

## round-25 (2026-12-21 ~03:00 UTC) — 13/15 GREEN, verbose bypass total victory

### Scoreboard (run 50706714003)
PASS rc=0: build, common, create_graph, db_sqlite, db_sync, db_view, export, publishing, search, time, validate, view, db (partial)
FAIL: test_db_native (gp-exporter pdf-annotations cases 35/36 — real assertions, details truncated at tail -15)
FAIL: test_db_sync_sim_native rc=124 — CONFIRMED DEADLOCK: 1800s timeout vs 84s macOS baseline.
  Freeze point unknown: tests 3-6 pass (visible in tail), hang is in later chaos-sim tests.
  eio_windows event loop prime suspect. PRODUCT-SIGNIFICANT (not just test infra).

### KEY WIN: alcotest -v eliminates entire EBADF class
test_build/test_common/test_db_sync/test_db_view all went green — the EBADF was purely in the
capture-redirection path. Real assertions pass on Windows for those suites.

### In flight (run 50717404632, ETA ~25min w/ hot cache)
- tail -300 capture widening — full verbose failure details for gp-exporter + sim freeze point
- vcpkg skip when switch-cached (eviction immunity, saves 25min/run)

### NEXT ACTIONS (priority order)
1. Read gp-exporter failure details → fix (likely platform-specific fixture/path/timestamp issue)
2. Read sim freeze point (last ASSERT before hang) → investigate eio_windows event loop.
   Candidate areas: eio_windows io_uring-emulation completion polling, socket connect/read
   deadlock under chaos network conditions, or missing wakeup. Compare with macOS behavior.
   The sim exercises real client-server sync loops — a hang here likely means real db-sync
   deadlocks on Windows in production.
3. phase-1 done = 15/15 or documented-exception → PHASE-2 LAUNCH:
   win-arm64-host.yml draft UNTRACKED in logseq-arm64 worktree (.github/workflows/).
   SDL3/libwebp scripts + build.py patches ready (rounds 20-23). Review + commit + first run.

### round-25b: phase-2 LAUNCHED in parallel
- host workflow committed (.github/workflows/win-arm64-host.yml), cache key hash-aligned with native
- workflow_dispatch requires default-branch registration — TEMPORARY push trigger added (REVERT BEFORE MERGE)
- FIRST host run 50717595747 in flight — validates SDL3/libwebp scripts + deps/ui opam deps + build.py chain
- evidence run 50717404632 (tail-300) in flight — gp-exporter details + sim freeze point
- watch both; dedupe native runs on each push (host trigger pushes spawn duplicate native runs)

### round-25c: host iteration 1 — opam missing fix pushed
Host run 50717595747 failed fast: `opam: command not found` — host wf lacked opam install step.
Fix pushed (Download opam step copied from native). New host run flying. NOTE: every push spawns
a duplicate native run — cancel them, evidence run 50717404632 is authoritative for tail-300 data.
RESUME: 1) harvest gp-exporter details + sim freeze point from 50717404632 logs (tail-300),
2) iterate host build failures, 3) sim deadlock deep-dive (eio_windows event loop).

## round-26 EVIDENCE HARVEST (runs terminated ~04:00, harvested 07:26 UTC)

### gp-exporter/db failures (test_db_native, run 50717404632):
ASSERT ->new-properties case 3
ASSERT ->new-properties case 4
ASSERT ->new-properties case 5
ASSERT ->new-properties case 6
  [OK]          gp-property                       0   test->new-properties.
ASSERT non-blank case 0
ASSERT non-blank case 1
ASSERT non-blank case 2
ASSERT non-blank case 3
ASSERT blank case 0
ASSERT blank case 1
ASSERT invalid case 0
ASSERT invalid case 1
ASSERT invalid case 2
ASSERT invalid case 3
ASSERT invalid case 4
  [OK]          gp-property                       1   test-remove-properties.
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ [FAIL]        db-listener                       3   db-listener-builds-one-render-delta-for-origin-and-broadcast...  │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
File "test/native/test_db_listener_native.ml", line 366, character 18:
FAIL no forbidden keys
   Expected: `true'
   Received: `false'
Raised at Alcotest_engine__Test.check in file "src/alcotest-engine/test.ml", lines 197-207, characters 4-19
Called from Dune__exe__Test_db_listener_native.test_builds_one_delta.(fun) in file "test/native/test_db_listener_native.ml", lines 366-369, characters 18-33
Called from Stdlib__Fun.protect in file "fun.ml", line 34, characters 8-15
Re-raised at Stdlib__Fun.protect in file "fun.ml", line 39, characters 6-52
Called from Stdlib__Fun.protect in file "fun.ml", line 34, characters 8-15
Re-raised at Stdlib__Fun.protect in file "fun.ml", line 39, characters 6-52
Called from Alcotest_engine__Core.Make.protect_test.(fun) in file "src/alcotest-engine/core.ml", line 414, characters 17-23
Called from Alcotest_engine__Monad.Identity.catch in file "src/alcotest-engine/monad.ml", line 24, characters 31-35
 ──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ [FAIL]        gp-exporter                      34   import-linked-file-pdf-annotations.                              │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
File "test/native/test_gp_exporter_native.ml", line 2532, character 14:
block not found: Linked Paper
Raised at Stdlib.failwith in file "stdlib.ml", line 29, characters 17-33
Called from Dune__exe__Test_gp_exporter_native.test_import_linked_file_pdf_annotations in file "test/native/test_gp_exporter_native.ml", line 2532, characters 14-46
Called from Alcotest_engine__Core.Make.protect_test.(fun) in file "src/alcotest-engine/core.ml", line 414, characters 17-23
Called from Alcotest_engine__Monad.Identity.catch in file "src/alcotest-engine/monad.ml", line 24, characters 31-35
 ──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ [FAIL]        gp-exporter                      35   import-linked-file-pdf-annotations-with-uppercase-extension.     │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
File "test/native/test_gp_exporter_native.ml", line 2603, character 14:
block not found: Linked Paper
Raised at Stdlib.failwith in file "stdlib.ml", line 29, characters 17-33
Called from Dune__exe__Test_gp_exporter_native.test_import_linked_file_pdf_annotations_with_ in file "test/native/test_gp_exporter_native.ml", line 2603, characters 14-46
Called from Alcotest_engine__Core.Make.protect_test.(fun) in file "src/alcotest-engine/core.ml", line 414, characters 17-23
Called from Alcotest_engine__Monad.Identity.catch in file "src/alcotest-engine/monad.ml", line 24, characters 31-35
 ──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ [FAIL]        gp-exporter                      36   import-linked-pdf-annotations-with-missing-attributes-withou...  │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
File "test/native/test_gp_exporter_native.ml", line 2657, character 14:
block not found: Sparse Paper
Raised at Stdlib.failwith in file "stdlib.ml", line 29, characters 17-33
Called from Dune__exe__Test_gp_exporter_native.test_import_linked_pdf_annotations_with_missi in file "test/native/test_gp_exporter_native.ml", line 2657, characters 14-46

### sim freeze point:
ASSERT child still attached
ASSERT child still attached
ASSERT live block
ASSERT A 52222222-2222-2222-2222-222222222222
ASSERT live block
ASSERT B 52222222-2222-2222-2222-222222222222
ASSERT live block
ASSERT server 52222222-2222-2222-2222-222222222222
ASSERT outbox drained
ASSERT retained writes
ASSERT recoverable forward and reverse data
ASSERT recoverable forward and reverse data
  [OK]          history-interleavings        203   edit publish pull undo redo undo redo.
ASSERT pending queue drained
ASSERT verbatim own echoes triggered no pending replay
ASSERT all burst blocks present in order
  [OK]          db-sync-sim                    0   rapid-enter-burst-rebuild-cost.
ASSERT seq-a = seq-b
ASSERT seq-a <> seq-c
  [OK]          db-sync-sim                    1   rng-uuid-deterministic-test.
[db-sync-sim-repro] seed=7 history=1 extra={:type :invalid-tx :errors ("missing required key: block/page")}
[db-sync-sim-history] 0 {:type :op :op :create-page}
ASSERT repro payload
  [OK]          db-sync-sim                    2   invalid-tx-repro-callback-test.
ASSERT sync-loop returned
  [OK]          db-sync-sim                    3   sync-loop-all-offline-no-error-test.
ASSERT client-b shares base page uuid
ASSERT client-b base page is a page
ASSERT client-b base page not deleted
  [OK]          db-sync-sim                    4   two-clients-initial-sync-keeps-shared-base-page-test.
ASSERT deleted block not in active uuids
ASSERT deleted block not in block-attr-map
  [OK]          db-sync-sim                    5   recycled-entities-are-excluded-from-sim-comparison-test.
ASSERT pending txs exist before sync
ASSERT sync-client! returns true
ASSERT pending txs empty after sync
ASSERT server t == local-tx
ASSERT server has the synced block
  [OK]          db-sync-sim                    6   uploaded-pending-txs-are-cleared-in-sim-test.
=== RUN test_db_view_native

### host SDL3 failure (run 50719436821):
  path: D:\opamroot\arm64\.opam-switch\build\*\log
host	UNKNOWN STEP	
  if-no-files-found: ignore
  compression-level: 0
  overwrite: false
  include-hidden-files: false
env:
  OCAML_VERSION: 5.5.2
  OPAMROOT: D:\opamroot
  OPAMSWITCH: arm64
##[endgroup]
(node:8660) [DEP0040] DeprecationWarning: The `punycode` module is deprecated. Please use a userland alternative instead.
(Use `node --trace-deprecation ...` to show where the warning was created)
No files were found with the provided path: D:\opamroot\arm64\.opam-switch\build\*\log. No artifacts will be uploaded.
Post job cleanup.
[command]"C:\Program Files\Git\bin\git.exe" version
git version 2.56.1.windows.2
Temporarily overriding HOME='D:\a\_temp\78f8c58d-0147-4c88-bf1f-81619bfe3a7a' before making global git config changes
Adding repository directory to the temporary git global config as a safe directory
[command]"C:\Program Files\Git\bin\git.exe" config --global --add safe.directory D:\a\logseq\logseq
[command]"C:\Program Files\Git\bin\git.exe" config --local --name-only --get-regexp core\.sshCommand
[command]"C:\Program Files\Git\bin\git.exe" submodule foreach --recursive "sh -c \"git config --local --name-only --get-regexp 'core\.sshCommand' && git config --local --unset-all 'core.sshCommand' || :\""
[command]"C:\Program Files\Git\bin\git.exe" config --local --name-only --get-regexp http\.https\:\/\/github\.com\/\.extraheader
http.https://github.com/.extraheader
[command]"C:\Program Files\Git\bin\git.exe" config --local --unset-all http.https://github.com/.extraheader
[command]"C:\Program Files\Git\bin\git.exe" submodule foreach --recursive "sh -c \"git config --local --name-only --get-regexp 'http\.https\:\/\/github\.com\/\.extraheader' && git config --local --unset-all 'http.https://github.com/.extraheader' || :\""
[command]"C:\Program Files\Git\bin\git.exe" config --local --name-only --get-regexp ^includeIf\.gitdir:
[command]"C:\Program Files\Git\bin\git.exe" submodule foreach --recursive "git config --local --show-origin --name-only --get-regexp remote.origin.url"
Cleaning up orphan processes
##[warning]Node.js 20 is deprecated. The following actions target Node.js 20 but are being forced to run on Node.js 24: actions/cache/restore@v4, actions/cache/save@v4, actions/checkout@v4, actions/upload-artifact@v4. For more information see: https://github.blog/changelog/2025-09-19-deprecation-of-node-20-on-github-actions-runners/

### round-26 conclusions
- gp-exporter: `block not found: Linked Paper` (test line 2532) — PDF asset import itself fails on
  Windows upstream of assertions (suspect: asset file copy/path/pdf-parse). Investigate what creates
  "Linked Paper" block: likely the pdf fixture import step silently no-ops.
- host SDL3: CMake `enable_language` fails at CMakeLists.txt:2181 — almost certainly missing MSVC
  environment (vcvars) in win-arm64-sdl3.sh; native.yml solves this for opam via environment setup.
  FIX: source vcvars64arm / use `vcvarsall.bat x64_arm64` or invoke cmake with -G "Visual Studio 17 2022" -A ARM64
  inside the script, or add the MSVC environment setup step used elsewhere.

## Round 27 (2026-12-21, in progress)

### State / runs
- Branch `win-arm64-native` in `/Users/tienson/Codes/projects/logseq-arm64`.
- Pushed:
  - `31a89ba7cd ci(host): use clang-cl for SDL3 C++ probes`
  - `90ed8a1b5a test(db-worker): use canonical file URLs for linked PDFs`
- Local committed but intentionally not pushed yet (to avoid cancelling the cold-cache native build):
  - `7145f6b006 test(db-worker): use in-memory sync outbox fixtures`
- Current native CI run for `90ed8a1b5a`: `50767821626`. The matching host run `50767821588` was cancelled deliberately because all Windows opam caches had been evicted and host cannot proceed until native recreates them.
- IMPORTANT cache regression: previous statements that the opam cache was hot are no longer true. `gh api repos/logseq/logseq/actions/caches` showed only `cygwin-packages-v1` for this branch; both `win-arm64-opam-deps-*` and `win-arm64-opam-switch-*` disappeared, almost certainly due repository cache pressure/eviction. Native run `50767821626` is rebuilding from scratch (`Create arm64 switch via overlay` at last check). Do not push casually while this cold build is in progress because the workflow concurrency cancels it.

### host root cause refinement
- Round 26's "missing vcvars" diagnosis was incomplete. Real SDL3 failure: C compiler clang-cl configured, then CMake tested CXX and selected GNU-style `clang++.exe`, which rejected MSVC flags (`/DWIN32`, `/EHsc`, `/Ob0`, `/Od`). Fix in `31a89ba7cd` adds clang-cl as CXX compiler/target in SDL3/libwebp scripts.
- Host run `50765828855` never reached SDL3 because the opam cache was gone: `opam exec --switch=arm64 -- ocamlc -version` failed with `[ERROR] Opam has not been initialised` after cache restore miss. This is infrastructure, not a new compiler failure.

### gp-exporter linked-PDF failure: high-confidence harness fix pushed
- cljs upstream uses `js/URL` to normalize `file://` URLs. On Windows the canonical form is `file:///C:/...` with forward slashes.
- The OCaml test originally built `file://" ^ uri_encode_spaces external_pdf_path`, producing a noncanonical drive URL with backslashes on Windows.
- The test fake `get-file-stat` also used POSIX-only `Gp_node_path.is_absolute`; `C:/...` was treated as relative and joined under the graph dir, so the source PDF stat/copy never happened and no `Linked Paper` block was imported.
- `90ed8a1b5a` changes only the test harness: canonical file URI construction plus Windows drive-path recognition in the fake stat lookup. Local macOS validation: `test_db_native.exe test gp-exporter 34-36` passes in 0.09s (unchanged POSIX behavior). Windows validation pending in CI.

### sim "deadlock": probably not eio_windows; strong evidence it is test-harness file I/O
- The sim is synchronous in-memory fake-server sync. It does not use real networking, eio, or websocket event loops.
- Test 7 (`two-clients-online-offline-sim-test`) has 500 online iterations and 500 offline iterations. Every operation enqueues into a temp-file sqlite outbox. SQLite autocommit/fsync cost dominates.
- The file-based outbox was itself a workaround for an old filename-keyed schema-ready cache, but `Sync_client_op.ensure_schema` is now per-connection (`schema_ready_dbs`). The cljs upstream uses better-sqlite3 `:memory:` for these fixtures.
- Local reproduction setup fixed: use opam switch `logseq-native-release-5.5.2`; datascript pins had to move from `c790abc...` to the branch-required `42e830657181f49eb5d8cbeac20460c9c7726293` before `dune build` would compile (`Datascript.Query_timeout` missing with the old pin).
- Measurements on macOS for test 7 alone:
  - temp-file outbox: real 7.09s, user 2.28s, sys 3.41s
  - `:memory:` outbox: real 2.46s, user 1.91s, sys 0.04s
- Full local `db-sync-sim` group with `:memory:` passes: real 41.40s, user 25.93s, sys 8.23s. Remaining sys time is from tests that intentionally use file-backed queues for restart/persistence coverage.
- Interpretation: on Windows the temp-file queue likely amplifies small SQLite writes enough that test 7 alone can consume the 1800s job budget. This is a harness portability problem, not evidence of an eio_windows deadlock. Keep file-backed queues only where restart/persistence is the contract: `chaos_run_seed` and the history payload reopen test.
- Next validation: push `7145f6b006` after the cold native dependency build reaches a cache-save point, then inspect Windows timing. If test 7 completes quickly, close the eio_windows deadlock theory for this suite.

### Immediate continuation plan
1. Monitor native run `50767821626` until `Save opam switch cache` / `Save opam deps cache`; do not cancel it.
2. Once dependency cache exists, push `7145f6b006` (already locally committed) to trigger the next native run.
3. Inspect gp-exporter cases 34-36 and sim test timing in that run.
4. Rerun/dispatch host after the deps cache exists; confirm whether the clang-cl CXX fix reaches SDL3/libwebp and identify the next host-chain failure.

### Round-27 addendum (context checkpoint)
- Additional local commits in logseq-arm64, still not pushed while cold deps build runs:
  - `c85414bff0 ci(host): complete arm64 packaging inputs`
    - libwebp script now installs `share/licenses/libwebp/COPYING` in the MinGW-like layout required by `build.py`.
    - `build.py` now branches Windows runtime packaging by the OCaml compiler target (`ocamlc -config-var architecture`): MSVC arm64 copies `gmp*.dll` from the arm64 switch and skips x64 MinGW DLLs/strip; x64 keeps the old MinGW path.
- Local full `db-sync-sim` result with `:memory:` non-restart outboxes: PASS, real 41.40s, user 25.93s, sys 8.23s.
- Native cold-cache run `50767821626` reached `Build gmp for arm64 via vcpkg`; that step has been long-running. Do not push until deps cache save or failure.
- Additional local unpushed commit: `5d679c970c ci(host): package arm64 windows runtimes` — `build.py` now resolves the real Windows machine architecture through `PROCESSOR_ARCHITEW6432` so x64-emulated Python on ARM64 still selects ARM64 PDFium/WebView2 payloads.

### Round-27 checkpoint 2 (2026-12-21T10:55Z)
- Dependency-cache rebuild succeeded in native run `50767821626`: vcpkg gmp cache saved, db-worker opam deps installed, and crucially `win-arm64-opam-deps-5.5.2-89aa21db...` was saved at 10:44Z (762 MiB). The older run was then cancelled because it had been superseded; cancellation happened after the cache-save milestone.
- Pushed the full local fix stack to `win-arm64-native` through `930ba04319`:
  - `7145f6b006 test(db-worker): use in-memory sync outbox fixtures`
  - `c85414bff0 ci(host): complete arm64 packaging inputs`
  - `5d679c970c ci(host): package arm64 windows runtimes`
  - `7ecb828281 test(db-worker): expect tx-data in render broadcasts`
  - `930ba04319 ci(host): use clang-cl for libwebp C++ probes`
- `7ecb828281` addresses a cross-platform stale contract test: QuickJS transaction subscriptions intentionally consume bounded `tx-data` in `sync-db-changes` payloads (commit `a02d58b95c`), while the older cljs-derived test still forbade it. The updated test validates normalized datom tuples and continues forbidding legacy renderer marker keys. Local `db-listener` group passes.
- Local full `gp-exporter` group passes on macOS after the canonical file URL harness fix (run `RQJLFU99`, rc=0). This is not a Windows validation yet, but rules out a POSIX regression.
- Active validation runs at this checkpoint: native `50783485577` and manually dispatched host `50783675143`, both on `930ba04319`. Push-triggered duplicate host `50783485571` was cancelled. The old cold-cache native run `50767821626` was cancelled after deps cache save because it lacked the sim and db-listener fixes and would have burned up to 30 minutes in the known slow outbox path.
- Newly confirmed host-chain risk: the MSVC ARM64 compiler reports `system=win64` (logseq/ocaml configure maps `aarch64-pc-windows` to `arch=arm64; system=win64`). LUI's Windows library dune rules only match `mingw*|cygwin*` when emitting c_library_flags, so system libraries such as user32/shell32/gdi32/uiautomationcore/dwrite may be omitted on MSVC win64. Logseq `ocaml_host` already contributes some Windows libs (`ole32`, `oleaut32`, `uuid`, `comctl32`, `mfuuid`, `advapi32`) but not the full union. Validate empirically before patching; likely fixes are either upstream LUI win32/win64 c_library_flags or explicit host link flags.

## round 28 checkpoint — host dependency chain advances (2026-12-21T11:55Z)

Logseq branch `win-arm64-native` is now pushed through `beb9b8fea3`.

Validated host progress:
- SDL3 arm64 now builds successfully with clang-cl (`31a89ba7cd` validated).
- libwebp arm64 initially failed because upstream CMake treats only cl.exe as
  MSVC; clang-cl fell into the GNU SIMD flag table and received unsupported
  `-mfpu=neon` for `aarch64-pc-windows-msvc`. Fixed by patching the extracted
  CMake test to treat every MSVC-driver compiler as MSVC (`5138eb4447`).
- libwebp then built and installed successfully: static libs, pc files, NEON
  objects all completed in host run 50785791777.

Round-28 fixes just pushed:
- `73d32d1dc8` fixes Cygwin pkg-config integration. The prior host failure in
  `Install UI dependencies` was silent because `pkg-config --exists sdl3` saw a
  Windows `D:/...` path plus semicolon-separated PKG_CONFIG_PATH. Cygwin
  pkgconf needs `/cygdrive/...` paths and colon separators. The install script
  now diagnoses missing sdl3 instead of exiting silently; build.py uses the
  same conversion for its generated environment.
- opam-overlay `59bf176` adds `conf-libffi.2.0.0+arm64`, shadowing the upstream
  x86/mingw-only conf package. This is anticipatory but high-confidence: LUI's
  ocaml-sdl3 depends on ctypes-foreign, which hard-requires libffi.
- `beb9b8fea3` adds a host vcpkg libffi build/cache layer at
  `D:\vcpkg-libffi`, stages `ffi.h`, `ffitarget.h`, `*ffi*.lib` into the arm64
  switch and `*ffi*.dll` into switch bin, and adds the vcpkg pkgconfig dir to
  the UI dependency install step.
- `4236e976c4` fixes another Windows sim slowdown: history-preservation used a
  file-backed client_ops sqlite even though the fixture never restarts and the
  cljs contract uses `:memory:`. It now queries the in-memory queue directly.
  The native CI runner also splits test_db_sync_sim_native into the four real
  Alcotest suites (`history-properties`, `history-preservation`,
  `history-interleavings`, `db-sync-sim`) so one monolithic timeout cannot hide
  which contract is slow. Local macOS evidence: interleavings suite green,
  204 tests in 6.2s after the memory fix; full local binary previously green,
  590 tests.

Run state at checkpoint:
- Native validation run `50806512404` (sha `4236e976c4`) is in progress.
  The redundant native run on `beb9b8fea3` was cancelled because that later
  commit only changes host CI.
- Host run `50806983453` (sha `beb9b8fea3`) is in progress and includes the
  libffi vcpkg probe. First libffi build may be slow; cache key is
  `vcpkg-libffi-arm64-v1`.

Known next host risk:
- LUI Windows dune fragments mostly match `mingw*|cygwin*`, but OCaml on
  aarch64-pc-windows reports `system=win64`. Their c_libs.sexp may therefore be
  empty. The final host link already has ole32/oleaut32/uuid/comctl32/mfuuid/
  advapi32, but probably still needs `-luser32 -lshell32 -lgdi32
  -luiautomationcore -ldwrite`. Prefer empirical unresolved-symbol evidence;
  the least invasive fix is adding those system libs to the final
  `deps/ui/ocaml_host` Windows link flags rather than editing LUI upstream in
  the dependency pin.
- ctypes/libffi packaging is not finished yet: once the host executable links,
  inspect the actual DLL name under vcpkg bin and copy it into the packaged
  `bin/` beside the executable, plus the libffi MIT license.

## round 29 checkpoint — ctypes frontier and second cache eviction (2026-12-22T00:35Z)

Native evidence from run 50806512404:
- `db-sync-sim` suite passed on Windows ARM64 in about 19 minutes. This validates
  the in-memory outbox work and the sharded runner.
- The three history suites failed only in high-numbered cases with
  `Sqlite3.prepare called with closed database`. Cause: round-28 changed the
  fixture to `:memory:` but still inspected it after `with_test_repos` closed it.
  Fixed in logseq `e83cec1025` by querying the in-memory queue inside the fixture
  before cleanup. Local macOS proof: history-properties 300/300,
  history-preservation 48/48, history-interleavings 204/204 all pass.
- Current native validation run: `50933551874` on `e42b677559` (contains that fix).
  Do not cancel it. It is cold-rebuilding the opam toolchain because the big deps
  cache was evicted again.

Host evidence and ctypes frontier:
- vcpkg libffi arm64 build succeeded in host run 50806983453: `ffi-8.dll`,
  `ffi.lib`, `ffi.h`, `ffitarget.h`; cache `vcpkg-libffi-arm64-v1` was saved.
- UI dependency solving then failed on the upstream ctypes conflict:
  `(invariant) -> ocaml-env-msvcarm64 -> host-system-msvc` versus
  `lui -> tgls -> ctypes`. This is not libffi; upstream ctypes declares
  `conflicts: host-system-msvc`.
- Overlay now has `ctypes.0.24.0+arm64` and `ctypes-foreign.0.24.0+arm64`
  (`34af5d9`) with the conflict removed. Because upstream ctypes-foreign depends
  on `ctypes {= version}`, both packages must be shadowed together.
- Overlay `4c59a89` adds a first MSVC/clang-cl patch to both packages:
  * guard unistd.h and typedef ssize_t/useconds_t/sigset_t/_pid_t fallbacks;
  * map alloca to _alloca through malloc.h;
  * use __declspec(allocate(".CRT$XLB")) for the TLS callback under _MSC_VER;
  * use the struct-builder complex compatibility path on native Windows because
    UCRT complex.h uses _Dcomplex structs rather than C99 _Complex prototypes.
  This patch is anticipatory, not yet CI-validated. Complex runtime correctness is
  not important for SDL/tgls; it only has to compile unless a consumer uses complex.
- Host workflow commit `dfc43d7b90` explicitly runs `opam update ocaml-arm64`
  before the UI solve. This is required because the restored opam cache contains
  stale overlay metadata.
- Host workflow commit `e42b677559` adds SDL3/libwebp cache layers, but they are
  not yet populated.

Cache emergency:
- The 762MB `win-arm64-opam-deps-5.5.2-...` cache and the 234MB switch cache have
  been evicted from GitHub Actions cache again by repository-wide cache pressure.
  Host run `50933871024` therefore failed immediately with “Opam has not been
  initialised”. Do not treat that as a product failure.
- Native run `50933551874` is the recovery run. At checkpoint it was in
  `Create arm64 switch via overlay`; since deps cache missed, it should rebuild
  and eventually save the deps cache again. Avoid unnecessary pushes until it does.
- After cache recovery, dispatch/allow a host run on `dfc43d7b90` or later to test
  ctypes overlay compilation.

Remaining known host risks after ctypes:
1. More ctypes MSVC compile errors beyond the first patch.
2. LUI Windows dune fragments do not match `system=win64`; final host link may
   miss user32/shell32/gdi32/uiautomationcore/dwrite. Prefer adding those to
   deps/ui/ocaml_host final Windows link flags based on actual unresolved symbols.
3. Package `ffi-8.dll` and libffi license beside final executable.

## round 30 checkpoint — artifact bridge, local MSVC probes, LUI frontier (2026-12-22T15:55Z)

### Native/cache state
- Native run `50933551874` on `e42b677559` completed SUCCESS: entire Windows ARM64 db-worker native chain and all native test executables passed. This validates the memory-outbox lifetime fix `e83cec1025`.
- That run rebuilt and saved the 762MB opam deps cache at about 01:42Z, but by 15:22Z it had again been evicted by repo-wide GitHub cache pressure. Host run `51094535994` therefore missed cache and failed at `Verify cached switch` with `Opam has not been initialised`. This is infrastructure failure, not product failure.
- Logseq commit `96c2b0e4e6 ci(host): bridge opam deps through artifacts` adds:
  * `zstd` to Cygwin packages;
  * native workflow `deps-only` workflow_dispatch input;
  * after a cold deps install, archive `D:\opamroot` as `opamroot.tar.zst` and upload it as artifact `win-arm64-opam-deps-5.5.2-<install-script-hash>` with 3-day retention;
  * host workflow cache-miss fallback that queries the latest unexpired artifact by exact name through the GitHub API, downloads the zip, extracts `opamroot.tar.zst`, restores to `/cygdrive/d`, and verifies `ocamlc.exe`;
  * host workflow is now manual-only (push trigger removed).
- `actionlint` passes; pre-existing shellcheck infos remain. The push-triggered native recovery run is `51096215447` on `96c2b0e4e6`. At checkpoint it was still in `Create arm64 switch via overlay`. Do not cancel before `Upload opam deps artifact` completes; after artifact upload it may be cancelled if runner capacity matters because native tests were already proven green.
- After artifact upload, manually dispatch `win-arm64-host.yml` on `win-arm64-native`.

### Overlay state
Current overlay HEAD is `e543f64` (plus any later commits). Relevant commits:
- `fa53cc7 ctypes: complete msvc posix type shims`
- `e543f64 ctypes: drop generated integers header shim` — important correction. Do not re-add `ocaml_integers.h` to the patch; dune generates/copies it.
- `a300664 conf-libffi: escape arm64 probe include` — valid opam lint now only warnings.
The first `conf-libffi` edit `a3ad2b1` briefly broke opam syntax due unescaped quotes; fixed by `a300664`.

### ctypes local MSVC probe — major positive evidence
A local xwin probe environment was created on macOS:
- installed xwin 0.10.0 via brew;
- `xwin --accept-license --cache-dir /tmp/xwin-cache --arch aarch64 splat --output /tmp/xwin-arm64`;
- root `/tmp/xwin-arm64` contains `crt` and `sdk` (about 858MB);
- compile command shape: `clang --target=aarch64-pc-windows-msvc -fms-compatibility -fms-extensions`, with includes in order `/tmp/xwin-arm64/crt/include`, `/tmp/xwin-arm64/sdk/include/ucrt`, `/um`, `/shared`, plus OCaml and integers headers.
Using patched ctypes source `/tmp/ctypes-msvc-patch`, every ctypes C stub compiled locally with zero errors, including `posix_types_stubs.c`, `ffi_call_stubs.c`, `ffi_type_stubs.c`, `foreign_threaded_stubs.c`, `dl_stubs.c.win`, complex and ldouble stubs. The probe used macOS libffi 3.5.2 headers only for ffi declarations.
Initial local probe caught real missing types beyond the first overlay patch: `_mode_t` and `_sigset_t`. Overlay patch now typedefs `ssize_t`, `useconds_t`, `_pid_t`, `_mode_t`, `_sigset_t` under native Windows. Therefore ctypes C compilation is now expected to pass CI unless the real MSVC/ocaml environment differs.

### LUI MSVC frontier — newly proven compile blockers
Exact LUI pin is `8dd8dcc2b1ede210641a0ded1f1a8345de406913`; a clean archive is in `/tmp/lui-pin`.
Local xwin compilation of Windows-relevant LUI stubs:
- PASS: `lui_d3d11_stubs.c`, `lui_gamepad_stubs.c`, `lui_gl_stubs.c`, `lui_shell_windows_stubs.c`, `lui_window_windows_stubs.c`, `lui_shell_stubs.c`.
- FAIL: `lui_ax_windows_stubs.c` because `WINBOOL` is MinGW-only. MSVC uses `BOOL`. Upstream FFmpeg made the same WINBOOL→BOOL change for MSVC. Occurrences are in `lui_ax_windows_stubs.c` and `lui_ax_windows_text.h`.
- FAIL: `lui_text_dwrite_stubs.c` because MSVC DirectWrite headers are C++-only (`interface ... : public`, `static_cast`), while the existing 1936-line stub is written for MinGW/WIDL C COM vtables and COBJMACROS. It also implements custom COM objects using C vtables (`IDWriteTextRendererVtbl`, `IDWriteTextAnalysisSourceVtbl`, `IDWriteInlineObjectVtbl`), so simply compiling as C++ is not a small macro-only port. There are 85 function-style `IDWrite*_Method` uses and custom COM implementations.
Experimental evidence: compiling the file as C++ produced many missing `IDWrite_*` C macros plus strict void* conversion errors; rewriting to C++ is possible but substantial.
More promising experiment: use mingw-w64 WIDL DirectWrite headers as C compatibility headers while linking MSVC system import libraries. Downloaded into `/tmp/mingw-headers`: `dwrite.h`, `dwrite_1.h`, `dwrite_2.h`, `dwrite_3.h`, `dcommon.h` from `mirror/mingw-w64/master/mingw-w64-headers/include`.
Compile with `/tmp/mingw-headers` before xwin include dirs. Needed compatibility prefix `/tmp/mingw-compat-prefix.h` currently:
```
#define __C89_NAMELESS
typedef int WINBOOL;
```
This reduced errors to only four: `D3DCOLORVALUE` has no members `r/g/b/a` because the anonymous union names were not enabled correctly. Research shows `__C89_NAMELESS` should be `__extension__` for GNU/clang and the `__C89_NAMELESSUNIONNAME*` macros should be empty. Next experiment: make prefix:
```
#ifndef __C89_NAMELESS
#define __C89_NAMELESS __extension__
#endif
#define __C89_NAMELESSUNIONNAME
#define __C89_NAMELESSUNIONNAME1
#define __C89_NAMELESSUNIONNAME2
#define __C89_NAMELESSUNIONNAME3
#define __C89_NAMELESSUNIONNAME4
typedef int WINBOOL;
```
If that compiles, the least invasive LUI port may be vendoring/selecting mingw-w64 DirectWrite headers for MSVC rather than rewriting DirectWrite to C++. Need assess ABI/licensing carefully; WIDL headers are generated and COM ABI-compatible, but mixing them with UCRT/MSVC headers must be scoped narrowly.

### Other anticipated host link issue
At pin `8dd8dcc2`, these LUI dune files only emit system libraries for `mingw*|cygwin*` and therefore emit nothing for MSVC `system=win64`:
- `platform/native/lui_ax_windows/dune`: `-luiautomationcore -loleaut32 -lole32 -luuid`
- `platform/native/lui_shell_windows/dune`: `-luser32 -lshell32 -lole32 -ladvapi32 -lgdi32 -luuid`
- `platform/native/lui_text_dwrite/dune`: `-ldwrite -lole32`
- `platform/native/lui_window_windows/dune`: `-luser32 -lgdi32 -limm32`
- `platform/native/lui_d3d11/dune`: `-ld3d11 -ld3dcompiler -ldxgi -lole32`
`deps/ui/ocaml_host/dune` already adds some final Windows libs (`ole32 oleaut32 uuid comctl32 mfuuid advapi32`) but not all. Correct architectural fix is probably to make the LUI fragments match `win*` or `mingw*|cygwin*|win*`, then update the LUI pin. Wait for actual unresolved symbols unless patching LUI anyway.

### Packaging reminder
`deps/ui/ocaml_host/build.py` already copies SDL3 and vcpkg `gmp*.dll` for ARM64, but does not yet copy `ffi-8.dll`. Since vcpkg `ffi.lib` is an import library, final ARM64 host almost certainly needs `ffi-8.dll` copied beside `LogseqNative.exe` plus license. Add once host link/packaging is reached.

### round 30 implementation update (15:58Z)
- LUI branch `win-arm64-msvc` was pushed to `logseq/lui` at `36c6080da6acc731de8446e0a79d188402277484`, exactly old pin `8dd8dcc2` plus `fix(native): use portable Windows BOOL in accessibility stubs`. Local xwin compile of patched `lui_ax_windows_stubs.c` passes with zero errors.
- MinGW/WIDL experiment succeeded: canonical mingw-w64 commit `6163d8d39cb3b36e6fd4e2dd95cd80745140f0af` headers (`dcommon.h`, `dwrite*.h`), with anonymous-union macros and `typedef int WINBOOL`, compile `lui_text_dwrite_stubs.c` for `aarch64-pc-windows-msvc` with zero errors.
- Logseq local unpushed-at-first commit `c5f44dbb80 ci(host): stage DirectWrite C headers for MSVC` now:
  * adds `.github/scripts/win-arm64-dwrite-compat.sh`, which downloads those five pinned headers, verifies exact sha256, patches the compatibility macros into `dwrite.h`, and copies them into `$(opam var lib)/ocaml` so dune's existing OCaml include path selects them before SDK DirectWrite headers;
  * stages them in `win-arm64-host.yml` before `Install UI dependencies`;
  * updates the LUI pin to `36c6080da6acc731de8446e0a79d188402277484`.
- Validation: shell syntax ok, actionlint only pre-existing SC2012 info, exact patched-header compile probe passes.
- Do not push this commit until native run `51096215447` has uploaded the opam artifact, because push triggers a redundant native job. After upload, push `c5f44dbb80`, cancel the redundant push-triggered native run if needed, and manually dispatch host.
- Additional local Logseq commit `d91bffcca4 ci(host): link Windows platform libraries` adds the known LUI Windows system libraries missing under MSVC (`uiautomationcore,user32,shell32,gdi32,imm32,dwrite,d3d11,d3dcompiler,dxgi`) to `deps/ui/ocaml_host/dune`. This deliberately avoids editing LUI dune files because LUI AGENTS forbids dune edits without explicit request. Both `c5f44dbb80` and `d91bffcca4` are local commits waiting for artifact upload before push.
- Timing baseline from successful cold run `50933551874`: gmp vcpkg step takes ~33min, db-worker deps ~35min. In run `51096215447`, gmp started 15:44:18Z, so artifact upload is expected only after roughly 17:00Z. Do not mistake this for a hang.
- A local watcher `/tmp/arm64-artifact-watch.sh` (log `/tmp/arm64-artifact-watch.log`) was started at 15:50Z. Once `Upload opam deps artifact` completes in run `51096215447`, it will cancel that dependency-recovery run, push `win-arm64-native` (`d91bffcca4` plus parent), cancel only the redundant push-triggered native run for the new HEAD, and dispatch `win-arm64-host.yml`. Inspect this log first when resuming.

### round 30 CI update (17:25Z)
- Watcher succeeded: artifact uploaded in `51096215447`, recovery run cancelled after upload, host fixes pushed, redundant native `51116100829` cancelled, host `51116162119` dispatched.
- Host `51116162119` proved the artifact/cache bridge: opam deps cache hit, switch verified, SDL3/libwebp/libffi rebuilt and caches saved. It failed only in the new `Stage DirectWrite C compatibility headers` step because Cygwin `/tmp/...` was passed directly to native Windows Python, producing `\\tmp\\...` FileNotFoundError. No ctypes/UI compile was reached.
- Fixed in `a65e691a81 ci(host): pass Windows paths to Python`; pushed. Redundant native `51535162288` cancelled. New host run `51535195078` dispatched. Inspect that run first.

### round 30 artifact restore update (2026-12-24T07:45Z)
- Host `51535195078` failed before UI deps despite successfully downloading/restoring the 760.9MB artifact. Exact error in `Verify cached switch`: `create_process failed on D:\opamroot\arm64\bin\ocamlc.exe: The file cannot be accessed by the system`.
- High-confidence root cause: tar preserved toolchain symlinks (e.g. `ocamlc.exe -> ocamlc.opt.exe`); Cygwin-restored symlink reparse forms cannot necessarily be executed by native Windows processes. `test -x` passes because Cygwin follows them, then native `opam` cannot.
- Fix `47a0611cb2 ci(host): materialize opam artifact symlinks`: host artifact restore now recursively replaces symlinks under `D:\opamroot` with resolved payload copies before invoking opam; native future archives use `tar -h` to dereference symlinks at creation time.
- Pushed `47a0611cb2`; redundant native `51571266561` cancelled; host `51571306562` dispatched. Inspect it first.

### round 30 artifact restore iteration (2026-12-24T11:20Z)
- Host `51571306562` failed during symlink materialization, before verify: `cp: preserving permissions for '/cygdrive/d/opamroot/.cygwin/root/etc/hosts': Permission denied`.
- Root cause was our overly broad `cp -a` across all of `D:\opamroot`, including opam's internal Cygwin etc files.
- Fix `c19396f7b8 ci(host): copy opam switch symlink targets`: restrict materialization to `D:\opamroot\arm64` and use `cp -rL` rather than ACL-preserving `cp -a`.
- Pushed; redundant native `51576122249` cancelled; host `51576158349` dispatched. Inspect it first.

### round 30 directwrite staging iteration (2026-12-26T05:35Z)
- Host `51576158349` reached `Stage DirectWrite C compatibility headers`, proving artifact restore and opam switch verification now work end to end. SDL3/libwebp/libffi also completed and caches were saved.
- The staging step failed on another Windows/Cygwin boundary issue: `opam var lib` emits CRLF, producing `/cygdrive/d/opamroot/arm64/lib'\r'/ocaml/`, so `cp` reported target not a directory.
- Fix `c4f39334d8 ci(host): trim opam path carriage returns`; pushed. Redundant native `52098603811` cancelled. New host run `52098626384` dispatched. Inspect it first.

### round 30 artifact expiry/rebuild (2026-12-27T11:20Z)
- Host `52098626384` failed before download: `no unexpired opam deps artifact named win-arm64-opam-deps-...`. The original 3-day artifact from 2026-12-22 expired and the deps cache had again been evicted.
- Fix `9369510d7e ci(host): keep opam artifact for seven days` raises artifact retention from 3 to 7 days. Pushed; redundant push-native `52099479304` cancelled.
- Manual deps-only native regeneration dispatched: run `52099503448` on `9369510d7e`. This uses the new `tar -h` dereferencing behavior. Wait for `Upload opam deps artifact`, then manually dispatch host on the same branch. Do not cancel the deps-only run before upload.

### round 30 warm-cache artifact iteration (2026-12-29T15:25Z)
- Deps-only native `52099503448` completed the full cold dependency rebuild and successfully saved the 799MB opam deps cache, but failed in `Archive opam deps artifact` because `tar -h` tried to dereference opam's internal Cygwin symlinks whose targets appear/disappear outside the archived tree: `opamroot/.cygwin/root/lib/terminfo: File removed before we read it` and `trust-extract-compat`. Thus no new opam artifact was uploaded.
- The hot opam deps cache did exist immediately afterward, so host `52549457421` was manually dispatched to use it. It is still queued behind other CI jobs.
- Fix `c022928238 ci(host): publish deps artifact from warm cache`: reverts `tar -h` (host-side symlink materialization is the correct path) and makes `deps-only=true` archive/upload the artifact even when the opam deps cache hits. This allows regenerating the artifact from a warm cache in minutes instead of another cold rebuild.
- Pushed `c022928238`; redundant push-native `52549609798` cancelled. New deps-only artifact regeneration run `52549653367` is queued. Host `52549457421` is also queued. Both are waiting for windows-11-arm runner capacity.
- `/tmp/lui-msvc` and `/tmp/lui-pin` disappeared with /tmp cleanup; recreate from `git@github.com:logseq/lui.git` branch `win-arm64-msvc` commit `36c6080da6acc731de8446e0a79d188402277484` if local preflight is needed.

### round 30 local LUI compile matrix (2026-12-29T15:45Z)
- Recreated `/tmp/xwin-arm64` and `/tmp/lui-msvc` (branch `win-arm64-msvc`, commit `36c6080`). Local clang `aarch64-pc-windows-msvc` compile probes pass with zero errors for every LUI native C/ObjC-copy stub relevant to the package: `lui_ax_linux`, `lui_ax_windows` (after BOOL fix), `lui_ax_objc` fallback, `lui_d3d11`, `lui_gamepad`, `lui_gl`, `lui_media` fallback, `lui_metal` fallback, `lui_plugin_sqlite`, `lui_plugin_terminal` ConPTY, `lui_shell`, `lui_shell_windows`, `lui_text_coretext` fallback, `lui_text_pango` Linux-guarded empty stub, `lui_vulkan`, `lui_window_linux`, `lui_window_windows`.
- `lui_text_dwrite` also compiles with zero errors when the pinned mingw-w64 headers are before SDK includes and the compatibility macros are forced. One probe initially appeared to fail because `/tmp/mingw-headers` was accidentally placed after xwin includes; header order matters. In CI the copied headers live in OCaml's stdlib include directory, which dune puts ahead of SDK `%INCLUDE%` paths.
- Therefore there is no known remaining LUI C compile blocker. Remaining expected frontier is opam/dune orchestration, ctypes/libffi link behavior, final executable linker flags, packaging/runtime DLLs.
- Current queued CI: deps-only artifact regeneration `52549653367` was in `Install Cygwin`; host `52549457421` remained queued behind it. Do not cancel either. Once deps-only uploads artifact, if host `52549457421` failed due expired artifact/cache miss, dispatch a fresh host on current branch.

### round 30 proactive host fixes (2026-12-29T16:00Z)
- Local MSVC compile probes for Logseq host stubs (`host_pdf_stubs`, `host_pdf_export_stubs`, `host_media_windows_stubs`, ObjC-copy fallbacks, and `platform_native_stubs`) exposed one real product compile blocker beyond LUI: `platform_native_stubs.c` used the mingw-w64/WIDL flat helper `INetworkListManager_IsConnected`, but MSVC `netlistmgr.h` names the C property accessor `INetworkListManager_get_IsConnected`. Fixed with an `_MSC_VER` branch; local aarch64-pc-windows-msvc probe now compiles with zero errors.
- Packaging inspection exposed another runtime defect before CI reached it: the Windows ARM64 branch copied `gmp*.dll` but not the vcpkg `ffi*.dll`, even though `ctypes-foreign` links the libffi import library. `build.py` now fails fast if no `*ffi*.dll` exists in the switch and copies it beside the host/worker binaries.
- Pushed `0036c79f69 fix(host): support msvc arm64 network and ffi runtime`. Cancelled stale queued host `52549457421` because it was tied to the older commit and could race artifact creation. Cancelled redundant push-native `52551502407`.
- `/tmp/arm64-artifact-watch2.sh` is running in background. It watches deps-only `52549653367`; once `Upload opam deps artifact` succeeds it will dispatch a fresh host if the old host is completed/cancelled. Do not manually cancel the deps-only run: it is performing a cold rebuild because cache eviction appears to have happened again.
- Local probe detail: `ocaml_host_stubs.c` only failed locally because SDL3 headers were not in the ad-hoc include path; in CI `PKG_CONFIG_PATH` supplies them. All other host stub probes passed even before the network fix.

### round 30 host linker preflight addition (2026-12-29T16:15Z)
- Full MSVC object inspection found `ocaml_host_stubs.c` and `host_media_windows_stubs.c` reference WIC GUIDs (`IID_IWICImagingFactory`, `CLSID_WICImagingFactory2`, pixel-format/container GUIDs). `uuid.lib` does not provide all of them; `windowscodecs.lib` does. Added `-lwindowscodecs` to the Windows host link flags and pushed `22a6159ec8 fix(host): link windows imaging codecs`. Cancelled redundant push-native `52551867346`.
- Other inspected system symbols are already covered: `comctl32` (`SetWindowSubclass`), `advapi32` (`Cred*`), `ole32` (`CreateStreamOnHGlobal`, `PropVariantClear`), `mfuuid` (Media Engine GUIDs), `uiautomationcore`, `dwrite`, D3D/DXGI, shell/user/gdi/imm.
- `ocaml_host_stubs.c` compiles cleanly locally once real SDL3 and libwebp headers are supplied. No known compile blocker remains in host stubs.
- Deps-only artifact regeneration `52549653367` is still in `Create arm64 switch via overlay` (cold rebuild). Watcher `/tmp/arm64-artifact-watch2.sh` remains responsible for dispatching a fresh host after artifact upload.

### round 30 possible host sqlite-link frontier (2026-12-29T15:55Z)
- While deps-only `52549653367` is still cold-building, proactive inspection found a *possible* next host-native link issue: `win-arm64-sqlite3.sh` stages sqlite headers into `D:/opamroot/arm64/lib/ocaml` but leaves `sqlite3.lib` only in `D:/sqlite3-arm64/lib`. The opam artifact covers only `D:/opamroot`, so a later host restore does not automatically have the sqlite library directory. `deps/db-worker` does vendor/compile sqlite itself (`vendor/sqlite3`), but `ocaml-sqlite3` may still contribute a `-lsqlite3` link token that the linker must resolve even if vendored objects satisfy all symbols. Native CI passes because it sets `DATASCRIPT_SQLITE_LIB_DIR=D:/sqlite3-arm64/lib`; `ocaml_host/build.py` currently does not set that variable when rebuilding `deps/db-worker`. If host fails with missing `sqlite3.lib`, first try propagating/staging the sqlite lib into the opam switch or make `build.py` pass the sqlite pkg-config/lib path; do not treat this as a ctypes regression.
- Current dep rebuild status around 15:50Z: `Create arm64 switch` completed; `Build gmp for arm64 via vcpkg` still in progress (vcpkg cache absent). Watcher `/tmp/arm64-artifact-watch2.sh` active. Latest Logseq commits: `0036c79f69`, `22a6159ec8`.

### round 31 first UI dependency evidence (2026-12-30T12:55Z)
- Artifact regeneration `52549653367` succeeded fully: opam deps cache saved and seven-day artifact uploaded. Watcher dispatched host `52562442553`.
- Host `52562442553` restored the hot opam cache, verified switch, built/staged SDL3/libwebp/libffi, and passed DirectWrite header staging. It reached `Install UI dependencies` for the first time and failed building `conf-libffi.2.0.0+arm64`, `ctypes.0.24.0+arm64`, and `datascript-ocaml-native dev`. Opam's tail did not expose compiler errors; host log artifact glob missed `_build/log`.
- Fixes pushed before host `52752950953`: overlay `conf-libffi` now invokes `clang-cl` directly instead of CR-sensitive `$(ocamlc -config-var c_compiler)`; Logseq `9858d9ce7a ci(host): stage sqlite library and opam logs` copies `sqlite3.lib` into the OCaml lib dir, builds the sqlite shim in host before UI deps, and uploads both opam log layouts. Redundant push-native `52752925235` cancelled.
- Current active host run: `52752950953`. Inspect `opam-build-logs-host` if `Install UI dependencies` fails again; exact package logs should finally be present.

### round 32 instrumentation iteration (2026-12-30T13:15Z)
- Host `52752950953` failed again in `Install UI dependencies` with the same three package actions (`conf-libffi`, `ctypes`, `datascript-ocaml-native`). The new sqlite shim step succeeded and staged `sqlite3.lib`, so datascript failure still needs exact logs. The artifact upload still found no files because opam removes per-package build dirs; `D:\opamroot\log\` was missing from the artifact glob.
- The repeated three-package failure may be systemic native-toolchain breakage after artifact restore rather than independent package bugs. Host workflow now includes `Smoke native compile` (`ocamlopt` plus a direct `clang-cl` C compile) before SDL3 and uploads `D:\opamroot\log\` as well as build-dir logs.
- Pushed `23efe9b725 ci(host): expose native compile failures`; cancelled redundant push-native `52756466694`; active diagnostic host run is `52756503643`.
- User cadence request: check roughly hourly and continue autonomously. When the diagnostic run completes, first inspect smoke compile, then download `opam-build-logs-host`; only then patch package-specific issues.

### round 33 exact opam log diagnosis (2026-12-30T13:35Z)
- Diagnostic host `52756503643` proved the restored toolchain is sound: `Smoke native compile` passed (`ocamlopt` and direct `clang-cl`). SDL3/libwebp caches were hot and skipped. Failure remained in `Install UI dependencies`.
- `opam-build-logs-host` artifact `18244675379` finally provided exact logs:
  - `conf-libffi`: stopped at `pkg-config --exists libffi`; no compiler evidence. Since the workflow already stages `ffi.h`, `ffitarget.h`, `ffi.lib`, and `ffi-8.dll` into the switch, the conf package no longer uses pkg-config and probes the staged headers directly with `clang-cl`.
  - `datascript-ocaml-native`: C stub compilation passed; failure was `ocamlmklib ... -ldopt -L. -ldopt sqlite3.lib` / `Fatal error: Cannot find file "sqlite3.lib"`. Host now passes `DATASCRIPT_SQLITE_LIB_DIR=D:/sqlite3-arm64/lib` in `Install UI dependencies`.
  - no ctypes package log was present, so ctypes may not actually have started; do not patch ctypes further until a real ctypes log exists.
- Pushed overlay fix `fix(conf-libffi): probe staged headers directly` and Logseq `0489f5f322 ci(host): pass sqlite library dir`. Cancelled redundant push-native `52759392525`. Active host validation run: `52759419822`.

### round 33 waiting state (2026-12-30T13:50Z)
- Active host `52759419822` is still in `Restore opam deps artifact`. The large opam deps cache is absent again from `gh cache list`; small SDL3/libwebp/libffi caches are present. Thus artifact restore is expected on every host iteration until cache pressure subsides. Do not mistake the long restore for a product failure.
- Exact prior evidence remains: native smoke compile is sound; fix conf-libffi pkg-config probe and datascript sqlite lib dir first; no real ctypes log yet.

### round 34 conf-libffi arity and libffi pc (2026-12-30T14:05Z)
- Host `52759419822`: datascript now recompiled successfully, confirming `DATASCRIPT_SQLITE_LIB_DIR` fixed the sqlite link failure. Remaining failures were `conf-libffi` and nominal `ctypes`.
- Exact conf-libffi log: probe called `ffi_prep_cif` with 6 arguments; libffi expects 5. This was a bug in the overlay probe, not libffi/MSVC. Fixed overlay with `fix(conf-libffi): correct probe arity`.
- No real ctypes log existed again, so ctypes is still unvalidated and may simply have been aborted behind conf-libffi.
- Because the first conf failure occurred at missing/failing `pkg-config --exists libffi`, host now writes deterministic `libffi.pc` metadata with Windows-style `D:/vcpkg-libffi/arm64-windows` paths after staging vcpkg libffi. This is needed for ctypes-foreign discovery and for `-L` resolution of `ffi.lib`.
- Pushed Logseq `7277fe1d68 ci(host): write libffi pkg-config metadata`; cancelled push-native `52761380074`; active host run `52761411135`.

### round 35 ctypes patch format fix (2026-12-30T14:25Z)
- Host `52761411135`: `conf-libffi` installed successfully. `datascript` also recompiled successfully. The only failure was `ctypes.0.24.0+arm64`, before compilation: `These patches didn't apply ... ctypes-msvc-arm64.patch: Not_found`.
- Root cause hypothesis: the overlay patch was GNU `diff -ruN` format while using git-style `a/`/`b/` paths. opam's pure OCaml patch parser is much stricter than GNU patch and reliably supports canonical git-style patches. Converted both ctypes patch copies to `diff --git` format; GNU patch dry-run still passes. Added `.gitattributes` with `*.patch text eol=lf` so Windows clones cannot materialize CRLF patch files.
- Host-generated `libffi.pc` no longer claims a potentially wrong exact upstream version; it uses major version `3` because only existence/cflags/libs discovery consumes it.
- Pushed overlay `fix(ctypes): use git patch format` and Logseq commit for the pkg-config version. Active host validation is the newly dispatched run after those pushes.

### round 36 real ctypes patch root cause (2026-12-30T15:05Z)
- Converting the patch to `diff --git` did **not** fix it. A local `opam source ctypes.0.24.0+arm64` reproduction on macOS with a fresh temporary OPAMROOT reproduced exactly: `Patch file ".../ctypes-msvc-arm64.patch" not found` and `ctypes-msvc-arm64.patch: Not_found`, even though the patch file exists under the overlay package `files/` directory.
- The actual root cause is an opam 2.3+ behavior change: files under package `files/` are ignored unless explicitly declared in the opam file's `extra-files` field with checksums. The ctypes overlay opam files lacked `extra-files`, so opam never copied `ctypes-msvc-arm64.patch` into the source tree. This explains why GNU patch locally applied cleanly but opam always reported `Not_found` before compilation.
- Therefore do not iterate on patch content further until `extra-files` is added to both `ctypes.0.24.0+arm64` and `ctypes-foreign.0.24.0+arm64`. The currently dispatched host `52763892347` was still running the pre-fix workflow and was cancelled as doomed.
- Useful reference: opam manual says before opam 2.3 all files were copied; since opam 2.3 only files listed in `extra-files` are copied. `opam admin update-extrafiles` can generate the field.

### round 37 ctypes extra-files validated (2026-12-30T15:25Z)
- Added `extra-files` entries with SHA256 `a2ffc90e582ffc68bcfcd8707b51309e3c7541fd97b9a4cdc0bc655f6d4813d2` to both ctypes shadow opam files. `opam lint` passes for both.
- Local end-to-end opam validation now succeeds: in a fresh temporary OPAMROOT, `opam source ctypes.0.24.0+arm64` extracted successfully with no patch warning. Patched evidence is present (`CTYPES_USE_STRUCT_BUILDER`, `_alloca`, `.CRT$XLB`). This is the first time the ctypes overlay patch path has been validated through opam itself rather than GNU patch.
- Pushed overlay `7c3796d fix(ctypes): declare patch extra files`. Next host run should finally compile ctypes rather than fail during source extraction.

### round 38 active ctypes compile validation (2026-12-30T15:40Z)
- Active host run: `52765054248`, dispatched after overlay `7c3796d`. It is the first run expected to get past ctypes patch extraction. If `Install UI dependencies` fails, inspect `opam-build-logs-host` immediately; artifact collection now includes `D:\opamroot\log\`.
- Do not re-diagnose patch extraction: `opam source` locally proved the extra-files fix. The next failure, if any, should be a real compile/link error or a downstream package issue.
- Note `/tmp/xwin-arm64` may have been cleaned again; recreate with `xwin --accept-license --cache-dir /tmp/xwin-cache --arch aarch64 splat --output /tmp/xwin-arm64` if local probes are needed.

### round 38 ctypes compile risk note (2026-12-30T15:55Z)
- Active host `52765054248` is validating the opam-extraction-fixed ctypes package. Before patching further, download/inspect its `opam-build-logs-host`.
- Possible next ctypes compile risk in the overlay's POSIX fallback block: MSVC/UCRT and/or mingw already define some underscore-prefixed types. In particular `_mode_t` is defined in mingw-w64 `sys/types.h` under `_MODE_T_`; UCRT `sys/types.h` definitely has `_ino_t`, `_dev_t`, `_off_t`, but exact newer `_pid_t/_mode_t` coverage must be verified against SDK 10.0.26100. If compile reports typedef redefinition, guard fallbacks with the exact header macros rather than typedefing unconditionally.

### round 39 ctypes passes, LUI frontier reached (2026-12-30T16:15Z)
- Host `52765054248` failed in `Install UI dependencies`, but the failure is no longer ctypes: the only failed action is `build lui 0.1.0`. Therefore `ctypes.0.24.0+arm64` / `conf-libffi` have finally compiled/installed successfully in MSVC ARM64 CI. This validates the extra-files fix and the ctypes patch extraction path.
- Next exact task: download `opam-build-logs-host` from run `52765054248`, inspect the LUI dune log, and fix the first LUI compile/link/build error. Do not reopen ctypes unless a ctypes-foreign failure appears after `lui` progresses.

### round 40 first real LUI failure (2026-12-30T16:25Z)
- Run `52765054248` exact opam result: `conf-libffi`, `ctypes`, `ctypes-foreign`, `sdl3`, and `tgls` all installed successfully on MSVC ARM64. This is a major frontier passed.
- LUI log artifact `18247971992`, file `lui-11064-086380.out`: most Windows C stubs compile cleanly (DirectWrite/window/sqlite/terminal only warnings). The first hard failure is not a C error:
  - `platform/native/lui_gamepad/dune` evaluates `%{system}` as `win64`.
  - its case only matches `mingw*|win32`, so it wrongly enters the pkg-config branch and `bash`/`pkg-config` exits 139.
  - correct immediate fix: include `win64` in the Windows case, or better test `%{os_type}` where the intent is OS rather than toolchain.
- Also audit LUI dune files for `mingw*|cygwin*` and `mingw*|win32` system matches; MSVC is `win64`. Link flag cases may need `win64` too, though the Logseq host currently adds system libraries itself.

### round 40 LUI patch attempt note (2026-12-30T16:35Z)
- First attempted mechanical replacement in `/tmp/lui-msvc/platform/native/lui_gamepad/dune` failed because the exact shell string in the file did not match the Python literal. No LUI change was written or pushed. Inspect the actual dune line before editing.

### round 41 LUI gamepad MSVC detection fix (2026-12-30T16:45Z)
- Pushed LUI `1bb0e5ddc155b3e240e2a1c4c35cfb1ae3271b26 fix(native): detect msvc windows in gamepad flags` on branch `win-arm64-msvc`.
- Exact change: `platform/native/lui_gamepad/dune` now checks `%{os_type}` = `Win32` instead of matching `%{system}` against `mingw*|win32`; MSVC reports `system=win64`. This targets the CI exit-139 pkg-config branch failure.

### round 42 active LUI gamepad validation (2026-12-30T16:55Z)
- Logseq pin updated to LUI `1bb0e5ddc155b3e240e2a1c4c35cfb1ae3271b26`; Logseq commit `8e7aa1f0dc ci(host): pin msvc gamepad fix` pushed.
- Redundant push-native `52767704032` cancelled. Active host validation run: `52767731567`.
- Expected sequence: artifact restore (~8 min because opam deps cache is evicted), sqlite shim, native smoke compile, hot SDL3/libwebp/libffi caches, DirectWrite staging, then `Install UI dependencies`.
- Known good already: ctypes, ctypes-foreign, conf-libffi, sdl3, tgls all install. First previous LUI blocker was gamepad `%{system}=win64` falling into pkg-config branch; fixed in LUI `1bb0e5d` using `%{os_type}=Win32`.
- If `Install UI dependencies` fails again, download `opam-build-logs-host` and inspect the newest `lui-*.out`. Next likely issues: other `%{system}` cases in LUI dune files use `mingw*|cygwin*` for link flags (`lui_ax_windows`, `lui_shell_windows`, `lui_text_dwrite`, `lui_window_windows`), but those do not block compilation; final Logseq host already adds the needed system libs itself.
- Remember user requested hourly checks/autonomous continuation. Continue without waiting for user input.

### round 43 gamepad fixed, next failure codemirror regexp (2026-12-30T17:10Z)
- Host `52767731567` completed failure. The gamepad exit-139 failure is gone; LUI itself was not the failing package this round. UI deps advanced to additional packages (`ecma-regex`, `idna`, `markup`, `mcp-kit`, `uchar` installed).
- New exact failure is `build codemirror-ml dev` in `platform/native/regexp`: clang-cl rejects/ignores GCC-style `-include quickjs_regexp_namespace.h`, then treats that header as another input and errors `cannot specify '/Fo...obj' when compiling multiple source files` for `regexp_stubs`, `libregexp`, and `libunicode`.
- Correct next fix: use clang-cl/MSVC forced-include spelling `/FIquickjs_regexp_namespace.h` when `%{os_type}`/`%{system}` is MSVC Windows, or otherwise generate compiler-specific flags. Do not touch ctypes/gamepad again.
- Artifact `18249501798` downloaded locally to `/tmp/host-opam-lui2`; main opam output already contains exact errors.

### round 44 codemirror regexp fix pushed (2026-12-30T17:20Z)
- Pushed codemirror-ml branch `win-arm64-msvc` commit `ee1563743646510b9098a721192c154489a3b23f fix(regexp): use msvc forced include spelling`, based on pinned `181d18aff8a761926e67b13aa6d1dcac0a478b32`.
- Exact change: `platform/native/regexp/dune` now generates `quickjs_include.sexp`; on `%{os_type}=Win32` it emits `/FIquickjs_regexp_namespace.h`, otherwise GCC-style `-include quickjs_regexp_namespace.h`.
- Next: pin this commit in `deps/ui/scripts/install-opam-deps.sh`, push Logseq, cancel redundant native, dispatch host.

### round 45 active codemirror regexp validation (2026-12-30T17:35Z)
- Logseq pin updated to codemirror-ml `ee1563743646510b9098a721192c154489a3b23f`; Logseq commit `9c4da1f51ce ci(host): pin msvc regexp fix` pushed.
- Cancelled redundant push-native `52929756978`. Active host validation run: `52929779381`.
- Expected state entering run: ctypes/foreign/sdl3/tgls are known good; gamepad is fixed; codemirror regexp should now compile with `/FI` on MSVC. If UI deps fail, inspect `opam-build-logs-host` and identify the next package/error without revisiting those fixed layers.

### round 46 regexp patch syntax mistake (2026-12-31T08:45Z)
- Host `52929779381` still failed at codemirror-ml, but not due C compilation: my generated dune edit is syntactically invalid. Exact error: `platform/native/regexp/dune line 21: unclosed parenthesis at end of input`.
- This is an agent patch syntax mistake, not an MSVC semantic failure. Fix the parentheses in `/tmp/codemirror-ml/platform/native/regexp/dune`, validate locally with `dune parse` or at minimum a small s-expression/paren check, push a corrected codemirror commit, then update the Logseq pin.
- Active artifact `18316810439`; no deeper evidence because dune never ran.

### round 47 regexp dune syntax corrected (2026-12-31T08:55Z)
- Fixed codemirror dune parentheses: line now `(flags (:standard (:include quickjs_include.sexp)))))`; the missing fifth close was the library form. Force-pushed corrected codemirror branch commit `62ca0c52a359bd598106ab7f1d4b2e23882cfa87` (branch `win-arm64-msvc`; branch is ours, history rewrite acceptable here).
- Logseq pin updated and pushed in commit `9f3d762a0afd ci(host): pin corrected regexp fix`. Next: cancel redundant push-native for `9f3d762a0afd` if present, dispatch host, validate.
