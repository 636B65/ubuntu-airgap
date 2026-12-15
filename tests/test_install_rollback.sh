#!/usr/bin/env bash
# Run the real CLI and APT file handling in a scratch directory with no network or root.
set -euo pipefail
s="${1:?pass the path to ubuntu-airgap.sh}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export FIXTURE="$tmp" LC_ALL=C
export TMPDIR="$tmp/tmp"
mkdir -p "$tmp"/{apt/{sources.list.d,apt.conf.d,keyrings,preferences.d},backup,bin,tmp,mirror/keys}
paths=("$tmp/apt" "$tmp/backup")
# Rewrite only host boundaries in this test copy. All APT mutations and traps
# are the production script's, including rollback on a failing write.
# The variable expansions below belong in the generated script.
# shellcheck disable=SC2016
sed -e 's|^APT_SOURCES_LIST=.*|APT_SOURCES_LIST="$FIXTURE/apt/sources.list"|' \
    -e 's|^APT_SOURCES_DIR=.*|APT_SOURCES_DIR="$FIXTURE/apt/sources.list.d"|' \
    -e 's|^APT_CONF_FILE=.*|APT_CONF_FILE="$FIXTURE/apt/apt.conf.d/90ubuntu-airgap"|' \
    -e 's|^PREFS_PREFIX=.*|PREFS_PREFIX="$FIXTURE/apt/preferences.d/ubuntu-airgap-"|' \
    -e 's|^KEYRING_DIR=.*|KEYRING_DIR="$FIXTURE/apt/keyrings"|' \
    -e 's|^BACKUP_ROOT=.*|BACKUP_ROOT="$FIXTURE/backup"|' \
    -e 's|^SERVER_LOG=.*|SERVER_LOG="$FIXTURE/http.log"|' \
    -e 's|^need_root() .*|need_root() { :; }|' \
    -e '/^start_server() {/,/^}/c\start_server() { [[ "${SERVER_OK:-1}" == 1 ]] || die "mirror failed to start"; : >"$SERVER_LOG"; }' \
    "$s" >"$tmp/install.sh"
cat >"$tmp/bin/apt-get" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == "-o APT::Update::Error-Mode=any update" ]]
[[ -f "$FIXTURE/apt/sources.list.d/ubuntu-airgap.sources" ]]
[[ -f "$FIXTURE/backup/ACTIVE" ]]
exit "${APT_EXIT:-0}"
STUB
chmod +x "$tmp/bin/apt-get"
export PATH="$tmp/bin:$PATH"

printf 'deb https://example.invalid/ubuntu resolute main\n' >"$tmp/apt/sources.list"
printf 'online sources\n' >"$tmp/apt/sources.list.d/vendor.sources"
printf 'custom preference\n' >"$tmp/apt/preferences.d/vendor"
printf 'repo|ubuntu|ubuntu|resolute|main|ubuntu.gpg\nrepo|vendor|vendor|resolute|main|vendor.gpg\npref|vendor.pref\n' >"$tmp/mirror/airgap-mirror.conf"
printf 'test Ubuntu key\n' >"$tmp/mirror/keys/ubuntu.gpg"
printf 'test key\n' >"$tmp/mirror/keys/vendor.gpg"
printf 'test pref\n' >"$tmp/mirror/vendor.pref"
run=(bash "$tmp/install.sh" install -m "$tmp/mirror" --no-upgrade --no-snaps --no-log)

snapshot() {
  local where="$1" path
  mkdir "$where"
  for path in "${paths[@]}"; do cp -a "$path" "$where/"; done
}
same_state() {
  diff -r --no-dereference "$1/apt" "$tmp/apt"
  diff -r --no-dereference "$1/backup" "$tmp/backup"
}
fails_with() {
  local expected="$1"
  shift
  if "$@" >"$tmp/run.log" 2>&1; then
    echo "expected install to fail" >&2
    cat "$tmp/run.log" >&2
    return 1
  fi
  grep -F "$expected" "$tmp/run.log"
}

snapshot "$tmp/original"
fails_with 'mirror failed to start' env SERVER_OK=0 "${run[@]}"
same_state "$tmp/original"
fails_with 'apt-get update failed' env APT_EXIT=100 "${run[@]}"
same_state "$tmp/original"
mv "$tmp/mirror/keys/vendor.gpg" "$tmp/key"
fails_with 'cannot stat' "${run[@]}"
same_state "$tmp/original"
mv "$tmp/key" "$tmp/mirror/keys/vendor.gpg"

"${run[@]}" >"$tmp/run.log"
b="$(cat "$tmp/backup/ACTIVE")"
test -f "$b/sources.list.d/vendor.sources"
test -f "$tmp/apt/apt.conf.d/90ubuntu-airgap"
test -f "$tmp/apt/keyrings/airgap-vendor.gpg"
# An online source appeared between invocations. A failed repeat install must
# leave it as it was and must not overwrite the original active backup.
printf 'new online source\n' >"$tmp/apt/sources.list.d/vendor.sources"
printf 'new mirror key\n' >"$tmp/mirror/keys/vendor.gpg"
printf 'new pin\n' >"$tmp/mirror/vendor.pref"
snapshot "$tmp/repeat"
fails_with 'apt-get update failed' env APT_EXIT=100 "${run[@]}"
same_state "$tmp/repeat"
test -z "$(find "$TMPDIR" -mindepth 1 -print -quit)"
rm "$tmp/apt/sources.list.d/vendor.sources"
bash "$tmp/install.sh" restore --no-log >"$tmp/run.log"
diff -r --no-dereference "$tmp/original/apt" "$tmp/apt"
test ! -e "$tmp/backup/ACTIVE"
