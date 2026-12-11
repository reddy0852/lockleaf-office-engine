# lockleaf-office-engine

Reproducible build of the office editing engine used by **Lockleaf**, a free,
offline, privacy-first document app for Android. The engine is the open-source
Collabora Online mobile code (its Android library and browser editor UI) on top
of Collabora's branch of LibreOffice core, built for `arm64-v8a` with Java,
Python, macro scripting, WebDAV and PDF import (Poppler) turned off.

This repository holds only scripts, pins, patches and results. It contains no
upstream source and no build output; builds run on free GitHub Actions Linux
runners and finished builds are published as GitHub Releases.

**Not affiliated with, endorsed by or sponsored by Collabora Productivity Ltd.
or The Document Foundation.** "Collabora", "Collabora Online", "LibreOffice" and
related names are trademarks of their owners and are used here only to say
where the source code comes from. They are not the name of this project or of
any product built from it.

## Contents

| Path | What |
|---|---|
| `VERSIONS` | Pinned source tag and commit, Android SDK/NDK versions, checksums |
| `config/autogen.input.in` | LibreOffice core (engine) configure options |
| `patches/online/*.patch` | Our changes to the upstream tree, applied by the build script |
| `scripts/build.sh` | The whole build, on CI or any Ubuntu 24.04 machine |
| `.github/workflows/build.yml` | CI: build, continue across runs with ccache, publish a release |
| `tools/fetch-office-engine.ps1` | Downloads a release, checks SHA-256 and extracts it |
| `RESULT.md` | Measured sizes, build times, licences, network features, problems |

## Reproduce

On Ubuntu 24.04 x86_64 with about 60 GB free disk, 16 GB RAM, Node.js 20+ and
JDK 17+:

```bash
git clone https://github.com/reddy0852/lockleaf-office-engine
cd lockleaf-office-engine
INSTALL_DEPS=1 bash scripts/build.sh          # all steps
# or step by step: deps | sdk | fetch | engine | app | package
```

The script downloads the Android command-line tools (SHA-1 checked against
Google's manifest), installs the pinned NDK/SDK packages with `sdkmanager`,
fetches the pinned Collabora Online monorepo tag and refuses to continue unless
the commit and the `engine/` tree hash match `VERSIONS`. External libraries are
fetched by the engine's own build and checked against the SHA-256 sums in its
`download.lst`. Output: `_work/out/lockleaf-office-engine-arm64-v8a.zip`,
`SHA256SUMS` and `SIZES.md`.

On CI a cold build takes longer than the 6-hour job limit. The job stops the
build after 300 minutes, saves the compiler cache (ccache) and dispatches a
follow-up run that continues from the cache, up to three times. A release
`engine-v0.1-<commit>` is published only when a build completes.

## Licence

The build scripts and other files in this repository are under the
[Mozilla Public License 2.0](LICENSE). The engine built from them is
MPL-2.0 upstream code (with some files under other licences listed in the
licence files shipped inside each release zip, see `RESULT.md`).
