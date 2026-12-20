#!/usr/bin/env bash
# Helpers for test_memory_sync.bats — isolated environment for memory-sync.
# Everything lives under a mktemp dir; "remote" is a local directory and
# ssh/rsync are fake marker binaries that log their argv and emulate the
# remote locally (tests point MEMORY_REMOTE_PATH at a local dir).

# Used by test_memory_sync.bats (loaded via `load memory_sync_helpers`).
# shellcheck disable=SC2034
MS_REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

setup_memory_env() {
    export MS_TEST_DIR
    MS_TEST_DIR="$(mktemp -d)"
    export MS_LOCAL="$MS_TEST_DIR/local"       # CLAUDE_DIR
    export MS_REMOTE="$MS_TEST_DIR/remote"     # MEMORY_REMOTE_PATH (local dir)
    export MS_CONFIG="$MS_TEST_DIR/config"     # CLAUDE_MEMORY_SYNC_CONFIG_DIR
    export MS_FAKEBIN="$MS_TEST_DIR/fakebin"
    export FAKE_LOG="$MS_TEST_DIR/fake.log"
    export MS_MARKER="$MS_TEST_DIR/MARKER"     # payload marker: must never appear
    mkdir -p "$MS_LOCAL" "$MS_REMOTE" "$MS_CONFIG" "$MS_FAKEBIN"

    # Real tool paths, captured before fakebin is prepended to PATH.
    export REAL_RSYNC REAL_CP REAL_FLOCK REAL_SHA256SUM REAL_DATE REAL_MV REAL_LN REAL_REALPATH
    REAL_RSYNC="$(command -v rsync)"
    REAL_CP="$(command -v cp)"
    REAL_FLOCK="$(command -v flock)"
    REAL_SHA256SUM="$(command -v sha256sum)"
    REAL_DATE="$(command -v date)"
    REAL_MV="$(command -v mv)"
    REAL_LN="$(command -v ln)"
    REAL_REALPATH="$(command -v realpath)"

    make_fake_ssh_rsync

    export CLAUDE_MEMORY_SYNC_CONFIG_DIR="$MS_CONFIG"
    export PATH="$MS_FAKEBIN:$PATH"

    write_memory_config local
}

teardown_memory_env() {
    rm -rf "$MS_TEST_DIR"
}

# write_memory_config <local|user@host> [extra config lines...]
write_memory_config() {
    local host="$1"; shift
    {
        echo "CLAUDE_DIR=$MS_LOCAL"
        echo "MEMORY_REMOTE_HOST=$host"
        echo "MEMORY_REMOTE_PATH=$MS_REMOTE"
        echo "MEMORY_HOST_ID=testhost"
        if [[ "$host" != "local" ]]; then
            echo "MEMORY_SSH_IDENTITY=$MS_TEST_DIR/id_dummy"
            echo "SSH_PORT=2222"
            echo "SSH_CONNECT_TIMEOUT=5"
        fi
        for line in "$@"; do echo "$line"; done
    } > "$MS_CONFIG/config"
    if [[ "$host" != "local" ]]; then
        head -c 32 /dev/urandom | base64 > "$MS_TEST_DIR/id_dummy"
    fi
}

# Fake ssh: logs argv, then executes the remote command locally (the tests'
# "remote" paths are local directories, so this emulates the remote side).
# Fake rsync: logs argv, drops -e/--rsh + arg, strips user@host: prefixes,
# then delegates to the real rsync.
make_fake_ssh_rsync() {
    cat > "$MS_FAKEBIN/ssh" <<'EOF'
#!/usr/bin/env bash
echo "ssh $*" >> "$FAKE_LOG"
args=("$@")
cmd="${args[$((${#args[@]}-1))]}"
exec bash -c "$cmd"
EOF
    cat > "$MS_FAKEBIN/rsync" <<'EOF'
#!/usr/bin/env bash
echo "rsync $*" >> "$FAKE_LOG"
args=()
skip=0
for a in "$@"; do
    if [[ $skip == 1 ]]; then skip=0; continue; fi
    case "$a" in
        -e|--rsh) skip=1; continue ;;
    esac
    if [[ "$a" =~ ^[^/@]+@[^/:]+:(.*)$ ]]; then a="${BASH_REMATCH[1]}"; fi
    args+=("$a")
done
exec "$REAL_RSYNC" "${args[@]}"
EOF
    chmod +x "$MS_FAKEBIN/ssh" "$MS_FAKEBIN/rsync"
}

# approve_collect <relpath>... — write collect.allow entries with current hashes.
# Missing files get a dummy hash (they will be reported MISSING, never recreated).
approve_collect() {
    local p
    : > "$MS_CONFIG/collect.allow"
    for p in "$@"; do
        if [[ -f "$MS_LOCAL/$p" ]]; then
            ( cd "$MS_LOCAL" && sha256sum -- "$p" ) >> "$MS_CONFIG/collect.allow"
        else
            printf '%s  %s\n' "$(printf 'a%.0s' {1..64})" "$p" >> "$MS_CONFIG/collect.allow"
        fi
    done
}

# approve_sync <relpath>... — write sync.allow entries.
approve_sync() {
    local p
    : > "$MS_CONFIG/sync.allow"
    for p in "$@"; do
        echo "$p" >> "$MS_CONFIG/sync.allow"
    done
}

# make_local_file <relpath> <content> — create a file under CLAUDE_DIR.
make_local_file() {
    mkdir -p "$MS_LOCAL/$(dirname -- "$1")"
    printf '%s\n' "$2" > "$MS_LOCAL/$1"
}

# make_remote_file <relpath> <content> — create a file under remote current/.
make_remote_file() {
    mkdir -p "$MS_REMOTE/current/$(dirname -- "$1")"
    printf '%s\n' "$2" > "$MS_REMOTE/current/$1"
}

# tree_snapshot — sorted list of all paths under MS_TEST_DIR with content
# hashes and metadata (mode:size:mtime for files, target for symlinks), so
# zero-side-effect assertions compare content/metadata, not only path names.
# fake.log is excluded: marker binaries create it when invoked.
tree_snapshot() {
    ( cd "$MS_TEST_DIR" && find . -path ./fake.log -prune -o -print | sort | while IFS= read -r p; do
        if [[ -L "$p" ]]; then
            printf '%s|link->%s\n' "$p" "$(readlink -- "$p")"
        elif [[ -f "$p" ]]; then
            printf '%s|file|%s|%s\n' "$p" "$(stat -c '%a:%s:%Y' -- "$p")" "$(sha256sum -- "$p" | cut -c1-64)"
        else
            printf '%s|dir|%s\n' "$p" "$(stat -c '%a' -- "$p")"
        fi
      done )
}

# install_sabotage_flock — fake `flock` (shadows the real one via MS_FAKEBIN)
# that appends a marker line to $FLOCK_SABOTAGE_FILE before delegating to the
# real flock. Callers use it to place an edit at the lock boundary; memory-sync
# must gather or re-verify state afterwards and abort before unsafe writes.
install_sabotage_flock() {
    cat > "$MS_FAKEBIN/flock" <<'EOF'
#!/usr/bin/env bash
if [[ -n "${FLOCK_SABOTAGE_FILE:-}" ]]; then
    echo "EVIL-CONCURRENT-EDIT" >> "$FLOCK_SABOTAGE_FILE"
fi
exec "$REAL_FLOCK" "$@"
EOF
    chmod +x "$MS_FAKEBIN/flock"
}

# install_sabotage_cp — fake `cp` (shadows the real one via MS_FAKEBIN) with
# selectable sabotage modes, each driven by env vars (regexes match against
# the source / destination arguments):
#   CP_FAIL_MATCH=x                  exit 1 when src or dest matches x
#   CP_EDIT_SRC_BEFORE_MATCH=x       append EVIL to src BEFORE copying (src matches x)
#   CP_EDIT_SRC_BEFORE_DEST_MATCH=x  append EVIL to src BEFORE copying (dest matches x)
#   CP_EDIT_FILE=f + CP_EDIT_MATCH=x append EVIL to file f AFTER copying (dest matches x)
#   CP_EDIT_DEST_AFTER_MATCH=x       append EVIL to the destination temp AFTER copying
#   CP_CREATE_FILE=f + CP_CREATE_MATCH=x  create file f with EVIL content AFTER
#                                    copying (dest matches x)
#   CP_DELETE_FILE=f + CP_DELETE_MATCH=x  delete file f BEFORE copying (dest matches x)
#   CP_SWAP_SRC_SYMLINK_MATCH=x + CP_SWAP_TARGET=t  replace src with a symlink
#                                    to t AFTER copying (src matches x)
install_sabotage_cp() {
    cat > "$MS_FAKEBIN/cp" <<'EOF'
#!/usr/bin/env bash
src="${@: -2:1}"
dest="${@: -1}"
if [[ -n "${CP_FAIL_MATCH:-}" && ( "$src" =~ $CP_FAIL_MATCH || "$dest" =~ $CP_FAIL_MATCH ) ]]; then
    exit 1
fi
if [[ -n "${CP_DELETE_FILE:-}" && -n "${CP_DELETE_MATCH:-}" && "$dest" =~ $CP_DELETE_MATCH ]]; then
    rm -f -- "$CP_DELETE_FILE"
fi
if [[ -n "${CP_EDIT_SRC_BEFORE_MATCH:-}" && "$src" =~ $CP_EDIT_SRC_BEFORE_MATCH && -f "$src" ]]; then
    echo "EVIL-CONCURRENT-EDIT" >> "$src"
fi
if [[ -n "${CP_EDIT_SRC_BEFORE_DEST_MATCH:-}" && "$dest" =~ $CP_EDIT_SRC_BEFORE_DEST_MATCH && -f "$src" ]]; then
    echo "EVIL-CONCURRENT-EDIT" >> "$src"
fi
"$REAL_CP" "$@"
rc=$?
if [[ $rc -eq 0 && -n "${CP_EDIT_FILE:-}" && -n "${CP_EDIT_MATCH:-}" && "$dest" =~ $CP_EDIT_MATCH ]]; then
    echo "EVIL-CONCURRENT-EDIT" >> "$CP_EDIT_FILE"
fi
if [[ $rc -eq 0 && -n "${CP_EDIT_DEST_AFTER_MATCH:-}" && "$dest" =~ $CP_EDIT_DEST_AFTER_MATCH ]]; then
    echo "EVIL-UNPLANNED-CONTENT" >> "$dest"
fi
if [[ $rc -eq 0 && -n "${CP_CREATE_FILE:-}" && -n "${CP_CREATE_MATCH:-}" && "$dest" =~ $CP_CREATE_MATCH ]]; then
    mkdir -p -- "$(dirname -- "$CP_CREATE_FILE")"
    echo "EVIL-CONCURRENT-EDIT" > "$CP_CREATE_FILE"
fi
if [[ $rc -eq 0 && -n "${CP_SWAP_SRC_SYMLINK_MATCH:-}" && "$src" =~ $CP_SWAP_SRC_SYMLINK_MATCH ]]; then
    rm -f -- "$src"
    ln -s "${CP_SWAP_TARGET:-/nonexistent}" "$src"
fi
exit "$rc"
EOF
    chmod +x "$MS_FAKEBIN/cp"
}

# install_sabotage_mv — edit a source or destination immediately before the
# real mv. MV_EDIT_SOURCE_MATCH and MV_EDIT_DEST_MATCH are regexes.
install_sabotage_mv() {
    cat > "$MS_FAKEBIN/mv" <<'EOF'
#!/usr/bin/env bash
src="${@: -2:1}"
dest="${@: -1}"
if [[ -n "${MV_EDIT_SOURCE_MATCH:-}" && "$src" =~ $MV_EDIT_SOURCE_MATCH && -f "$src" ]]; then
    echo "EVIL-CONCURRENT-EDIT" >> "$src"
fi
if [[ -n "${MV_EDIT_DEST_MATCH:-}" && "$dest" =~ $MV_EDIT_DEST_MATCH && -f "$dest" ]]; then
    echo "EVIL-CONCURRENT-EDIT" >> "$dest"
fi
exec "$REAL_MV" "$@"
EOF
    chmod +x "$MS_FAKEBIN/mv"
}

# install_sabotage_ln — create a competing destination immediately before the
# real hard-link operation. LN_CREATE_FILE is the competing path, LN_CREATE_MATCH
# selects the destination, LN_CREATE_SRC_MATCH optionally selects the source,
# and LN_MARKER makes the injection happen only once. Optional
# LN_CREATE_SYMLINK_TARGET creates a symlink instead; LN_CREATE_CONTENT sets
# exact file content instead of the default EVIL-CONCURRENT-EDIT marker.
install_sabotage_ln() {
    cat > "$MS_FAKEBIN/ln" <<'EOF'
#!/usr/bin/env bash
src="${@: -2:1}"
dest="${@: -1}"
if [[ -n "${LN_CREATE_FILE:-}" && -n "${LN_CREATE_MATCH:-}" && "$dest" =~ $LN_CREATE_MATCH ]]; then
    if [[ -z "${LN_CREATE_SRC_MATCH:-}" || "$src" =~ $LN_CREATE_SRC_MATCH ]]; then
        if [[ -z "${LN_MARKER:-}" || ! -e "$LN_MARKER" ]]; then
            mkdir -p -- "$(dirname -- "$LN_CREATE_FILE")"
            if [[ -n "${LN_CREATE_SYMLINK_TARGET:-}" ]]; then
                "$REAL_LN" -s -- "$LN_CREATE_SYMLINK_TARGET" "$LN_CREATE_FILE"
            elif [[ -n "${LN_CREATE_CONTENT:-}" ]]; then
                printf '%s\n' "$LN_CREATE_CONTENT" > "$LN_CREATE_FILE"
            else
                echo "EVIL-CONCURRENT-EDIT" > "$LN_CREATE_FILE"
            fi
            if [[ -n "${LN_MARKER:-}" ]]; then : > "$LN_MARKER"; fi
        fi
    fi
fi
exec "$REAL_LN" "$@"
EOF
    chmod +x "$MS_FAKEBIN/ln"
}

# install_sabotage_realpath — fail realpath for arguments matching
# REALPATH_FAIL_MATCH. If REALPATH_FAIL_MARKER is set, failure starts only
# once that marker exists, allowing a preceding operation to complete first.
install_sabotage_realpath() {
    cat > "$MS_FAKEBIN/realpath" <<'EOF'
#!/usr/bin/env bash
target="${@: -1}"
if [[ -n "${REALPATH_FAIL_MATCH:-}" && "$target" =~ $REALPATH_FAIL_MATCH ]]; then
    if [[ -z "${REALPATH_FAIL_MARKER:-}" || -e "$REALPATH_FAIL_MARKER" ]]; then
        exit 1
    fi
fi
exec "$REAL_REALPATH" "$@"
EOF
    chmod +x "$MS_FAKEBIN/realpath"
}

# install_sabotage_sha256sum — fake `sha256sum`:
#   SHA_FAIL_MATCH=x   exit 1 when a file argument matches x (hash failure)
#   SHA_EDIT_MATCH=x   append EVIL to the file BEFORE hashing it (the returned
#                      hash then reflects the edited content)
install_sabotage_sha256sum() {
    cat > "$MS_FAKEBIN/sha256sum" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in
        -*) continue ;;
    esac
    if [[ -n "${SHA_FAIL_MATCH:-}" && "$a" =~ $SHA_FAIL_MATCH ]]; then
        exit 1
    fi
    if [[ -n "${SHA_EDIT_MATCH:-}" && "$a" =~ $SHA_EDIT_MATCH && -f "$a" ]]; then
        echo "EVIL-CONCURRENT-EDIT" >> "$a"
    fi
done
exec "$REAL_SHA256SUM" "$@"
EOF
    chmod +x "$MS_FAKEBIN/sha256sum"
}

# install_sabotage_ssh — fake `ssh` that fails (exit 255) when the remote
# command matches SSH_FAIL_MATCH, otherwise logs and executes locally like
# the standard fake.
install_sabotage_ssh() {
    cat > "$MS_FAKEBIN/ssh" <<'EOF'
#!/usr/bin/env bash
echo "ssh $*" >> "$FAKE_LOG"
args=("$@")
cmd="${args[$((${#args[@]}-1))]}"
if [[ -n "${SSH_FAIL_MATCH:-}" && "$cmd" =~ $SSH_FAIL_MATCH ]]; then
    exit 255
fi
exec bash -c "$cmd"
EOF
    chmod +x "$MS_FAKEBIN/ssh"
}

# install_fake_date — fake `date` returning a fixed timestamp (forces snapshot
# id collisions to exercise exclusive creation).
install_fake_date() {
    cat > "$MS_FAKEBIN/date" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    +%Y%m%dT%H%M%SZ)  printf '20260101T000000Z\n' ;;
    +%Y-%m-%dT%H:%M:%SZ) printf '2026-01-01T00:00:00Z\n' ;;
    *) exec "$REAL_DATE" "$@" ;;
esac
EOF
    chmod +x "$MS_FAKEBIN/date"
}
