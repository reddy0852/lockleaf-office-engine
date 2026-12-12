# RESULT: office engine build (p0-08a, part 1)

Status: **in progress** (filled in from CI runs; see "Runs").

## Pinned sources

| Input | Pin | Verified by |
|---|---|---|
| Collabora Online monorepo (`https://gerrit.collaboraoffice.com/online`) | tag `cp-26.04.6-4`, commit `be92144d0a4c68008152345708016caae83c8cc4` (2026-12-08) | commit hash + `engine/` tree hash `338d884a…` checked by `build.sh` |
| LibreOffice core (Collabora branch, co-26.04) | `engine/` of the same commit | same |
| POCO 1.15.4, zstd 1.6.0 and all other bundled libraries | `engine/download.lst` at that commit | SHA-256 in `download.lst` (engine fetch) |
| Android NDK / build-tools / platform / CMake | 29.0.14206865 / 37.0.0 / android-37.0 / 3.22.1 | `sdkmanager` (Google manifest checksums); cmdline-tools zip SHA-1 |
| Gradle wrapper distribution | gradle-9.5.0-all.zip | `distributionSha256Sum` added before use |

Why this pair: since 2026 Collabora keeps its LibreOffice core fork inside the
Online repository as `engine/` (Gerrit monorepo; the GitHub mirror is stale),
so one tag pins a core/Online pair that Collabora builds and releases together.
`cp-26.04.6-4` is the newest release tag on the stable `distro/collabora/co-26.04`
branch at the time of pinning; `main` is development. POCO and zstd are now
built by the engine for the Android ABI (no separate cross-build).

## Engine configuration (`config/autogen.input.in`)

Starts from upstream `distro-configs/CPAndroidAarch64` + `CPAndroidCommon`
(inlined so we can change it), with:

| Option | Why |
|---|---|
| `--without-java` | S-20 / S-106: no Java UNO, no Java scripting |
| `--disable-scripting` | S-07 / S-106: no Basic, BeanShell, JavaScript scripting providers; macros cannot run |
| `--disable-python`, `--disable-librelogo` | no Python scripting (already off for Android upstream) |
| `--without-webdav`, `--without-krb5`, `--without-gssapi` | no WebDAV/HTTP document access (S-08, S-100) |
| `--disable-pdfimport` | removes Poppler (GPL); Lockleaf has its own PDF viewer |
| `--disable-coinmp` | CoinMP is EPL-1.0 (not on the doc 03 allow-list); Calc solver not needed |
| `--with-vendor=Lockleaf` | no Collabora vendor string |
| dropped `INCLUDE:Langs` | UI languages need the separate translations repo; en-US only for the spike |
| `--enable-ccache-shared` | content-hashed compiler check so ccache survives fresh checkouts on CI |

Not available as options in this engine (Collabora removed them, nothing to
disable): online update (`--disable-online-update`), crash reporting
(`--disable-breakpad`), extension update. Runtime settings for p0-08b: macro
security level "very high" with no trusted locations, link updates "never",
no author name in the profile (S-105..S-107).

Online configure: `--enable-androidapp --with-android-abi=arm64-v8a
--disable-branding --with-app-name=Lockleaf --with-vendor=Lockleaf`. Feedback,
welcome, infobar and help URLs are empty by default (features off).

Browser UI patches (S4 prep, `patches/online/0004`-`0008`, each with a
description at its top) remove the remote services and rebrand the UI; see the
table below. Collabora has no build switch for the AI assistant, Zotero, eID
Easy or the Help-menu links, so they are left out of the Android `bundle.js`
(0004) and turned off at their gates (0005, 0006); the integrator settings
dialog is not built for Android. `build.sh` packages only what the app page
loads (as upstream's own install step does: no per-module `src/` copies except
the two workers, no server test/admin pages, no separate `l10n-all.js`) and
then **fails the build** if the shipped `assets/dist`:

- contains a removed endpoint anywhere (case-insensitive: AI provider APIs
  incl. `api.openai.com`, `api.mistral.ai`, `api.groq.com`, `together.xyz`;
  `zotero.org`, `eideasy.com`, `collaboraoffice.*`, `collaboraonline.com`,
  `libreoffice.org`, `documentfoundation.org`; CSS comments ignored),
- names the vendor or a removed service in UI text (`Collabora`, `LibreOffice`,
  `Zotero`, `eID Easy`, `OpenAI`, `Mistral`, `Groq`, `Together AI`,
  `Anthropic`), checked in every string literal of every script with the
  TypeScript parser (`scripts/check-ui-strings.js`; identifiers such as
  `zoteroaddnote` and comments are not UI text) and in the HTML text,
- has a file named like a vendor logo (`*collabora*`, `*libreoffice*`).

Licence, copyright, credits and notice files are exempt.

## Network features found (status)

| Feature | Where | Status |
|---|---|---|
| Online help links (`help.collaboraoffice.com`) | browser UI | **off**: `--with-help-url` not set, help buttons hidden |
| User feedback popup | browser UI, `FEEDBACK_URL` | **off**: empty URL |
| Welcome / release-notes slideshow | browser UI, `WELCOME_URL` | **off**: empty URL; local `welcome.svg` only |
| Infobar (remote banner) | browser UI, `INFOBAR_URL` | **off**: empty URL |
| About / product info link (`INFO_URL`, default collaboraoffice.org) | browser UI about dialog | **removed** (patches 0006, 0007): no product link, git hash and server id are plain text, heading "Lockleaf"; version and licence link stay. Lockleaf's own About replaces it later |
| AI assistant / AI chat sidebar (OpenAI, Mistral, Groq, Together endpoints) | `Control.AIChatSidebar.ts`, `Notebookbar.AIAssistantTab.ts` | **removed** (patches 0004, 0005): not in `bundle.js`, gates return false; the provider list lives only in the integrator settings dialog, which is not built for Android. The kit's AI session (`wsd/AIChatSession.cpp`) is not compiled for Android upstream |
| Zotero citations (`api.zotero.org`) | `Control.Zotero.js`, Writer References tab | **removed** (0004, 0005): not in `bundle.js`, `zoteroEnabled=false`, menu and tab entries hidden |
| Electronic signature (eID Easy, `id.eideasy.com`) | `Control.ESignature.ts` | **removed** (0004, 0005): not in `bundle.js`, no popup message handling. Local certificate signing (engine, NSS) stays |
| WOPI / server connection, document sharing, remote templates | `Map.WOPI.js`, `ServerConnectionService.ts` | **reduced** (0004-0007): the app page's CSP allows no `https:`/`wss:` connections or `https:` frames; integrator settings dialog, server audit dialog, cloud provider list download (`pkgs.collaboraoffice.com`) removed. `Map.WOPI.js` stays (document properties and the fake-socket path need it). Still to do in the Lockleaf shell: WebView request intercept (S-100) |
| Help menu / Help tab: Forum, Report an issue, Latest Updates, Send Feedback, Server audit | browser UI | **removed** (0006); keyboard shortcuts and the bundled User Manual stay |
| Calc "Help on this error" (`help.collaboraoffice.com`), presenter console Help (`collaboraonline.com`), FAQ / proxy documentation links | browser UI | **removed** (0006) |
| Content-control picture from a web URL (`pictureurl`) | kit `ChildSession.cpp` | **refused in the app build** (0007); the engine would download it |
| Vendor names and logo in the UI (product-name fallbacks, backstage header and logo, translations naming the vendor) | browser UI | **rebranded** (0008): "Lockleaf"; licence / copyright texts unchanged. Engine-side strings (dialog titles from core) are rewritten to the product name in the browser |
| "Rate this app" (Play Store / web link) | `android/lib/.../RateAppController.java` | **not used**: Lockleaf does not use Collabora's Java activity; drop |
| Hyperlink clicks open external browser (`HYPERLINK` message) | `LOActivity.java` | **not used** (our own bridge, S-101); our bridge must not open URLs |
| WebView remote debugging | `LOActivity.java`, `SlideShowActivity.java` | debug-only in our shell (S-102) |
| R8 keep-annotations from `storage.googleapis.com` | `android/build.gradle` | build-time only |
| WebDAV / CMIS / HTTP UCB in core | engine | **off** (`--without-webdav`; CMIS off on Android) |
| Linked images / OLE / DDE / external data | engine | runtime config in p0-08b (S-107) |
| Online update check, crash reporter | engine | **not built** (no such options in this engine) |

## Sizes

Release `engine-v0.1-39b24a4` (arm64-v8a, stripped; from the build's `SIZES.md`):

| Item | Size |
|---|---:|
| `liblo-native-code.so` (LibreOffice core, all filters) | 179.8 MiB |
| `libandroidapp.so` (Collabora kit) | 7.2 MiB |
| NSS / NSPR / SQLite / libc++ `.so` files | 8.2 MiB |
| **Native libraries total** | **195.2 MiB** |
| Web UI (`assets/dist`; `bundle.js` 12.1 MiB, `l10n-all.js` 8.0 MiB) | 50.7 MiB |
| Engine data (`assets/share`: filters, config, icons, dictionaries) | 32.6 MiB |
| Fonts | 9.7 MiB |
| Other assets | 3.4 MiB |
| **Uncompressed total (on the phone)** | **292.1 MiB** |
| **Release zip (estimate of the download)** | **111.1 MiB** |

Download estimate is within the 150 MB `:office` module budget (doc 08). Trimming candidates for later: unused import filters in `liblo-native-code.so` (Visio, CorelDraw, Publisher, PageMaker, QuarkXPress, FreeHand, Apple iWork, e-book), `SANE`, `IODBC`, `DBCONNECTIVITY`, `AVMEDIA`; non-English strings in `l10n-all.js`; the Vintage and other presentation templates.

## Build time, runs, peak disk / RAM

- Cold build (empty cache): 1 h 30 min in one run (run 4), 4-core `ubuntu-24.04` runner, 109 GB free disk.
- Rebuild with a warm ccache after a patch change: **13 min 54 s** (run 8).
- Peak disk / RAM: in each run's `build-logs` artifact.

## Licences of bundled components

Pending the build's `LICENSE.html`; known up front:

- Collabora Online (browser UI, kit, Android lib): MPL-2.0.
- LibreOffice core (engine): MPL-2.0; some older files dual MPL/LGPL-3.0+
  (`COPYING.LGPL` in the tree) — usable under MPL.
- POCO: BSL-1.0. zstd: BSD-3-Clause. NSS/NSPR: MPL-2.0. SQLite: public domain.
- Poppler (GPL): **excluded** (`--disable-pdfimport`). CoinMP (EPL-1.0): **excluded**.
- To check from the build: hunspell / hyphen / graphite (tri-licence, pick MPL),
  cairo (LGPL-2.1 or MPL-1.1, pick MPL), liblangtag (LGPL-3 or MPL-2.0),
  redland/raptor/rasqal (LGPL-2.1 or Apache-2.0), librevenge & import filters
  (MPL-2.0 / LGPL), freetype (FTL or GPL-2, pick FTL), fonts (OFL-1.1;
  EmojiOne CC-BY-4.0), spelling dictionaries (dict-en/de/es/fr/pt-BR: mixed,
  some GPL/LGPL options — review before shipping).

## Problems and fixes (CI attempts)

| # | Run | Failed at | Cause | Fix |
|---|---|---|---|---|
| 1 | [48830786921](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48830786921) | host tool check, 3 min | script looked for a `libtool` binary; Ubuntu's libtool package only has `libtoolize` | check `libtoolize` |
| 2 | [48831493985](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48831493985) | engine `make`, external NSS, 17 min | NSPR's configure sees host == target (both `aarch64-unknown-linux-android`, because the engine passes autoconf-style `--host`), so `HOST_CC` defaults to the NDK clang; NSPR's host helper `config/now` is built for Android and cannot run on the build machine (`now: Syntax error: "(" unexpected`, then `coreconf/rules.mk:183: *** multiple target patterns`). (The `../configure: line 3258: -E: command not found` line comes from upstream's `nss-android.patch.1` writing `CPP="$CC" -E`; harmless.) | export `HOST_CC=gcc HOST_CFLAGS=-O2` for the engine build |
| 3 | [48835152334](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48835152334) | engine `make`, external NSS, 17 min | `HOST_CC` was not the problem: the `now: Syntax error` lines are NSPR's build-time stamp program (always built for the target, failure is harmless). The real error: NSS `coreconf/rules.mk` collects object lists with `$(shell $(MAKE) get_objs)`; with Ubuntu's GNU make 4.3 the engine's NSS rule is not marked recursive (`+`) so the jobserver fds are closed, every nested make prints `make[6]: warning: jobserver unavailable ...`, and that text lands in `SUB_SHLOBJS` (`*** multiple target patterns`). | build pinned GNU make 4.4.1 (fifo jobserver; SHA-256 checked) and use it for the whole build; plus `patches/online/0001-nss-pass-jobserver-to-coreconf-make.patch` (adds `+` to the NSS rule, as the Linux branch already has). `HOST_CC=gcc` kept (harmless). |
| 4 | [48838771597](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48838771597) | **succeeded** in 1 h 30 min (one run; release `engine-v0.1-ad0f548`) | but the configuration check showed `CURL`, `LIBCMIS` (CMIS network document access) and `COINMP` (EPL-1.0) still built: the Android block of `engine/configure.ac` forces `enable_coinmp=yes`, and curl/libcmis are on by default | add `--disable-curl --disable-libcmis --disable-python-compute`; `patches/online/0002-engine-allow-disable-coinmp-on-android.patch`; `build.sh` now fails if `BUILD_TYPE` contains SCRIPTING, PYTHON, JAVA, CURL, LIBCMIS, COINMP, LPSOLVE or POPPLER. Release `engine-v0.1-ad0f548` is superseded (contains curl, libcmis and CoinMP). |
| 5 | [48855954632](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48855954632) | GNU make download, 13 min | `ftp.gnu.org` unreachable from the runner (connect timeouts) | try `ftpmirror.gnu.org`, `mirrors.kernel.org`, then `ftp.gnu.org`, each with connect/max timeouts; same pinned SHA-256 |
| 6 | [48955593955](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48955593955) | engine `make`, 9 min | `--disable-curl` is not supported on Android in this engine: `svl/Library_svl.mk` (for ANDROID) and `uui/Library_uui.mk` link the curl external unconditionally (`*** Library/libsvllo.a Library/libuuilo.a depend(s) on package curl which does not exist`) | keep curl (listed under network features: needs source patches in svl/uui and the curl users to remove); keep `--disable-libcmis`; guard no longer rejects CURL |
| 7 | [48956719422](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48956719422) | engine link of `liblo-native-code.so`, 67 min | `engine/bin/lo-all-static-libs` lists the CoinMP static libraries for Android unconditionally, so with CoinMP disabled the link asks for `coinmp/Cbc/src/.libs/*.a` | `patches/online/0003-engine-android-link-coinmp-only-if-enabled.patch` (only list them when `ENABLE_COINMP` is set) |
| 8 | [48963336376](https://github.com/reddy0852/lockleaf-office-engine/actions/runs/48963336376) | **succeeded** in 13 min 54 s (warm cache) | | release **`engine-v0.1-39b24a4`**: CoinMP, libcmis, Java, Python, scripting and Poppler off (checked in `engine-config-summary.txt`); curl stays (run 6) |
