#!/usr/bin/env bash
# Fast CLI tests (no network, no docker containers are started).
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$root/ubuntu-airgap.sh"
pass=0 fail=0
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
# keep the tests' own log out of ~/.local/state and /var/log
export UBUNTU_AIRGAP_LOG="$tmp/default.log"

ok()   { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad()  { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [[ -n "${2:-}" ]] && printf '     %s\n' "$2"; }

# expect NAME EXIT_CODE GREP_PATTERN -- command...
expect() {
  local name="$1" want="$2" pat="$3"; shift 4
  local out rc
  out="$("$@" 2>&1)"; rc=$?
  if [[ "$want" == nonzero && $rc -eq 0 ]] || [[ "$want" != nonzero && $rc -ne $want ]]; then
    bad "$name" "exit $rc (wanted $want): $(head -3 <<<"$out")"; return
  fi
  if [[ -n "$pat" ]] && ! grep -q -E -- "$pat" <<<"$out"; then
    bad "$name" "output does not match /$pat/: $(head -3 <<<"$out")"; return
  fi
  ok "$name"
}

ver="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$S")"
expect "syntax"                 0 ""                        -- bash -n "$S"
expect "version is semver"      0 '^[0-9]+\.[0-9]+\.[0-9]+$' -- echo "$ver"
expect "version command"        0 "ubuntu-airgap.sh $ver"   -- "$S" version
expect "--version"              0 "$ver"                    -- "$S" --version
expect "help"                   0 "COMMANDS"                -- "$S" help
expect "no args shows help"     0 "DOWNLOAD OPTIONS"        -- "$S"
expect "unknown command"        nonzero "unknown command"   -- "$S" frobnicate
expect "unknown option"         nonzero "unknown option"    -- "$S" download --nope
expect "download needs dest"    nonzero "--dest DIR is required" -- "$S" download
expect "repo needs name"        nonzero "needs name="       -- "$S" download -d "$tmp/m" --repo "url=https://e.com;suites=a;components=b;key=k"
expect "repo name reserved"     nonzero "reserved"          -- "$S" download -d "$tmp/m" --repo "name=ubuntu;url=https://e.com;suites=a;components=b;key=k"
expect "repo needs components"  nonzero "flat repositories" -- "$S" download -d "$tmp/m" --repo "name=x;url=https://e.com;suites=a;key=k"
expect "repo bad key"           nonzero "unknown key"       -- "$S" download -d "$tmp/m" --repo "name=x;url=https://e.com;suites=a;components=b;key=k;foo=1"
expect "repo key file missing"  nonzero "not readable"      -- "$S" download -d "$tmp/m" --repo "name=x;url=https://e.com;suites=a;components=b;key=$tmp/missing.gpg"
expect "ppa format"             nonzero "OWNER/NAME"        -- "$S" download -d "$tmp/m" --ppa "not a ppa"
expect "snap name format"       nonzero "NAME or NAME=CHANNEL" -- "$S" download -d "$tmp/m" --snap "Fire Fox"
expect "snap channel format"    nonzero "NAME or NAME=CHANNEL" -- "$S" download -d "$tmp/m" --snap "firefox=bad channel"
expect "snaps needs root"       nonzero "run as root|not a mirror" -- "$S" snaps -m "$tmp"
expect "help mentions --snap"   0 "--snap NAME"             -- "$S" help
expect "repo-deb must exist"    nonzero "not a readable"    -- "$S" download -d "$tmp/m" --repo-deb "$tmp/missing.deb"
expect "--opt=value form"       nonzero "--dest DIR is required" -- "$S" download --components=main
if [[ $EUID -ne 0 ]]; then
  expect "install needs root"   nonzero "run as root"       -- "$S" install -m "$tmp"
fi
expect "serve needs a mirror"   nonzero "not a mirror|no airgap-mirror.conf" -- "$S" serve -m "$tmp"

cat >"$tmp/cfg" <<'EOF'
DEST=/nonexistent/should/be/overridden
PPAS=("bad ppa from config")
EOF
expect "config file is read"    nonzero "OWNER/NAME"        -- "$S" download -c "$tmp/cfg"
expect "inline config file is read" nonzero "OWNER/NAME" -- "$S" download --config="$tmp/cfg"
expect "missing inline config" nonzero "cannot read config" -- "$S" download --config="$tmp/nope"
expect "missing config file"    nonzero "cannot read config" -- "$S" download -c "$tmp/nope"

# Container engine detection, with fake docker/podman commands first in PATH.
# fake_engine NAME WORKS VERSION_TEXT DIR: "info" succeeds only if WORKS=1;
# build and run are logged to $tmp/engine.log (with the Dockerfile) and do nothing.
fake_engine() {
  mkdir -p "$tmp/bin-$4"
  cat >"$tmp/bin-$4/$1" <<EOF
#!/bin/sh
case "\$1" in
  info) [ "$2" = 1 ] || exit 1; [ "\$2" = --format ] && echo false; exit 0 ;;
  --version) echo "$3"; exit 0 ;;
  build) echo "$1 \$*" >>"$tmp/engine.log"; for a; do d="\$a"; done; cat "\$d/Dockerfile" >>"$tmp/engine.log" ;;
  *) echo "$1 \$*" >>"$tmp/engine.log" ;;
esac
EOF
  chmod +x "$tmp/bin-$4/$1"
}
fake_engine docker 0 "Docker version 29.0.0" a;  fake_engine podman 1 "podman version 5.6.0" a
fake_engine docker 1 "Docker version 29.0.0" b;  fake_engine podman 1 "podman version 5.6.0" b
fake_engine docker 1 "podman version 5.6.0"  c   # podman-docker shim
dl=(download -d "$tmp/m" --dry-run)
expect "engine: bad value"      nonzero "--engine must be"  -- "$S" "${dl[@]}" --engine lxc
expect "engine: auto -> podman when docker is not usable" 0 "Container engine: podman \(podman\)" \
  -- env PATH="$tmp/bin-a:$PATH" "$S" "${dl[@]}"
expect "engine: auto prefers docker" 0 "Container engine: docker \(docker\)" \
  -- env PATH="$tmp/bin-b:$PATH" "$S" "${dl[@]}"
expect "engine: --engine podman" 0 "Container engine: podman \(podman\)" \
  -- env PATH="$tmp/bin-b:$PATH" "$S" "${dl[@]}" --engine podman
expect "engine: config ENGINE=podman" 0 "Container engine: podman" \
  -- env PATH="$tmp/bin-b:$PATH" "$S" "${dl[@]}" -c <(echo 'ENGINE=podman')
expect "engine: podman-docker shim is podman" 0 "Container engine: docker \(podman\)" \
  -- env PATH="$tmp/bin-c:$PATH" "$S" "${dl[@]}" --engine docker
: >"$tmp/engine.log"
env PATH="$tmp/bin-a:$PATH" "$S" "${dl[@]}" >/dev/null 2>&1
expect "engine: podman gets a qualified image" 0 "^FROM docker.io/library/ubuntu:26.04$" -- cat "$tmp/engine.log"
expect "engine: podman run has label=disable" 0 "^podman run .*label=disable" -- cat "$tmp/engine.log"
: >"$tmp/engine.log"
env PATH="$tmp/bin-b:$PATH" "$S" "${dl[@]}" >/dev/null 2>&1
expect "engine: docker keeps the image name" 0 "^FROM ubuntu:26.04$" -- cat "$tmp/engine.log"

# verify_dists: index files must match their Release (archive publish during download)
vd="$tmp/vd/dists/resolute"; mkdir -p "$vd/main/dep11"
echo good >"$vd/main/dep11/Components-amd64.yml"; echo stale >"$vd/main/dep11/icons-64x64.tar.gz"
{ echo "Origin: Ubuntu"; echo "SHA256:"
  printf ' %s %s main/dep11/Components-amd64.yml\n' "$(sha256sum <"$vd/main/dep11/Components-amd64.yml" | cut -d' ' -f1)" 5
  printf ' %s %s main/dep11/icons-64x64.tar.gz\n' "$(printf new | sha256sum | cut -d' ' -f1)" 3
  printf ' %s %s main/binary-amd64/Packages.xz\n' "$(printf x | sha256sum | cut -d' ' -f1)" 1
} >"$vd/Release"
expect "verify-dists: mismatch fails"   nonzero "does not match its Release.*icons-64x64" -- "$S" _verify-dists -m "$tmp/vd"
expect "verify-dists: bad file removed" 0 "" -- test ! -e "$vd/main/dep11/icons-64x64.tar.gz"
expect "verify-dists: good file kept"   0 "" -- test -e "$vd/main/dep11/Components-amd64.yml"
expect "verify-dists: then passes"      0 "" -- "$S" _verify-dists -m "$tmp/vd"

# Upgrade-plan classification (i386 removal guard, amd64v3 switch, downgrades)
sim='Inst libc6 [2.43-2ubuntu2] (2.43-2ubuntu2.7 Ubuntu:26.04/resolute-updates [amd64])
Inst bash [5.3-2ubuntu1] (5.3-2ubuntu1 Ubuntu:26.04/resolute [amd64])
Inst foo [2.0] (1.0 Ubuntu:26.04/resolute [amd64])
Remv libc6:i386 [2.43-2ubuntu2]
Remv wine32:i386 [10.0-1]
Remv oldpkg [1.0]
Conf libc6 (2.43-2ubuntu2.7 Ubuntu:26.04/resolute-updates [amd64])'
want='switch|bash
down|foo 2.0 -> 1.0
fremove|libc6:i386
fremove|wine32:i386'
if ! command -v dpkg >/dev/null; then          # downgrade check needs dpkg (always on Ubuntu)
  want="$(grep -v '^down|' <<<"$want")"
fi
got="$("$S" _classify-sim <<<"$sim" 2>/dev/null)"
if [[ "$got" == "$want" ]]; then ok "classify apt simulation"; else bad "classify apt simulation" "got: $(tr '\n' ';' <<<"$got")"; fi

# run_debmirror: an empty --package-filter result must not be fatal, even when
# the pocket directory still holds .debs that no longer match. The stub
# debmirror refuses an empty result unless the directory is new, like the real one.
mkdir -p "$tmp/dm/bin" "$tmp/dm/pocket/pool"; touch "$tmp/dm/pocket/pool/old_1.0_amd64.deb"
cat >"$tmp/dm/bin/debmirror" <<'STUB'
#!/usr/bin/env bash
t="${!#}"; [[ -d "$t" ]] && { echo "No packages after parsing Packages and Sources files!"; exit 2; }
mkdir -p "$t/dists"; echo "All done."
STUB
chmod +x "$tmp/dm/bin/debmirror"
dm_fn="$(sed -n '/^run_debmirror() {/,/^}/p; /^verify_dists() {/,/^}/p' "$S")"
dm_run() {  # TARGET: run run_debmirror with the stub; sleep must never be reached
  PATH="$tmp/dm/bin:$PATH" bash -c 'set -Eeuo pipefail
    log() { :; }; warn() { echo "WARNING: $*" >&2; }; die() { echo "ERROR: $*" >&2; exit 1; }
    sleep() { echo "unexpected retry" >&2; exit 3; }
    CONTENTS=0 DRY_RUN=0 PACKAGE_FILTER="$2" DEBMIRROR_EXTRA=()
    eval "$1"; run_debmirror "$3" http archive.ubuntu.com ubuntu resolute-security main /k amd64' _ "$dm_fn" "$2" "$1"
}
expect "empty pocket, stale .debs: non-fatal"  0 "mirroring index files only" -- dm_run "$tmp/dm/pocket" '^$'
if [[ -d "$tmp/dm/pocket/dists" && ! -e "$tmp/dm/pocket/pool/old_1.0_amd64.deb" ]]; then
  ok "empty pocket re-mirrored fresh"
else
  bad "empty pocket re-mirrored fresh" "$(find "$tmp/dm/pocket")"
fi
expect "empty pocket, no .debs: first try"     0 ""                           -- dm_run "$tmp/dm/pocket" '^$'
mkdir -p "$tmp/dm/full"
expect "no filter: empty result stays fatal"   nonzero "unexpected retry"     -- dm_run "$tmp/dm/full" ''

# run_debmirror retries server outages: 5 attempts, 1/2/4/8 min apart
cat >"$tmp/dm/bin/debmirror-flaky" <<'STUB'
#!/usr/bin/env bash
n="$(cat "$DM_COUNT" 2>/dev/null || echo 0)"; echo $((n + 1)) >"$DM_COUNT"
[[ $n -ge $DM_FAILS ]] || { echo "Download of dists/resolute/Release failed: 503 Service Unavailable"; exit 1; }
mkdir -p "${!#}/dists"; echo "All done."
STUB
chmod +x "$tmp/dm/bin/debmirror-flaky"
dm_flaky() {  # FAILS: prints the sleeps and whether it gave up, one line
  rm -rf "$tmp/dm/count" "$tmp/dm/flaky" "$tmp/dm/events"
  mkdir -p "$tmp/dm/fbin"; ln -sf "$tmp/dm/bin/debmirror-flaky" "$tmp/dm/fbin/debmirror"
  PATH="$tmp/dm/fbin:$PATH" DM_COUNT="$tmp/dm/count" DM_FAILS="$1" EV="$tmp/dm/events" bash -c 'set -Eeuo pipefail
    log() { :; }; warn() { :; }; die() { echo "gave-up" >>"$EV"; exit 1; }; sleep() { echo "$1" >>"$EV"; }
    CONTENTS=0 DRY_RUN=0 PACKAGE_FILTER="" DEBMIRROR_EXTRA=()
    eval "$1"; run_debmirror "$2" http h r d s /k amd64' _ "$dm_fn" "$tmp/dm/flaky" >/dev/null 2>&1
  tr '\n' ' ' <"$tmp/dm/events" 2>/dev/null
}
expect "debmirror: outage retried with backoff" 0 "^60 120 240 \$"   -- dm_flaky 3
expect "debmirror: gives up after 5 attempts"  0 "^60 120 240 480 gave-up \$" -- dm_flaky 9

# run_debmirror retries when an index file does not match its Release (the
# stub's first run leaves a stale dep11 file, like an archive publish mid-run)
cat >"$tmp/dm/bin/debmirror-race" <<'STUB'
#!/usr/bin/env bash
n="$(cat "$DM_COUNT" 2>/dev/null || echo 0)"; echo $((n + 1)) >"$DM_COUNT"
d="${!#}/dists/r"; mkdir -p "$d/main/dep11"
if [[ $n -eq 0 ]]; then echo old >"$d/main/dep11/Components-amd64.yml"; else echo new >"$d/main/dep11/Components-amd64.yml"; fi
printf 'SHA256:\n %s 4 main/dep11/Components-amd64.yml\n' "$(echo new | sha256sum | cut -d' ' -f1)" >"$d/Release"
echo "All done."
STUB
chmod +x "$tmp/dm/bin/debmirror-race"
dm_race() {
  rm -rf "$tmp/dm/count" "$tmp/dm/race" "$tmp/dm/events"
  mkdir -p "$tmp/dm/rbin"; ln -sf "$tmp/dm/bin/debmirror-race" "$tmp/dm/rbin/debmirror"
  PATH="$tmp/dm/rbin:$PATH" DM_COUNT="$tmp/dm/count" EV="$tmp/dm/events" bash -c 'set -Eeuo pipefail
    log() { :; }; warn() { :; }; die() { echo "gave-up" >>"$EV"; exit 1; }; sleep() { echo "$1" >>"$EV"; }
    CONTENTS=0 DRY_RUN=0 PACKAGE_FILTER="" DEBMIRROR_EXTRA=()
    eval "$1"; run_debmirror "$2" http h r d s /k amd64' _ "$dm_fn" "$tmp/dm/race" >/dev/null 2>&1
  echo "$(tr '\n' ' ' <"$tmp/dm/events" 2>/dev/null)runs=$(cat "$tmp/dm/count") $(cat "$tmp/dm/race/dists/r/main/dep11/Components-amd64.yml")"
}
expect "debmirror: Release mismatch is retried" 0 "^60 runs=2 new$" -- dm_race

# check_repo_suite: a 503 outage is retried, only a 404 means "not found"
cat >"$tmp/srv.py" <<'PY'
import http.server, sys
hits = {}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        hits[self.path] = hits.get(self.path, 0) + 1
        if self.path.startswith("/flaky/") and hits[self.path] <= 2: code = 503
        elif self.path.startswith("/down/"): code = 503
        elif self.path.startswith("/flaky/dists/s/InRelease"): code = 200
        else: code = 404
        self.send_response(code); self.end_headers()
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(srv.server_port))
srv.serve_forever()
PY
python3 -I "$tmp/srv.py" "$tmp/srv.port" & srv_pid=$!
for _ in $(seq 50); do [[ -s "$tmp/srv.port" ]] && break; python3 -c 'import time; time.sleep(0.1)'; done
srv="http://127.0.0.1:$(cat "$tmp/srv.port")"
crs_fn="$(sed -n '/^check_repo_suite() {/,/^}/p' "$S")"
crs_run() {  # URL [curl retry args]
  NO_PROXY='*' no_proxy='*' bash -c 'set -Eeuo pipefail
    die() { echo "ERROR: $*"; exit 1; }
    CURL_RETRY=('"${2:---retry 10 --retry-max-time 900}"')
    eval "$1"; check_repo_suite r "$2" s && echo found' _ "$crs_fn" "$1"
}
expect "repo check: 503 outage retried, then found" 0 "^found$"            -- crs_run "$srv/flaky"
expect "repo check: 404 means not found"           1 "not found \(flat"    -- crs_run "$srv/missing"
expect "repo check: outage is not 'not found'"     1 "cannot reach .*HTTP 503" -- crs_run "$srv/down" "--retry 1 --retry-delay 0"
kill "$srv_pid" 2>/dev/null

# verify_dists re-fetches a stale index by hash from upstream (the archive can
# serve a stale file at the plain path while by-hash/SHA256/<hash> is right)
up="$tmp/up/dists/r/main/dep11"; mkdir -p "$up/by-hash/SHA256"
echo right >"$up/C.yml.gz"; h="$(sha256sum <"$up/C.yml.gz" | cut -d' ' -f1)"; mv "$up/C.yml.gz" "$up/by-hash/SHA256/$h"
mkdir -p "$tmp/vm/dists/r/main/dep11"; echo stale >"$tmp/vm/dists/r/main/dep11/C.yml.gz"
printf 'Acquire-By-Hash: yes\nSHA256:\n %s 6 main/dep11/C.yml.gz\n' "$h" >"$tmp/vm/dists/r/Release"
python3 -I -u -m http.server 0 --bind 127.0.0.1 --directory "$tmp/up" >"$tmp/up.log" 2>&1 & up_pid=$!
for _ in $(seq 50); do grep -q 'port' "$tmp/up.log" && break; python3 -c 'import time; time.sleep(0.1)'; done
up_url="http://127.0.0.1:$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$tmp/up.log" | head -1)"
expect "verify-dists: stale file re-fetched by hash" 0 "re-fetched by hash.*C.yml.gz" \
  -- env VERIFY_URL="$up_url" "$S" _verify-dists -m "$tmp/vm"
expect "verify-dists: by-hash copy is in place" 0 "^right$" -- cat "$tmp/vm/dists/r/main/dep11/C.yml.gz"
kill "$up_pid" 2>/dev/null

# snap_download retries a failing "snap download" (Snap Store rate limits)
mkdir -p "$tmp/sd/bin" "$tmp/sd/out"
cat >"$tmp/sd/bin/snap" <<'STUB'
#!/usr/bin/env bash
n="$(cat "$SD_COUNT" 2>/dev/null || echo 0)"; echo $((n + 1)) >"$SD_COUNT"
[[ $n -ge $SD_FAILS ]] || { touch partial.tmp; echo "error: too many requests" >&2; exit 1; }
touch "${2}_42.snap" "${2}_42.assert"
STUB
chmod +x "$tmp/sd/bin/snap"
sd_fn="$(sed -n '/^snap_download() {/,/^}/p' "$S")"
sd_run() {  # FAILS: run snap_download; prints sleeps, then the files left behind
  rm -f "$tmp/sd/count" "$tmp/sd/out"/*
  PATH="$tmp/sd/bin:$PATH" SD_COUNT="$tmp/sd/count" SD_FAILS="$1" bash -c 'set -Eeuo pipefail
    warn() { :; }; sleep() { echo "sleep $1"; }
    eval "$1"; snap_download hello latest/stable "$2"; ls "$2"' _ "$sd_fn" "$tmp/sd/out"
}
expect "snap download: retried until it works" 0 "^sleep 20$"            -- sd_run 2
if [[ "$(sd_run 2 2>/dev/null | tr '\n' ' ')" == "sleep 10 sleep 20 hello_42.assert hello_42.snap " ]]; then
  ok "snap download: partial files cleaned between attempts"
else
  bad "snap download: partial files cleaned between attempts" "$(sd_run 2 | tr '\n' ' ')"
fi
expect "snap download: gives up after 5 tries" 1 "sleep 80"               -- sd_run 9

# _missing: 404s on the mirror, minus InRelease when Release.gpg exists
mkdir -p "$tmp/mm/repos/ppa/dists/resolute" "$tmp/mm/repos/x/dists/resolute"
touch "$tmp/mm/repos/ppa/dists/resolute/Release" "$tmp/mm/repos/x/dists/resolute/Release"
echo sig >"$tmp/mm/repos/ppa/dists/resolute/Release.gpg"
cat >"$tmp/mm.log" <<'LOG'
127.0.0.1 - - [17/Nov/2026 17:47:56] "GET /repos/ppa/dists/resolute/InRelease HTTP/1.1" 404 -
127.0.0.1 - - [17/Nov/2026 17:47:56] "GET /repos/ppa/dists/resolute/Release HTTP/1.1" 200 -
127.0.0.1 - - [17/Nov/2026 17:47:56] "GET /repos/x/dists/resolute/InRelease HTTP/1.1" 404 -
127.0.0.1 - - [17/Nov/2026 17:47:57] "GET /ubuntu/pool/main/h/hello/hello_1_amd64.deb HTTP/1.1" 404 -
127.0.0.1 - - [17/Nov/2026 17:47:57] "GET /ubuntu/pool/main/h/hello/hello_1_amd64.deb HTTP/1.1" 404 -
LOG
got="$("$S" _missing -m "$tmp/mm" <"$tmp/mm.log" 2>&1 | tr '\n' ' ')"
if [[ "$got" == "/repos/x/dists/resolute/InRelease /ubuntu/pool/main/h/hello/hello_1_amd64.deb " ]]; then
  ok "404 report skips InRelease when Release.gpg exists"
else
  bad "404 report skips InRelease when Release.gpg exists" "got: $got"
fi
# A clean log (no 404s at all, the normal case) must not be an error
grep -v '" 404 ' "$tmp/mm.log" >"$tmp/mm-clean.log"
expect "404 report: clean log is not an error" 0 "^$" -- "$S" _missing -m "$tmp/mm" <"$tmp/mm-clean.log"
expect "404 report: empty log is not an error" 0 "^$" -- "$S" _missing -m "$tmp/mm" </dev/null

# A local key file is swapped for its in-container path, whatever the spacing
rwk_fn="$(sed -n '/^trim() /p; /^parse_repo() {/,/^}/p; /^repo_with_key() {/,/^}/p' "$S")"
rwk_run() { bash -c 'die() { echo "$*"; exit 1; }; eval "$1"; repo_with_key "$2" /keys-in/0' _ "$rwk_fn" "$1"; }
expect "repo key path rewritten"          0 "^name=x;url=https://e.com;suites=a;components=b;key=/keys-in/0$" \
  -- rwk_run "name=x;url=https://e.com;suites=a;components=b;key=$tmp/k.gpg"
expect "repo key path rewritten (spaces)" 0 "^name=x;url=https://e.com;suites=a;components=b;key=/keys-in/0$" \
  -- rwk_run "name=x; url=https://e.com/ ; suites=a; components=b; key = $tmp/k[1].gpg"

# Quotes in a spec are kept as they are (xargs used to fail on them)
expect "repo spec with a quote"   0 "key=/keys-in/0$" -- rwk_run "name=x;url=https://e.com/it's;suites=a;components=b;key=k"
csv_fn="$(sed -n '/^csv_to_space() {/,/^}/p' "$S")"
expect "csv_to_space"             0 "^a b c$" -- bash -c "$csv_fn"'; csv_to_space " a, b,,c ,"'
expect "duplicate repo names"     nonzero "used twice" -- "$S" download -d "$tmp/m" \
  --repo "name=x;url=https://e.com;suites=a;components=b;key=https://e.com/k" \
  --repo "name=x;url=https://f.com;suites=a;components=b;key=https://f.com/k"
expect "duplicate PPAs"           nonzero "ppa-a-b' is used twice" -- bash -c \
  "$(sed -n '/^trim() /p; /^parse_repo() {/,/^}/p; /^check_repo_names() {/,/^}/p' "$S")"'
   die() { echo "$*"; exit 1; }; REPOS=("name=ppa-a-b;url=https://x;suites=s;components=main;key=k" "name=ppa-a-b;url=https://x;suites=s;components=main;key=k"); check_repo_names'

# Image tags: digests and odd characters give a valid tag
tag_fn="$(sed -n '/^image_tag() {/,/^}/p' "$S")"
expect "image tag: name:tag"      0 "^ubuntu-26.04$"               -- bash -c "$tag_fn"'; image_tag ubuntu:26.04'
expect "image tag: digest"        0 "^ubuntu-sha256-abc$"          -- bash -c "$tag_fn"'; image_tag ubuntu@sha256:abc'
expect "image tag: registry"      0 "^_ocalhost-5000-x-y$"         -- bash -c "$tag_fn"'; image_tag .ocalhost:5000/x/y'
long="$(printf 'a%.0s' {1..200})"
expect "image tag: max 128"       0 "^.{128}$"                     -- bash -c "$tag_fn; image_tag $long"
expect "image is refreshed daily" 0 "^docker build -q --build-arg REFRESH=[0-9]{4}-[0-9]{2}-[0-9]{2} " -- cat "$tmp/engine.log"

# Log file: created with its directory, appended to, no colour codes; --no-log
lg="$tmp/logs/new/dir/run.log"
expect "log: error also on screen" nonzero "--dest DIR is required" -- "$S" download --log "$lg"
expect "log: file created"        0 "--dest DIR is required"  -- cat "$lg"
expect "log: header with command" 0 "^===== .* ubuntu-airgap.sh $ver  download --log " -- cat "$lg"
"$S" download --log "$lg" >/dev/null 2>&1
expect "log: appended"            0 "^2$" -- grep -c "^=====" "$lg"
expect "log: no colour codes"     1 "" -- grep -q $'\e' "$lg"
expect "log: env default"         0 "--dest DIR" -- cat "$tmp/default.log"
"$S" download --log "$tmp/nolog/x.log" --no-log >/dev/null 2>&1
expect "log: --no-log"            1 "" -- test -e "$tmp/nolog"
one_line() { "$@" 2>&1 | tr '\n' ' '; }
expect "log: unwritable is a warning" nonzero "cannot write log file.*--dest DIR is required" \
  -- one_line "$S" download --log /proc/nonexistent/x.log
"$S" help --log "$tmp/help.log" >/dev/null
expect "log: not for help"        1 "" -- test -e "$tmp/help.log"

# The airgap.conf.example must be valid bash
expect "example config parses"  0 ""                        -- bash -n "$root/airgap.conf.example"

# A dry run must not remove packages when nothing matches --package-filter
# (debmirror then refuses to work on an existing mirror)
mkdir -p "$tmp/dry/bin" "$tmp/dry/ubuntu/pool"; echo deb >"$tmp/dry/ubuntu/pool/a.deb"
printf '#!/bin/sh\necho "No packages after parsing Packages and Sources files!"; exit 1\n' >"$tmp/dry/bin/debmirror"
chmod +x "$tmp/dry/bin/debmirror"
dry_run() {
  PATH="$tmp/dry/bin:$PATH" bash -c "set -uo pipefail; sleep() { :; }; verify_dists() { :; }
    log() { :; }; warn() { echo \"\$*\"; }; die() { echo \"\$*\"; exit 1; }
    DRY_RUN=1 PACKAGE_FILTER=nothing CONTENTS=0; DEBMIRROR_EXTRA=()
    $(sed -n '/^run_debmirror() {/,/^}/p' "$S")
    run_debmirror '$tmp/dry/ubuntu' http h r d s k amd64"
}
expect "dry run: no match is fine" 0 "match --package-filter$" -- dry_run
expect "dry run: mirror untouched" 0 "^deb$" -- cat "$tmp/dry/ubuntu/pool/a.deb"

# --bind with another local address than 127.0.0.1
mkdir -p "$tmp/bind"; echo "arches|amd64" >"$tmp/bind/airgap-mirror.conf"
# shellcheck disable=SC2016  # expanded by the inner bash
expect "serve on another address" 0 "Serving until Ctrl-C" -- bash -c \
  '"$1" serve -m "$2" --bind 127.0.0.2 -p 18099 --no-log & pid=$!
   for _ in $(seq 80); do (exec 3<>/dev/tcp/127.0.0.2/18099) 2>/dev/null && break; sleep 0.1; done
   sleep 1; kill $pid; wait $pid; [[ $? -eq 143 ]]' _ "$S" "$tmp/bind"

# by-hash: a file left half-written by an interrupted copy is replaced
bh="$tmp/bh/dists/s"; mkdir -p "$bh/main/by-hash/SHA256"; echo index >"$bh/main/Packages"
hash="$(sha256sum "$bh/main/Packages" | cut -d' ' -f1)"; printf 'in' >"$bh/main/by-hash/SHA256/$hash"
printf 'Acquire-By-Hash: yes\nSHA256:\n %s 6 main/Packages\n' "$hash" >"$bh/Release"
repair_hashes() {
  # shellcheck disable=SC2016  # expanded by the inner bash
  bash -c "$(sed -n '/^make_by_hash() {/,/^}/p' "$S")"'; make_by_hash "$1"' _ "$tmp/bh"
}
expect "by-hash: repaired"        0 "1 new entries" -- repair_hashes
# Replace the link with a separate copy, as on exFAT, without changing its size.
rm "$bh/main/by-hash/SHA256/$hash"
echo wrong >"$bh/main/by-hash/SHA256/$hash"
expect "by-hash: wrong bytes"     0 "1 new entries" -- repair_hashes
expect "by-hash: verified"        0 "0 new entries" -- repair_hashes
expect "by-hash: content"         0 "^index$" -- cat "$bh/main/by-hash/SHA256/$hash"
expect "by-hash: nothing else"    0 "^$hash$" -- ls -A "$bh/main/by-hash/SHA256"

rm "$bh/main/by-hash/SHA256/$hash"
echo wrong >"$bh/main/Packages"
expect "by-hash: bad source" nonzero "index does not match Release" -- repair_hashes
expect "by-hash: bad source not published" 1 "" -- test -e "$bh/main/by-hash/SHA256/$hash"

expect "install APT rollback" 0 "" -- bash "$root/tests/test_install_rollback.sh" "$S"

echo "----"; echo "passed: $pass  failed: $fail"
[[ $fail -eq 0 ]]
