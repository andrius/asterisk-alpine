# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Docker-based buildchain that compiles **multiple Asterisk lines** into signed
Alpine Linux apk packages using Alpine's native `abuild` tooling, and publishes
them to **Cloudsmith**.

The build matrix, not any single package, is the product. Ten lines are built
from ten independent APKBUILD directories under `packages/`:

| Line | pkgver | Tier | Arches |
|---|---|---|---|
| `24` | 24.0.0 | modern (newest LTS; apk spells a release candidate `-rc2` as `_rc2`) | x86_64, aarch64, armv7, armhf |
| `23` | 23.6.0 | modern (current) | x86_64, aarch64, armv7, armhf |
| `22` | 22.12.0 | modern (LTS) | x86_64, aarch64, armv7, armhf |
| `22-cert` | 22.8.0.6 | modern (certified) | x86_64, aarch64, armv7, armhf |
| `20` | 20.22.0 | modern | x86_64, aarch64 |
| `18` | 18.26.4 | legacy (EOL LTS) | x86_64, aarch64 |
| `16` | 16.30.1 | legacy (EOL LTS) | x86_64, aarch64 |
| `14` | 14.7.8 | frontier (best-effort) | x86_64 |
| `1.8` | 1.8.32.3 | ancient | x86_64 |
| `1.6` | 1.6.2.24 | ancient | x86_64 |
| `git` | 25.0.0_git<date> | master snapshot (best-effort) | x86_64, aarch64 |

Base is **Alpine 3.25** (`ALPINE_VERSION` defaults to `STABLE` from
`buildchain/alpine-bases.env`). The newest lines (22, 23, git) are additionally
built against **Alpine edge** as a canary.

> Each line is self-contained: its own `APKBUILD`, its own musl patch set, its
> own subpackage split. Patch drift between lines is expected and normal - do
> not try to unify them.

## What we support: Asterisk versions, not Alpine releases

Owner's rule (2026-12-26), the same as in `andrius/asterisk`:

1. **Newest release of every Asterisk line, and only that one.** When 22.12.0
   comes out, 22.11.0 is dropped.
2. **Alpine is secondary.** Every line is built on the newest stable Alpine
   (`STABLE`).
3. **An older Alpine is used for one reason only:** a line does not compile or
   does not work on the newest one. That line, and no other, goes to
   `PREVIOUS_LINES` in `buildchain/alpine-bases.env` and is built on `PREVIOUS`.

Do not add or keep an Alpine release because it is still supported upstream.
`edge` is an early check of the next release, not an extra supported system.

## Environment Setup

Run all commands from the repository root. Builds run inside the isolated
Alpine builder containers; nothing is compiled on the host.

## Architecture

### Build flow

1. **Builder containers** (`docker/builder.Dockerfile`, one compose service per
   line: `builder-20`, `builder-23`, `builder-1.6`, `builder-git`,
   `builder-22-edge`, ...). Alpine base + `alpine-sdk`/`abuild`, running as the
   non-root `builder` user (an abuild requirement).

2. **APKBUILD processing** (`packages/<line>/APKBUILD`). Each builds a core
   package plus its subpackage split (codecs, DB connectors, sounds, `-dev`,
   `-doc`, ...) from one source tarball, applying that line's musl patches.

3. **Signing.** `abuild` signs with the RSA key in `keys/` (`make init-keys`
   generates it). `keys/*.rsa` is gitignored - never commit a private key.

4. **Local repository** (`repository/v3.25/main/<arch>/` plus `noarch/`).
   `apk` 3.x fetches noarch packages from `<repo>/noarch/`, so that tree must
   exist or noarch installs 404.

### Volume mounts (per builder service)

```
./packages/<line> → /home/builder/main/asterisk   (APKBUILD + patches)
./repository      → /home/builder/packages        (output APKs)
./keys            → /home/builder/.abuild         (signing keys)
./scripts         → /home/builder/scripts         (ro)
```

## Common Commands

### Per line (the normal path)

```bash
make build-23           # build one line (also: build-22, build-20, build-1.6, build-git, ...)
make test-23            # install the built apk in a container and verify asterisk -V
make shell-23           # shell inside that line's builder
make validate-23        # APKBUILD syntax check (only 22 and 23 have this)
make list               # show the build list with per-line status notes
make help               # all targets
```

`build-<line>`, `test-<line>` and `shell-<line>` exist for every line;
`validate-<line>` only for 22 and 23.

**`buildchain/versions.mk`** lists line, version, Alpine base, and a per-line
status note (which subpackages are omitted, which patches a line needs, module
counts for the ancient lines). `make list` renders it. Its status notes are the
best summary of *why* a line looks the way it does.

> **It is hand-maintained, except for the `git` row**, which
> `build-git-daily.yml` rewrites with every new pin. `scripts/discover-releases.sh`
> bumps `packages/<line>/APKBUILD` only, so the other rows fall behind until
> someone edits them. **The APKBUILDs are the source of truth for versions**;
> `versions.mk` is a status/display file. One mismatch is *not* drift: `22-cert`
> is `22.8-cert6` here (upstream naming) but `22.8.0.6` as a pkgver
> (apk-sortable).

### Groups

```bash
make build-modern       # 20 + 22 + 22-cert + 23 + 24
make build-full         # modern + 18 + 16 + git
make test-all           # smoke-test every green line
```

`build-full` deliberately excludes `14`, `1.8`, `1.6` - build those explicitly.

### Alpine edge

```bash
make build-23 ALPINE_VERSION=edge
```

`ALPINE_VERSION` selects the repo dir (`v3.25` or `edge`) and the image tag.

### Keys, index, cleanup

```bash
make init-keys          # generate the RSA signing key (once)
make repo-index         # regenerate APKINDEX.tar.gz
make clean              # remove src/ and pkg/ build artifacts
make clean-all          # also remove keys
```

### Smoke tests

`scripts/test-run.sh` installs the freshly built apk from the local repo
(`--repository /repo` + an exact `=<ver>-r0` pin) and asserts `asterisk -V`.
`SMOKE_LEVEL` is `full` natively and `version` under emulation - QEMU cannot
reliably run the daemon for 32-bit ARM, so those legs check the version only.
Certified builds report `certified-22.8-certN` rather than the pkgver, so
`test-22-cert` runs with `RELAXED=1`; `test-1.6`, `test-1.8` and `test-git` do
too.

### Single-line convenience path

`make build` (= `build-docker` + `init-keys` + `build-packages` + `repo-index`)
carries one line end to end. It defaults to line 20; override with
`M0_LINE=<line>`. The announced version is read from that line's APKBUILD, and
`repo-index` honours `ALPINE_VERSION`, so `ALPINE_VERSION=edge` works here too.

Prefer the per-line targets above when you know which line you want - this path
exists because it predates them.

## Publishing (CI, not `make`)

Packages are published to **Cloudsmith** (`asterisk/alpine`) by GitHub Actions -
the local `make` flow only produces a local `repository/` tree.

- `ci.yml` - reads publish bases (`STABLE` / `PREVIOUS`) from
  `buildchain/alpine-bases.env`. Modern tier on push/PR; full tier
  weekly (Mon) and on dispatch. Ancient 1.6/1.8 gate every run (x86_64).
- `build-edge.yml` - `alpine_version: edge`, daily canary. `allow_fail` for `git`
  only; `publish` still ships the lines that did build.
- `build-git-daily.yml` - daily; skips when upstream `master` still matches the
  `_gitrev` pinned in `packages/git/APKBUILD`, then commits the new pin.
- `discover-releases.yml` - daily upstream poll, opens a version-bump PR.
- `_build.yml` / `_publish.yml` - reusable workflows both callers share.

Cloudsmith owns indexing, signing (its own key, fingerprint
`25B0C9A992BE0CEF`), CDN and retention. Distributions: `alpine/v3.25`
and `alpine/edge`; `alpine/v3.24` stays online but gets no new packages. Publishing uses `--republish`; without it, re-runs create failed
duplicate uploads that shadow the completed copies and every download 404s.

### APKINDEX sentinel (zzz-apkindex-sentinel)

Cloudsmith's generated `APKINDEX.tar.gz` ends with NO trailing newline, and
apk-tools 3 (3.0.9 on alpine 3.24, 3.0.11 on 3.25 / edge) silently drops the LAST record of such an
index. Records sort by name ascending, then version descending, so without a
countermeasure the hidden record is a real package (asterisk-srtp 14.7.8-r1,
2026-12-09 - pinned installs of it failed). The fix is an empty noarch package,
`zzz-apkindex-sentinel`, that sorts after every `asterisk-*` name and therefore
absorbs the drop; it lives in `buildchain/index-sentinel/` (not `packages/`, so
the release-detection loops over `packages/*/APKBUILD` never see it) and is
never meant to be installed. `_publish.yml` runs
`scripts/check-index-sentinel.sh` per distribution: exit 0 (safe / sentinel
present) pushes nothing, exit 2 (index unfetchable or unreadable) fails the
publish, exit 1 (a real package hidden) builds and pushes the sentinel once,
then polls the checker until it is visible.

> GitHub Pages (`apk.andrius.mobi`, `abuild`-signed) was the previous registry;
> retired 2026-07 in favour of Cloudsmith.

### CI secrets

- `CLOUDSMITH_API_KEY` - required; pushes to Cloudsmith.
- `ABUILD_PRIVATE_KEY`, `ABUILD_KEY_NAME` - sign packages during the build.
- `BLOG_DISPATCH_TOKEN` - notifies the andrius.mobi timeline (fine-grained PAT,
  `andrius/blog` Contents read and write; same token as in `andrius/asterisk`).
- `RELEASE_BOT_APP_ID`, `RELEASE_BOT_PRIVATE_KEY` - the
  `asterisk-release-automation` GitHub App (App ID 2143908), shared with
  `andrius/asterisk` and installed on both repos. `discover-releases.yml` and
  `discover-alpine.yml` push and open PRs with its token: `GITHUB_TOKEN` may not
  open PRs here, and PRs it opens would not trigger `ci.yml`. `notify-consumer`
  mints a token scoped to `andrius/asterisk` to send `alpine-published`; it
  replaced the `ASTERISK_DISPATCH_TOKEN` PAT. Each repo holds its own App
  private key (this one was generated 2026-10-10; `andrius/asterisk` keeps its
  older key), so a key is rotated per repo and deleting one on the App page
  breaks only the repo that uses it.
- `TELEGRAM_BOT_TOKEN`, `TELEGRAM_ALERT_CHAT_ID` - failure alerts: a failed
  scheduled run posts to the private alert chat through `_notify-failure.yml`;
  both skipped when unset. The chat is separate from `vars.TELEGRAM_CHAT_ID`
  (the public release channel). The bot token is also what
  `announce-releases.yml` posts releases with.

Local credentials live in `.ai-secrets.md` (gitignored, never committed).

## Development Workflow

### Modifying an APKBUILD

1. Edit `packages/<line>/APKBUILD`.
2. `make validate-<line>` for syntax.
3. `make build-<line>` - `abuild checksum` regenerates sha512 automatically.
4. `make test-<line>`.

### Adding a patch

Drop the `.patch` in `packages/<line>/`, add it to that line's `source=` array,
rebuild. Only patch the lines that need it.

### Common musl patches

`10-musl-mutex-init.patch`, `20-musl-astmm-fix.patch`, `40-asterisk-cdefs.patch`,
`41-asterisk-ALLPERMS.patch`, `gethostbyname_r.patch`. Which apply varies by
line - Asterisk 23 dropped the `db1-ast` hunk that older lines still need. Two
extra musl fixes (recursive-mutex static init, dlclose loop) are what make 1.6
and 1.8 load all modules at all.

## Consumer notes

Alpine's own `main` repo ships `asterisk` **22.9** plus `-fax`/`-odbc`/`-tds`,
so the package names overlap with ours. The `@andrius-asterisk` pin tag resolves
that overlap for every package this repo ships.

**This repo does not ship `asterisk-tds` on any line.** The TDS modules
(`cdr_tds`, `cel_tds` - CDR/CEL logging to MSSQL/Sybase via FreeTDS) are omitted
everywhere: they are not in the call path, and `apk-tools 3` cannot reliably
select `asterisk-tds` against Alpine's overlapping `asterisk` build (a solver
limitation, not a packaging fault - `@tag`, `=version`, `--repository`, seeding
`world`, disabling `main` and pre-installing `freetds` all fail identically).
For MSSQL/Sybase logging, install `asterisk-odbc` with a FreeTDS ODBC driver.

The in-repo smoke test is unaffected: it installs via `--repository /repo` with
exact pins and never pulled the `-tds` subpackage.

`chan_websocket` (upstream 20.16.0 / 22.6.0 / 23.0.0) is present on 20, 22, 23
and git; absent on 18, 16, 14, 1.8, 1.6. It ships in the main package - there is
no separate subpackage.

## Security Notes

1. **Never commit private keys** - `keys/*.rsa` is gitignored.
2. Signing is mandatory; abuild refuses unsigned builds.
3. The builder runs as non-root; abuild refuses to run as root.
4. Users verify with the public key served by Cloudsmith.

## Troubleshooting

- **"Signing keys not found"** - run `make init-keys`.
- **"abuild refuses to run as root"** - use the compose services; they already
  run as `builder`.
- **Permission denied on scripts** - `chmod +x scripts/*.sh`.
- **No packages produced** - check `repository/v3.25/main/<arch>/`, then the
  build log for compile errors.
- **noarch package 404s** - the `noarch/` tree wasn't published.
