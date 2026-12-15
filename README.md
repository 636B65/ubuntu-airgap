# ubuntu-airgap

[![CI](https://github.com/636B65/ubuntu-airgap/actions/workflows/ci.yml/badge.svg)](https://github.com/636B65/ubuntu-airgap/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/636B65/ubuntu-airgap?sort=semver&display_name=tag&cacheSeconds=3600)](https://github.com/636B65/ubuntu-airgap/releases/latest)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/636B65/ubuntu-airgap/badge)](https://scorecard.dev/viewer/?uri=github.com/636B65/ubuntu-airgap)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Keep an **air-gapped Ubuntu 26.04 LTS** ("resolute") machine up to date with a
**real Ubuntu mirror** that you carry over on a disk. One script does both sides:

| Where | Command | What happens |
|---|---|---|
| Online machine | `./ubuntu-airgap.sh download -d /media/disk/mirror` | Starts an `ubuntu:26.04` container (Docker or Podman) that builds/refreshes a mirror (`dists/` + `pool/`, the original **signed** `InRelease` files) with `debmirror`, plus any extra repositories, PPAs and vendor repos you add. |
| Air-gapped machine | `sudo /media/disk/mirror/ubuntu-airgap.sh install` | Serves the mirror with `python3 -m http.server`, points apt at it, runs `apt-get update` and `apt-get upgrade`. |

It is **not** an apt cache that gets copied around. The disk holds a normal Ubuntu
archive layout. apt on the air-gapped machine checks it with the regular
`ubuntu-archive-keyring`, exactly as it would check `archive.ubuntu.com`. There is
no `trusted=yes` and no re-signing.

![Architecture](docs/diagrams/architecture.png)

<sub>Source: [`docs/diagrams/architecture.drawio`](docs/diagrams/architecture.drawio).
Open it in [draw.io](https://app.diagrams.net/) to edit. CI renders the PNG.</sub>

## Features

- Real Ubuntu mirror: signed `InRelease`/`Release.gpg`, `by-hash` indexes,
  AppStream (`dep11`) and `command-not-found` metadata, so a desktop's
  `apt update` gets no 404s.
- Incremental: running `download` again fetches only what changed and removes
  packages that are no longer in the archive.
- amd64 only, with optional **amd64v3** (x86-64-v3 optimised builds). Clients pick
  them up automatically when their CPU supports them.
- Extra sources, each mirrored in full and verified with its own key:
  - `--repo`: any normal apt repository plus its signing key.
  - `--ppa owner/name`: the same as `add-apt-repository ppa:owner/name`. The key is
    resolved through Launchpad and its fingerprint is verified.
  - `--repo-deb URL|FILE`: for vendors who ship a "repo setup" `.deb`. The package
    is unpacked (not installed), and the apt sources, keys and **apt pinning** inside
    it are used.
- **Snaps** (for example `--snap firefox`): downloaded with their signed
  assertions. The base snap, content snaps and `snapd` are resolved automatically.
  They are installed offline as normal signed snaps.
- **Multiarch-safe:** `Architecture: all` and `Multi-Arch` packages are covered.
  i386 is never mirrored, and a machine that has i386 packages installed (for
  example for Wine or Steam) still updates cleanly. Its i386 packages are never
  removed.
- The air-gapped side needs only what Ubuntu Desktop already has: `bash`, `apt`,
  `python3` and (for snaps) `snapd`.
- Reversible: `restore` puts the original apt sources back.
- **Docker or Podman** on the online machine, including rootless Podman and
  SELinux hosts (Fedora, RHEL). See [Docker or Podman](#docker-or-podman).

## Requirements

| Online machine | Air-gapped machine |
|---|---|
| Linux with Docker or Podman (any distro, rootless Podman works), `bash` | Ubuntu 26.04 (amd64) |
| Internet access | `python3` (installed by default on Ubuntu Desktop) |
| Disk space, see [Sizes](#sizes) | Read access to the mirror disk |

## Quick start

```bash
# Online machine
git clone https://github.com/636B65/ubuntu-airgap.git && cd ubuntu-airgap
./ubuntu-airgap.sh download -d /media/$USER/AIRGAP/mirror --dry-run   # show the size
./ubuntu-airgap.sh download -d /media/$USER/AIRGAP/mirror             # download

# Air-gapped machine (the script is copied into the mirror)
sudo /media/$USER/AIRGAP/mirror/ubuntu-airgap.sh install
```

Later, run the same `download` command again to refresh the disk, then run
`install` again on the air-gapped machine.

## Sizes

These are amd64 binaries only (no sources), measured in November 2026 for
`resolute`, `resolute-updates` and `resolute-security`. The archive grows over the
release's lifetime.

| Components | amd64 | amd64 + amd64v3 |
|---|---|---|
| `main,restricted` | ~100 GiB | — |
| `main,restricted,universe,multiverse` (default) | ~251 GiB | ~332 GiB |

Use `--dry-run` to see the exact number before downloading.

## Download options

```text
-d, --dest DIR            Where the mirror is written (required)
-c, --config FILE         Bash-style config file (see airgap.conf.example)
--release NAME            Ubuntu codename (default: resolute)
--suites LIST             Default: RELEASE,RELEASE-updates,RELEASE-security
--backports               Also mirror RELEASE-backports
--components LIST         Default: main,restricted,universe,multiverse
--amd64v3                 Also mirror the amd64v3 variant
--contents                Also mirror Contents-* (for apt-file)
--ubuntu-mirror URL       Upstream mirror (default: http://archive.ubuntu.com/ubuntu)
--repo SPEC               Extra repository (repeatable)
--ppa OWNER/NAME          Launchpad PPA (repeatable)
--repo-deb URL|FILE       Repositories from a vendor repo-setup .deb (repeatable)
--snap NAME[=CHANNEL]     Snap to download, e.g. firefox or firefox=latest/beta (repeatable)
--package-filter REGEX    Only download .debs whose path matches (tests/partial mirrors)
--image IMAGE             Container base image (default: ubuntu:26.04)
--engine auto|docker|podman  Container engine (default: auto: Docker if usable, else Podman)
--dry-run                 Fetch indexes only and report the download size
--debmirror-arg ARG       Extra debmirror argument (repeatable)
--log FILE                Log file (default: see "Log file" below)
--no-log                  No log file
```

Run `./ubuntu-airgap.sh help` for the full text.

### Extra repositories

```bash
# A normal apt repository and its signing key (URL or local file, armored or binary)
--repo "name=docker;url=https://download.docker.com/linux/ubuntu;suites=resolute;components=stable;key=https://download.docker.com/linux/ubuntu/gpg"

# A PPA: what you would otherwise do with "sudo add-apt-repository ppa:git-core/ppa"
--ppa git-core/ppa

# A vendor package that normally sets up its repo, e.g. "vendor-install_1.0_all.deb"
--repo-deb https://example.com/downloads/vendor-install_1.0_all.deb
--repo-deb ./vendor-install_1.0_all.deb
```

How `--repo-deb` works:

1. The `.deb` is unpacked with `dpkg-deb -x`. Nothing is installed and no
   maintainer scripts run.
2. Every `deb` entry is read from `etc/apt/sources.list.d/*.list` and `*.sources`
   (one-line and deb822 formats, including inline `Signed-By` keys).
3. Each repository is mirrored into `repos/<package>-<n>/` and verified with the
   key from the `signed-by` path inside the package. If an entry has no
   `signed-by`, every key the package ships is used.
4. `etc/apt/preferences.d/*` pin files are copied too and installed on the client,
   so vendor priorities (`Pin: release o=Vendor`) still work offline.
5. The `.deb` itself is stored in `setup-debs/`. On the air-gapped machine,
   `install --install-setup-debs` installs it (to get the vendor's tool) and then
   disables the online sources it adds.

Limitations: flat repositories (no `dists/` directory) are not supported, and
neither are keys that the package downloads at install time.

### Snaps

```bash
./ubuntu-airgap.sh download -d /media/$USER/AIRGAP/mirror --snap firefox
./ubuntu-airgap.sh download -d /media/$USER/AIRGAP/mirror --snap firefox=latest/beta --snap vlc
```

- **Dependencies:** they are resolved through the Snap Store API without
  downloading anything. That covers the snap's `base` (`core26` for Firefox), the
  `default-provider`s of its content plugs (`gnome-core26`, `mesa-2604`,
  `gtk-common-themes`, …) and `snapd` itself. `--snap firefox` downloads 7 snaps.
- **Download:** `snap download` saves each `.snap` together with a `.assert` file,
  which holds the store's signed assertions, into `snaps/`. Revisions already on
  the disk are not downloaded again, and old revisions are removed.
- **Install:** on the air-gapped machine, `install` (or just `sudo
  ./ubuntu-airgap.sh snaps`) runs `snap ack` on every `.assert` file. It then
  installs or refreshes the snaps in dependency order. snapd verifies the
  signatures, so no `--dangerous` is involved. Snaps already at that revision, or
  newer, are skipped.

### Config file

```bash
cp airgap.conf.example airgap.conf   # edit it
./ubuntu-airgap.sh download --config airgap.conf
```

### Docker or Podman

`download` runs debmirror in an `ubuntu:26.04` container. It works with either
engine and picks one automatically:

1. Docker, if `docker info` works for your user (for example, you are in the
   `docker` group).
2. Otherwise Podman, if `podman info` works (rootless Podman needs no setup).
3. Otherwise Docker, then Podman, through `sudo`.

To choose yourself, use `--engine docker` or `--engine podman`, or set
`ENGINE="podman"` in the config file. The engine in use is printed at the
start (`==> Container engine: podman (podman)`).

```bash
./ubuntu-airgap.sh download -d /media/$USER/AIRGAP/mirror --engine podman
```

With Podman, the script also:

- uses the full image name `docker.io/library/ubuntu:26.04`, because Podman
  does not guess a registry for short names when there is no terminal. A custom
  `--image` is qualified the same way.
- runs rootless Podman with `--userns=keep-id`, so the container can write to
  the mirror directory and the files belong to you.
- adds `--security-opt label=disable`, so SELinux does not block the mounted
  mirror directory. Nothing on your disk is relabelled.

Podman's `docker` command (the `podman-docker` package) is detected and handled
as Podman.

The container image (`ubuntu-airgap-mirror:<tag>`) is rebuilt once a day, so
debmirror, snapd and the Ubuntu keyring come from current packages. The
previous day's image is removed.

### Log file

Every command except `help` and `version` also writes everything it prints
(stdout and stderr, without colour codes) to a log file. The file and its
directory are created if they do not exist, and each run is appended after a
`===== date  version  command` header line. The output on screen is unchanged.

| Run as | Default log file |
|---|---|
| root (e.g. `sudo … install`) | `/var/log/ubuntu-airgap.log` |
| a normal user (e.g. `download`) | `${XDG_STATE_HOME:-~/.local/state}/ubuntu-airgap/ubuntu-airgap.log` |

Use `--log FILE` (or `LOG_FILE=` in the config file, or the
`UBUNTU_AIRGAP_LOG` environment variable) for another file, and `--no-log`
for none. If the file cannot be written, the script warns and goes on
without a log.

## Air-gapped machine

```text
sudo ./ubuntu-airgap.sh install [options]
  -m, --mirror DIR          Mirror directory (default: where the script is)
  -p, --port PORT           HTTP port (default: 8080)
  --full-upgrade            "apt full-upgrade" instead of "apt upgrade"
  -y, --yes                 Don't ask
  --no-upgrade              Configure + apt update only
  --keep-serving            Keep serving after the upgrade (to apt install more)
  --no-phased-all           Respect phased updates (default: take all updates)
  --install-setup-debs      Install the vendor .debs from --repo-deb
  --no-snaps                Don't install/refresh the snaps from the mirror
  --log FILE / --no-log     Log file (default: /var/log/ubuntu-airgap.log)

sudo ./ubuntu-airgap.sh snaps                         # only install/refresh snaps
./ubuntu-airgap.sh serve [--bind 0.0.0.0] [-p PORT]   # serve only (e.g. for apt install)
sudo ./ubuntu-airgap.sh restore                       # undo everything
```

`install` changes these files:

| File | Purpose |
|---|---|
| `/etc/apt/sources.list.d/ubuntu-airgap.sources` | deb822 sources pointing at `http://127.0.0.1:PORT/…` |
| `/etc/apt/apt.conf.d/90ubuntu-airgap` | phased updates, amd64v3 (`APT::Architecture-Variants "auto"`) |
| `/etc/apt/keyrings/airgap-*.gpg` | keys for the extra repositories |
| `/etc/apt/preferences.d/ubuntu-airgap-*` | pinning from vendor repo-setup packages |
| `/var/backups/ubuntu-airgap/<timestamp>-<suffix>/` | the original apt sources, which are disabled while offline |
| `/var/log/ubuntu-airgap-http.log` | HTTP server log; any 404s are reported after apt runs |
| `/var/log/ubuntu-airgap.log` | everything the script printed (see [Log file](#log-file)) |

The mirror server starts before APT files change. If preparing the configuration
or refreshing the first set of indexes fails, `install` restores the configuration
and active backup from before that attempt. This does not undo package or snap
changes after a successful index refresh.

To install more packages later, run `sudo ./ubuntu-airgap.sh serve` in one terminal
and `sudo apt install …` in another. You can also use `install --keep-serving`.

To share one mirror with several air-gapped machines on an isolated LAN, run
`serve --bind 0.0.0.0` on the machine that has the disk. On the other machines,
use the generated `/etc/apt/sources.list.d/ubuntu-airgap.sources` (plus any
`/etc/apt/keyrings/airgap-*.gpg`), with `127.0.0.1` replaced by that machine's IP.

### amd64v3

Ubuntu 26.04 publishes x86-64-v3 builds (AVX2, BMI2, FMA, …) for part of the
archive. Packages without a v3 build fall back to the normal amd64 `.deb`. If the
mirror was built with `--amd64v3`, the client gets `Architectures: amd64 amd64v3`
and `APT::Architecture-Variants "auto"`. apt then uses the v3 builds only when
`/proc/cpuinfo` shows the CPU supports them. Older CPUs keep using plain amd64
from the same mirror.

### Multiarch (i386 is skipped)

The mirror is amd64 (plus amd64v3) only. `Architecture: all` and `Multi-Arch:
foreign/allowed` packages are part of it, and the offline sources list
`Architectures: amd64`, so apt never asks for i386 indexes. If i386 is enabled
on the air-gapped machine:

- `install` warns, and says how many i386 packages are installed.
- `Multi-Arch: same` pairs (for example `libc6` + `libc6:i386`) must have the same
  version on both architectures. Their amd64 half is therefore **kept back**, and
  `install` lists those packages after the upgrade.
- `--full-upgrade` could try to remove i386 packages to upgrade the amd64 half.
  With `-y` the script refuses that and stops. Without `-y`, apt shows the
  removal and asks.

## Security model

- `debmirror` checks the GPG signature of every `Release` file against the
  Ubuntu archive keyring (or the extra repository's key), and checks the checksum
  of every index and package.
- The original signed files are kept unchanged. The air-gapped apt verifies them
  again with the keyring it already has, so a tampered disk is detected.
- `Check-Valid-Until: no` is set for the offline sources, because the clock on an
  air-gapped machine may drift and the mirror ages between refreshes.
- PPA keys are fetched from `keyserver.ubuntu.com`, and their fingerprint must
  match the one Launchpad reports for that PPA.
- Snaps are installed with `snap ack` and then `snap install`. snapd checks
  Canonical's signed assertions, so a modified `.snap` is rejected.
- The download container runs as your user, not root, so the files on the disk
  belong to you. With rootless Podman, no root daemon is involved at all.
- Release files carry signed build provenance from this repository's release
  workflow. Check a downloaded script before copying it to the disk:
  `gh attestation verify ubuntu-airgap.sh --repo 636B65/ubuntu-airgap`.
- **The disk is trusted** for the script itself, which runs as root, and for the
  keys of extra repositories, which are installed from the disk. Ubuntu packages
  do not depend on this, because they are checked against the keyring already on
  the machine. See [SECURITY.md](SECURITY.md) for the full trust model and how to
  report a vulnerability.

## Not covered

- **i386 packages** are not mirrored (see [Multiarch](#multiarch-i386-is-skipped)).
- Snaps are only updated when they are downloaded with `--snap`.
- Ubuntu Pro / ESM repositories need authentication and are not mirrored.

## Development

```bash
tests/lint.sh                                       # every lint check CI runs
tests/test_cli.sh                                   # fast CLI tests
python3 -m unittest discover -s tests -v            # embedded Python helper
tests/e2e.sh                                        # full offline test (Docker, ~300 MB download)
ENGINE=podman tests/e2e.sh                          # same, but download with Podman
AMD64V3=1 tests/e2e.sh                              # same, with the amd64v3 variant
tests/e2e-snap.sh                                   # --snap + offline install (privileged docker)
```

`tests/lint.sh` runs ShellCheck, `bash -n`, ruff, codespell, actionlint,
markdownlint and zizmor exactly as CI does (the CI Lint job runs the same script).
To run it before every push: `ln -s ../../tests/lint.sh .git/hooks/pre-push`.

The end-to-end test builds a *partial* mirror with `--package-filter`: every index
is real and signed, but only the `.deb` files the test needs are downloaded. It
mirrors the Ubuntu archive, a PPA and a repo-setup `.deb` that the test generates.
It then upgrades and installs packages in a container started with
`--network none`, and finally runs `restore`. A second client with
`libc6:i386` installed checks the multiarch behaviour. The snap test boots
systemd and snapd in a privileged container, disconnects its network, and then
installs the snaps from the mirror.

What has been verified so far:

- Tested in containers on a partial mirror (the e2e test above, on an ext4/btrfs
  host disk), with an Ubuntu 26.04 container made desktop-like (`appstream`,
  `command-not-found`, translations enabled).
- Not yet tested: a full-size mirror download, a real Ubuntu Desktop install, or
  mirrors on exFAT/NTFS disks. Hard links fall back to copies there, which is
  implemented but not tested.

CI runs ShellCheck, ruff, codespell, actionlint, markdownlint, zizmor (workflow
security), the unit tests and the end-to-end test (amd64 downloading with rootless
Podman, amd64v3 with Docker) on every
push, and once a week to catch upstream changes. CodeQL, OpenSSF Scorecard,
Dependabot and secret scanning report to the repository's Security tab. All
actions are pinned to commit SHAs.

### CI workflows

![CI workflows](docs/diagrams/ci-workflows.png)

To edit a diagram, change the `.drawio` file. The `Diagrams` workflow renders it to
PNG with draw.io and commits the result back to `main`.

### Releasing

This project uses [Semantic Versioning](https://semver.org/). To release:

1. Update `VERSION="x.y.z"` in `ubuntu-airgap.sh`.
2. Add a `## [x.y.z]` section to `CHANGELOG.md`.
3. Push to `main`.

When CI passes on `main` and the tag `vx.y.z` does not exist yet, CI tags that
commit and publishes the release. Pushing the tag yourself
(`git tag vx.y.z && git push --tags`) also works. Either way the release workflow
checks that the tag, the script and the changelog all agree, then publishes the
script with its SHA256 sums and a signed build provenance attestation.

## License

[MIT](LICENSE)
