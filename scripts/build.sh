#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.
#
# Builds the office engine for Lockleaf (one Android ABI per run, see
# ANDROID_ABIS in VERSIONS): the Collabora fork of
# LibreOffice core ("engine"), then the Collabora Online Android library with
# its browser UI, and packages the result.
#
# Usage: scripts/build.sh [all|deps|sdk|fetch|engine|app|package]
#
# Environment:
#   ANDROID_ABI=<abi>     arm64-v8a (default) or x86_64; one ABI per WORK dir
#   WORK=<dir>            work directory (default: <repo>/_work)
#   INSTALL_DEPS=1        apt-get install the host packages (needs sudo)
#   BUILD_DEADLINE=<epoch seconds>  stop the engine/app build cleanly before
#                         this time and exit 75, so CI can save ccache and
#                         continue in the next run (0 = no deadline)
#   CCACHE_MAXSIZE        ccache size limit (default 5G)
#
# Exit codes: 0 = done, 75 = stopped at the deadline (re-run to continue),
# anything else = failure.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../VERSIONS
source "$ROOT/VERSIONS"

ANDROID_ABI=${ANDROID_ABI:-arm64-v8a}
case " $ANDROID_ABIS " in *" $ANDROID_ABI "*) ;; *) echo "ERROR: ANDROID_ABI=$ANDROID_ABI not in ANDROID_ABIS ($ANDROID_ABIS)" >&2; exit 1;; esac
case "$ANDROID_ABI" in
  arm64-v8a) ENGINE_HOST=aarch64-linux-android ;;
  x86_64)    ENGINE_HOST=x86_64-linux-android ;;
esac

WORK=${WORK:-$ROOT/_work}
SRC=$WORK/src
SDK=$WORK/android-sdk
NDK=$SDK/ndk/$ANDROID_NDK
TARBALLS=$WORK/tarballs
OUT=$WORK/out
LOGS=$WORK/logs
BUILD_DEADLINE=${BUILD_DEADLINE:-0}
export CCACHE_DIR=${CCACHE_DIR:-$WORK/ccache}
export CCACHE_MAXSIZE=${CCACHE_MAXSIZE:-5G}
export ANDROID_HOME=$SDK ANDROID_SDK_ROOT=$SDK ANDROID_NDK_ROOT=$NDK
export GRADLE_USER_HOME=${GRADLE_USER_HOME:-$WORK/gradle-home}

mkdir -p "$WORK" "$TARBALLS" "$OUT" "$LOGS" "$CCACHE_DIR"

log() { printf '\n=== [%s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- resources
# Sample disk and RAM use every 20 s; keep the peaks in $LOGS/peak.txt.
# Disk = growth of used space on the work filesystem since the script started.
start_sampler() {
  local base
  base=$(df -Pm "$WORK" | awk 'NR==2{print $3}')
  (
    peak_disk=0; peak_mem=0
    [ -f "$LOGS/peak.txt" ] && . "$LOGS/peak.txt" 2>/dev/null || true
    while true; do
      d=$(( $(df -Pm "$WORK" | awk 'NR==2{print $3}') - base ))
      m=$(free -m | awk '/^Mem:/{print $3}')
      [ "${d:-0}" -gt "$peak_disk" ] && peak_disk=$d
      [ "${m:-0}" -gt "$peak_mem" ] && peak_mem=$m
      printf 'peak_disk=%s\npeak_mem=%s\n' "$peak_disk" "$peak_mem" > "$LOGS/peak.txt.tmp"
      mv "$LOGS/peak.txt.tmp" "$LOGS/peak.txt"
      sleep 20
    done
  ) &
  SAMPLER_PID=$!
}
stop_sampler() { [ -n "${SAMPLER_PID:-}" ] && kill "$SAMPLER_PID" 2>/dev/null || true; }

timing() { echo "$1 $2s" >> "$LOGS/timings.txt"; }

# Run a command, stopping it at BUILD_DEADLINE. Returns 75 if the deadline hit.
run_until_deadline() {
  if [ "$BUILD_DEADLINE" = 0 ]; then
    "$@"
    return
  fi
  local left=$(( BUILD_DEADLINE - $(date +%s) ))
  if [ "$left" -le 60 ]; then
    echo "Deadline reached before starting: $*"
    return 75
  fi
  echo "Time left before deadline: $(( left / 60 )) min"
  local rc=0
  timeout --signal=TERM --kill-after=120 "$left" "$@" || rc=$?
  if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then
    echo "Stopped at the deadline; re-run to continue (ccache keeps the work)."
    return 75
  fi
  return "$rc"
}

# ---------------------------------------------------------------- deps
step_deps() {
  if [ "${INSTALL_DEPS:-0}" = 1 ]; then
    log "Installing host packages"
    sudo apt-get update -qq
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      autoconf automake bison build-essential ccache cmake curl flex gettext git gperf \
      libtool make meson nasm ninja-build patch perl pkgconf python3 python3-dev \
      python3-lxml python3-polib python3-setuptools unzip uuid-dev wget xsltproc \
      libxml2-utils zip libfontconfig-dev libfreetype-dev libexpat1-dev zlib1g-dev \
      libssl-dev libcups2-dev libnss3-dev libkrb5-dev libltdl-dev
  fi
  for t in git make gcc g++ ccache curl unzip zip python3 perl bison flex gperf autoconf \
           automake libtoolize pkg-config node npm java sha1sum sha256sum; do
    command -v "$t" >/dev/null || die "missing host tool: $t (set INSTALL_DEPS=1 on Ubuntu)"
  done
  local nodev javav
  nodev=$(node -p 'process.versions.node.split(".")[0]')
  [ "$nodev" -ge 20 ] || die "node >= 20 required (found $nodev)"
  javav=$(java -version 2>&1 | awk -F'"' '/version/{print $2}' | cut -d. -f1)
  [ "$javav" -ge 17 ] || die "JDK >= 17 required for Gradle (found $javav)"
  ccache --max-size="$CCACHE_MAXSIZE" >/dev/null
  # Fresh checkouts have new mtimes on every run; don't let that defeat the cache.
  ccache --set-config=sloppiness=time_macros,include_file_mtime,include_file_ctime >/dev/null
  ccache --set-config=compression=true >/dev/null
  ccache -z >/dev/null
}

# ---------------------------------------------------------------- make
step_make() {
  local prefix=$WORK/tools/make-4.4.1
  if [ ! -x "$prefix/bin/make" ]; then
    log "Building GNU make 4.4.1"
    local tgz=$WORK/tools/make-4.4.1.tar.gz
    mkdir -p "$WORK/tools"
    local u ok=""
    for u in $GNU_MAKE_URLS; do
      if curl -fsSL --connect-timeout 20 --max-time 300 --retry 2 -o "$tgz" "$u"          && echo "$GNU_MAKE_SHA256  $tgz" | sha256sum -c -; then ok=1; break; fi
      echo "download or checksum failed: $u"
    done
    [ -n "$ok" ] || die "could not fetch GNU make 4.4.1 with the pinned SHA-256"
    rm -rf "$WORK/tools/make-src"; mkdir -p "$WORK/tools/make-src"
    tar -xzf "$tgz" -C "$WORK/tools/make-src" --strip-components=1
    (cd "$WORK/tools/make-src" && ./configure -q --prefix="$prefix" --without-guile && ./build.sh >/dev/null && ./make install >/dev/null)
    rm -rf "$WORK/tools/make-src" "$tgz"
  fi
  export PATH="$prefix/bin:$PATH"
  make --version | head -1
}

# ---------------------------------------------------------------- sdk
step_sdk() {
  if [ -f "$NDK/source.properties" ] && [ -d "$SDK/platforms/$ANDROID_PLATFORM" ] \
     && [ -d "$SDK/build-tools/$ANDROID_BUILD_TOOLS" ] && [ -d "$SDK/cmake/$ANDROID_CMAKE" ]; then
    log "Android SDK/NDK already present"
    return
  fi
  log "Installing Android command-line tools and SDK packages"
  local zip=$WORK/cmdline-tools.zip
  curl -fsSL --retry 3 -o "$zip" "$CMDLINE_TOOLS_URL"
  echo "$CMDLINE_TOOLS_SHA1  $zip" | sha1sum -c -
  rm -rf "$SDK/cmdline-tools"
  mkdir -p "$SDK/cmdline-tools"
  unzip -q "$zip" -d "$SDK/cmdline-tools"
  mv "$SDK/cmdline-tools/cmdline-tools" "$SDK/cmdline-tools/latest"
  rm -f "$zip"
  local sm=$SDK/cmdline-tools/latest/bin/sdkmanager
  yes | "$sm" --sdk_root="$SDK" --licenses >/dev/null || true
  "$sm" --sdk_root="$SDK" --install \
    "ndk;$ANDROID_NDK" "platforms;$ANDROID_PLATFORM" "build-tools;$ANDROID_BUILD_TOOLS" \
    "cmake;$ANDROID_CMAKE" "platform-tools" | grep -v '^\[' || true
  [ -f "$NDK/source.properties" ] || die "NDK $ANDROID_NDK not installed"
}

# ---------------------------------------------------------------- fetch
step_fetch() {
  if [ ! -d "$SRC/.git" ]; then
    log "Fetching $COOL_REPO $COOL_TAG (shallow)"
    git init -q "$SRC"
    git -C "$SRC" remote add origin "$COOL_REPO"
    git -C "$SRC" -c protocol.version=2 fetch --depth 1 --no-tags origin \
      "refs/tags/$COOL_TAG:refs/tags/$COOL_TAG"
    git -C "$SRC" -c advice.detachedHead=false checkout -q "$COOL_TAG^{commit}"
  fi
  local head tree
  head=$(git -C "$SRC" rev-parse HEAD)
  [ "$head" = "$COOL_COMMIT" ] || die "source commit $head != pinned $COOL_COMMIT"
  tree=$(git -C "$SRC" rev-parse HEAD:engine)
  [ "$tree" = "$ENGINE_TREE" ] || die "engine tree $tree != pinned $ENGINE_TREE"
  echo "Verified $COOL_TAG = $COOL_COMMIT (engine tree $ENGINE_TREE)"
  # One source/build tree per ABI: the Online configure is not redone on change.
  if [ -f "$SRC/.lockleaf-abi" ] && [ "$(cat "$SRC/.lockleaf-abi")" != "$ANDROID_ABI" ]; then
    die "$SRC was built for $(cat "$SRC/.lockleaf-abi"); use a separate WORK for $ANDROID_ABI"
  fi
  echo "$ANDROID_ABI" > "$SRC/.lockleaf-abi"

  # Our patches, applied once (idempotent). A patch that neither applies
  # cleanly nor is already applied stops the build.
  local p
  for p in "$ROOT"/patches/online/*.patch; do
    [ -e "$p" ] || continue
    if git -C "$SRC" apply --reverse --check "$p" 2>/dev/null; then
      echo "already applied: $(basename "$p")"
    elif git -C "$SRC" apply --check "$p"; then
      echo "applying: $(basename "$p")"
      git -C "$SRC" apply "$p"
    else
      die "patch does not apply cleanly to $COOL_TAG: $(basename "$p")"
    fi
  done
}

# ---------------------------------------------------------------- engine
step_engine() {
  local eng=$SRC/engine t0=$SECONDS
  local input
  input=$(sed -e "s|@HOST@|$ENGINE_HOST|" -e "s|@NDK@|$NDK|" -e "s|@SDK@|$SDK|" -e "s|@TARBALLS@|$TARBALLS|" \
    "$ROOT/config/autogen.input.in")
  if [ ! -f "$eng/config_host.mk" ] || [ "$input" != "$(cat "$eng/autogen.input" 2>/dev/null)" ]; then
    log "Configuring engine (LibreOffice core)"
    printf '%s\n' "$input" > "$eng/autogen.input"
    (cd "$eng" && ./autogen.sh) 2>&1 | tee "$LOGS/engine-autogen.log"
  fi
  grep -E '^export (ENABLE_JAVA|DISABLE_SCRIPTING|ENABLE_PYTHON|ENABLE_PDFIMPORT|ENABLE_COINMP|WITH_WEBDAV|ENABLE_CURL|ENABLE_LIBCMIS|ENABLE_NSS|ANDROID_APP_ABI|BUILD_TYPE)=' \
    "$eng/config_host.mk" > "$LOGS/engine-config-summary.txt" || true
  # Guard (S-07, S-08, S-20, doc 03): refuse a configuration that would bundle
  # scripting, network clients or licences outside the allow-list.
  local bt bad=""
  bt=" $(sed -n 's/^export BUILD_TYPE=//p' "$eng/config_host.mk") "
  for f in SCRIPTING PYTHON PYTHON_COMPUTE JAVA LIBCMIS COINMP LPSOLVE POPPLER; do
    case "$bt" in *" $f "*) bad="$bad $f";; esac
  done
  [ -z "$bad" ] || die "engine configuration enables forbidden features:$bad"
  local abi
  abi=$(sed -n 's/^export ANDROID_APP_ABI=//p' "$eng/config_host.mk")
  [ "$abi" = "$ANDROID_ABI" ] || die "engine configured for ABI '$abi', expected $ANDROID_ABI"
  log "Building engine"
  # NSPR (inside the NSS external) is configured with host == target for Android,
  # so without HOST_CC it builds its host helper program config/now with the NDK
  # compiler and then cannot run it ("now: Syntax error"). Give it the build
  # machine's compiler.
  export HOST_CC=${HOST_CC:-gcc} HOST_CFLAGS=${HOST_CFLAGS:--O2} HOST_LDFLAGS=${HOST_LDFLAGS:-}
  set +e
  run_until_deadline make -C "$eng" 2>&1 | tee "$LOGS/engine-make.log" | grep --line-buffered -v -E '^\[(C|CXX|build) '
  local rc=${PIPESTATUS[0]}
  set -e
  timing engine $(( SECONDS - t0 ))
  ccache -s | tee "$LOGS/ccache-stats.txt" || true
  [ "$rc" = 0 ] || exit "$rc"
}

# ---------------------------------------------------------------- app
step_app() {
  local t0=$SECONDS rc
  local so=$SRC/engine/android/jniLibs/$ANDROID_ABI/liblo-native-code.so
  [ -f "$so" ] || die "engine output missing: $so"
  if [ ! -f "$SRC/config.status" ]; then
    log "Configuring Collabora Online (androidapp)"
    (cd "$SRC" && ./autogen.sh && ./configure --enable-androidapp \
        --with-android-abi="$ANDROID_ABI" --disable-branding \
        --with-app-name=Lockleaf --with-vendor=Lockleaf) 2>&1 | tee "$LOGS/online-configure.log"
  fi
  log "Building browser UI"
  set +e
  run_until_deadline make -C "$SRC" 2>&1 | tee "$LOGS/online-make.log"
  rc=${PIPESTATUS[0]}
  set -e
  [ "$rc" = 0 ] || exit "$rc"

  log "Building Android library (Gradle :lib:assembleRelease)"
  local wp=$SRC/android/gradle/wrapper/gradle-wrapper.properties
  grep -q '^distributionSha256Sum=' "$wp" || echo "distributionSha256Sum=$GRADLE_DIST_SHA256" >> "$wp"
  printf 'sdk.dir=%s\n' "$SDK" > "$SRC/android/local.properties"
  set +e
  (cd "$SRC/android" && run_until_deadline ./gradlew --no-daemon --console=plain \
      :lib:assembleRelease) 2>&1 | tee "$LOGS/gradle.log"
  rc=${PIPESTATUS[0]}
  set -e
  timing app $(( SECONDS - t0 ))
  [ "$rc" = 0 ] || exit "$rc"
}

# ---------------------------------------------------------------- package
human() { numfmt --to=iec-i --suffix=B --format='%.1f' "$1"; }

# Ship only what the app page loads, as upstream's install step does for its
# server (browser/Makefile.am EXCLUDES): the per-file compiler output under
# src/ (it holds every module, also the ones our patches leave out of
# bundle.js) except the two worker scripts loaded by URL, the server's test
# and admin pages, and l10n-all.js / l10n-settings.js (the app's translations
# are inside bundle.js; the settings dialog is not built, patch 0004).
prune_browser_ui() {
  local d=$1
  [ -f "$d/bundle.js" ] && [ -f "$d/cool.html" ] || die "browser UI missing in the AAR ($d)"
  find "$d/src" -type f ! -path "$d/src/app/TaskWorker.js" \
    ! -path "$d/src/layer/tile/CanvasTileUtils.js" -delete
  find "$d/src" -type d -empty -delete
  rm -rf "$d/admin"
  rm -f "$d"/debug.html "$d"/documents.html "$d"/framed.doc.html "$d"/framed.html \
    "$d"/load.doc.html "$d"/multidocs.html "$d"/wasm.html "$d"/cypress-multiuser.html \
    "$d"/*.tsbuildinfo "$d"/l10n-all.js "$d"/l10n-settings.js
  [ -f "$d/src/app/TaskWorker.js" ] || die "TaskWorker.js missing in the AAR"
}

# Guard (S-100, RESULT.md "Network features"): the shipped browser UI must not
# contain the removed remote services or the vendor's names. Licence and
# credits files are exempt. Prints every hit, then fails.
check_browser_ui() {
  local d=$1 bad=0 hosts names
  hosts='api\.openai\.com|api\.mistral\.ai|api\.groq\.com|api\.together\.xyz|together\.xyz|api\.anthropic\.com|openrouter\.ai|api\.deepseek\.com|api\.fireworks\.ai|generativelanguage\.googleapis\.com|zotero\.org|eideasy\.com|collaboraoffice\.(com|org)|collaboraonline\.com|github\.com/CollaboraOnline|libreoffice\.org|documentfoundation\.org'
  names='\bCollabora\b|\bLibreOffice|\bZotero|\beID ?Easy|\bOpenAI|\bMistral\b|\bGroq\b|\bTogether AI\b|\bAnthropic\b'
  local skip='(LICEN[CS]E|COPYING|CREDITS|NOTICE|THIRDPARTY)'
  log "Checking the browser UI for removed services and vendor names"
  # 1. Endpoints, anywhere (case-insensitive), CSS comments removed.
  local f hits
  while IFS= read -r -d '' f; do
    case "$(basename "$f")" in *.css) hits=$(perl -0777 -pe 's{/\*.*?\*/}{}gs' "$f" | grep -oiE "$hosts" | sort -u) ;;
                                *) hits=$(grep -aoiE "$hosts" "$f" | sort -u) ;; esac
    [ -z "$hits" ] || { echo "forbidden endpoint in ${f#"$d"/}: $(echo $hits)"; bad=1; }
  done < <(find "$d" -type f \( -name '*.js' -o -name '*.html' -o -name '*.css' -o -name '*.json' -o -name '*.svg' -o -name '*.txt' \) \
             -print0 | grep -zvE "/[^/]*$skip[^/]*$")
  # 2. Names in UI text: string literals of every script (comments and
  #    identifiers such as `zoteroaddnote` are not UI text), text of the HTML.
  find "$d" -type f -name '*.js' -print0 | xargs -0 node "$ROOT/scripts/check-ui-strings.js" \
    "$SRC/browser/node_modules/typescript" || bad=1
  while IFS= read -r -d '' f; do
    hits=$(perl -0777 -pe 's{<!--.*?-->}{}gs; s{<script\b.*?</script>}{}gis' "$f" | grep -oE "$names" | sort -u)
    [ -z "$hits" ] || { echo "vendor name in ${f#"$d"/}: $(echo $hits)"; bad=1; }
  done < <(find "$d" -type f -name '*.html' -print0)
  # 3. Logos.
  hits=$(find "$d" -type f \( -iname '*collabora*' -o -iname '*libreoffice*' \) | sed "s|^$d/||")
  [ -z "$hits" ] || { echo "vendor logo files: $(echo $hits)"; bad=1; }
  [ "$bad" = 0 ] || die "browser UI contains removed services or vendor names (see above)"
  echo "browser UI check passed"
}

step_package() {
  log "Packaging"
  local aar
  aar=$(ls "$SRC"/android/build/lib/outputs/aar/*release*.aar 2>/dev/null | head -1)
  [ -n "$aar" ] || die "no release AAR found under $SRC/android/build/lib/outputs/aar"
  local name=lockleaf-office-engine-$ANDROID_ABI
  local pkg=$OUT/$name
  rm -rf "$pkg" "$OUT/$name.zip" "$OUT/SHA256SUMS" "$OUT/SIZES-$ANDROID_ABI.md"
  mkdir -p "$pkg/aar" "$pkg/licenses"
  unzip -q "$aar" -d "$pkg/aar"
  prune_browser_ui "$pkg/aar/assets/dist"
  check_browser_ui "$pkg/aar/assets/dist"
  # Strip native libraries (the AAR keeps symbols; the APK build would strip them).
  local strip=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip
  find "$pkg/aar/jni" -name '*.so' -print0 | xargs -0 -r "$strip" --strip-unneeded
  # Licences and notices.
  cp "$SRC/COPYING" "$pkg/licenses/online-COPYING.txt"
  cp "$SRC/THIRDPARTYLICENSES" "$pkg/licenses/online-THIRDPARTYLICENSES.txt"
  [ -f "$SRC/engine/instdir/LICENSE.html" ] && cp "$SRC/engine/instdir/LICENSE.html" "$pkg/licenses/engine-LICENSE.html"
  [ -f "$SRC/engine/instdir/NOTICE" ] && cp "$SRC/engine/instdir/NOTICE" "$pkg/licenses/engine-NOTICE.txt"
  [ -f "$SRC/engine/instdir/CREDITS.fodt" ] && cp "$SRC/engine/instdir/CREDITS.fodt" "$pkg/licenses/engine-CREDITS.fodt"
  cp "$ROOT/VERSIONS" "$pkg/VERSIONS"
  cp "$LOGS/engine-config-summary.txt" "$pkg/engine-config-summary.txt" 2>/dev/null || true
  {
    echo "build_repo_commit=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "source_commit=$COOL_COMMIT"
    echo "android_abi=$ANDROID_ABI"
    echo "built_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "$pkg/BUILDINFO"

  # Sizes report.
  local r=$pkg/SIZES.md a=$pkg/aar/assets
  {
    echo "# Sizes ($ANDROID_ABI)"
    echo
    echo "| Item | Bytes | Size |"
    echo "|---|---:|---:|"
    find "$pkg/aar/jni" -name '*.so' -printf '%s %f\n' | sort -rn | while read -r s f; do
      echo "| jni/$f (stripped) | $s | $(human "$s") |"
    done
    local d s
    for d in dist unpack/user/fonts unpack/program unpack/share share program templates; do
      [ -d "$a/$d" ] || continue
      s=$(du -sb "$a/$d" | cut -f1)
      echo "| assets/$d | $s | $(human "$s") |"
    done
    s=$(du -sb "$a" | cut -f1);           echo "| assets total | $s | $(human "$s") |"
    s=$(du -sb "$pkg/aar/jni" | cut -f1); echo "| jni total | $s | $(human "$s") |"
    s=$(du -sb "$pkg/aar" | cut -f1);     echo "| AAR content total (uncompressed) | $s | $(human "$s") |"
  } > "$r"
  (cd "$OUT" && zip -9 -q -r "$name.zip" "$name")
  local z
  z=$(stat -c %s "$OUT/$name.zip")
  echo "| release zip (zip -9) | $z | $(human "$z") |" >> "$r"
  # Also record the unstripped engine library size.
  local u=$SRC/engine/android/obj/local/$ANDROID_ABI/liblo-native-code.so
  [ -f "$u" ] && echo "| liblo-native-code.so unstripped (not shipped) | $(stat -c %s "$u") | $(human "$(stat -c %s "$u")") |" >> "$r"
  cp "$r" "$OUT/SIZES-$ANDROID_ABI.md"
  (cd "$OUT" && sha256sum "$name.zip" > SHA256SUMS)
  cat "$r"; cat "$OUT/SHA256SUMS"
}

# ---------------------------------------------------------------- main
main() {
  local what=${1:-all}
  start_sampler
  trap stop_sampler EXIT
  local t0=$SECONDS
  case "$what" in
    deps) step_deps ;;
    sdk) step_sdk ;;
    fetch) step_fetch ;;
    engine) step_make; step_engine ;;
    app) step_make; step_app ;;
    package) step_make; step_package ;;
    all)
      step_deps
      step_make
      local t=$SECONDS; step_sdk; timing sdk $(( SECONDS - t ))
      t=$SECONDS; step_fetch; timing fetch $(( SECONDS - t ))
      step_engine
      step_app
      step_package
      ;;
    *) die "unknown step: $what" ;;
  esac
  timing "total-$what" $(( SECONDS - t0 ))
}

main "$@"
