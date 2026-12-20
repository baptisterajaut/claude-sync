#!/usr/bin/env bats

load memory_sync_helpers

setup() { setup_memory_env; }
teardown() { teardown_memory_env; }

# ---------------------------------------------------------------------------
# CLI / config validation
# ---------------------------------------------------------------------------

@test "memory-sync: no command shows usage and fails" {
    run bash "$MS_REPO_ROOT/memory-sync"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Usage:"* ]]
}

@test "memory-sync: --help and --version succeed" {
    run bash "$MS_REPO_ROOT/memory-sync" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage:"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" --version
    [ "$status" -eq 0 ]
    [[ "$output" == *"memory-sync"* ]]
}

@test "memory-sync: unknown command and unknown option fail" {
    run bash "$MS_REPO_ROOT/memory-sync" frobnicate
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown command"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" collect --bogus
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown option"* ]]
}

@test "memory-sync: missing config file is an error" {
    rm "$MS_CONFIG/config"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [[ "$output" == *"not configured"* ]]
}

@test "memory-sync: unknown config key rejected before any write" {
    # literal $(...) in the config value — must never be evaluated
    echo 'EVIL_KEY=$(touch '"$MS_MARKER"')' >> "$MS_CONFIG/config"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown config key"* ]]
    [ ! -e "$MS_MARKER" ]
    [ ! -e "$MS_CONFIG/lock" ]
}

@test "memory-sync: unsafe MEMORY_REMOTE_HOST rejected before writes" {
    local bad
    for bad in 'user@host; touch '"$MS_MARKER" 'user@ho st' 'user@-host' 'user@host:name' 'local;id' '@host' 'user@' 'user@ho..st' 'user@host.'; do
        write_memory_config "$bad"
        run bash "$MS_REPO_ROOT/memory-sync" collect --apply
        [ "$status" -eq 1 ]
        [[ "$output" == *"MEMORY_REMOTE_HOST"* ]]
        [ ! -e "$MS_MARKER" ]
        [ ! -e "$MS_CONFIG/lock" ]
    done
}

@test "memory-sync: unsafe MEMORY_HOST_ID rejected before writes" {
    local bad
    for bad in '../evil' '.hidden' 'has space' 'a/b' 'host;id' '-host' 'host.' ''; do
        write_memory_config local "MEMORY_HOST_ID=$bad"
        run bash "$MS_REPO_ROOT/memory-sync" sync --apply
        [ "$status" -eq 1 ]
        [ ! -e "$MS_CONFIG/lock" ]
        [ ! -e "$MS_MARKER" ]
    done
}

@test "memory-sync: unsafe MEMORY_REMOTE_PATH rejected before writes" {
    write_memory_config local "MEMORY_REMOTE_PATH=relative/path"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"absolute"* ]]
    write_memory_config local "MEMORY_REMOTE_PATH=$MS_REMOTE/has space"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_CONFIG/lock" ]
    write_memory_config local "MEMORY_REMOTE_PATH=$MS_REMOTE/../escape"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_CONFIG/lock" ]
}

@test "memory-sync: invalid SSH_PORT / SSH_CONNECT_TIMEOUT rejected" {
    write_memory_config local "SSH_PORT=0"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    write_memory_config local "SSH_PORT=70000"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    write_memory_config local "SSH_PORT=abc"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    write_memory_config local "SSH_CONNECT_TIMEOUT=0"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
}

@test "memory-sync: MEMORY_SSH_IDENTITY must be an existing regular non-symlink file" {
    write_memory_config user@host.example.com "MEMORY_SSH_IDENTITY=$MS_TEST_DIR/nonexistent"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [[ "$output" == *"MEMORY_SSH_IDENTITY"* ]]
    ln -s /etc/passwd "$MS_TEST_DIR/id_link"
    write_memory_config user@host.example.com "MEMORY_SSH_IDENTITY=$MS_TEST_DIR/id_link"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [[ "$output" == *"symlink"* ]]
}

@test "memory-sync: CLAUDE_DIR must exist, be absolute and not a symlink" {
    write_memory_config local "CLAUDE_DIR=relative"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    write_memory_config local "CLAUDE_DIR=$MS_TEST_DIR/nonexistent"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    ln -s "$MS_LOCAL" "$MS_TEST_DIR/local_link"
    write_memory_config local "CLAUDE_DIR=$MS_TEST_DIR/local_link"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [[ "$output" == *"symlink"* ]]
}

# ---------------------------------------------------------------------------
# collect — dry-run guarantees
# ---------------------------------------------------------------------------

@test "collect dry-run: prints paths+hashes, zero side effects, zero network (local mode)" {
    make_local_file CLAUDE.md "secret content line"
    make_local_file projects/app/memory/app.md "memory"
    approve_collect CLAUDE.md projects/app/memory/app.md
    local before after
    before="$(tree_snapshot)"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK       CLAUDE.md"* ]]
    [[ "$output" == *"OK       projects/app/memory/app.md"* ]]
    after="$(tree_snapshot)"
    [ "$before" == "$after" ]
    [ ! -e "$FAKE_LOG" ]
}

@test "collect dry-run: zero network calls in ssh mode" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "content"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 0 ]
    [ ! -e "$FAKE_LOG" ]
    [ ! -e "$MS_CONFIG/lock" ]
}

@test "collect dry-run: never prints file content" {
    make_local_file CLAUDE.md "TOPSECRET-CONTENT-XYZ"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 0 ]
    [[ "$output" != *"TOPSECRET-CONTENT-XYZ"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" collect --dry-run
    [[ "$output" != *"TOPSECRET-CONTENT-XYZ"* ]]
}

@test "collect dry-run: stale hash reported, exit 1" {
    make_local_file CLAUDE.md "v1"
    approve_collect CLAUDE.md
    make_local_file CLAUDE.md "v2 changed"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [[ "$output" == *"STALE    CLAUDE.md"* ]]
}

@test "collect dry-run: missing approved file reported, exit 1" {
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [[ "$output" == *"MISSING  CLAUDE.md"* ]]
}

# ---------------------------------------------------------------------------
# collect — apply
# ---------------------------------------------------------------------------

@test "collect apply: stages, transfers one-way, writes valid JSON manifest, keeps lock" {
    make_local_file CLAUDE.md "claude content"
    make_local_file projects/app/memory/app.md "memory content"
    make_local_file hooks/pre "hook data"
    approve_collect CLAUDE.md projects/app/memory/app.md hooks/pre
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
    [ -f "$MS_REMOTE/incoming/testhost/projects/app/memory/app.md" ]
    [ -f "$MS_REMOTE/incoming/testhost/hooks/pre" ]
    cmp "$MS_LOCAL/CLAUDE.md" "$MS_REMOTE/incoming/testhost/CLAUDE.md"
    # manifest exists and is valid JSON with matching hashes
    local manifest
    manifest="$(ls "$MS_REMOTE/incoming/testhost/"manifest-*.json)"
    [ -n "$manifest" ]
    run jq -e . "$manifest"
    [ "$status" -eq 0 ]
    run jq -r '.files[].path' "$manifest"
    [[ "$output" == *"CLAUDE.md"* ]]
    [[ "$output" == *"projects/app/memory/app.md"* ]]
    local h
    h="$(cd "$MS_LOCAL" && sha256sum CLAUDE.md | cut -c1-64)"
    run jq -r --arg p "CLAUDE.md" '.files[] | select(.path==$p) | .sha256' "$manifest"
    [ "$output" == "$h" ]
    # lock file persists (never unlinked), staging cleaned up
    [ -e "$MS_CONFIG/lock" ]
    ! ls -d "$MS_CONFIG"/.staging.* >/dev/null 2>&1 || false
}

@test "collect apply: stale hash aborts before any transfer" {
    make_local_file CLAUDE.md "v1"
    approve_collect CLAUDE.md
    make_local_file CLAUDE.md "v2"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"aborting before any transfer"* ]]
    [ ! -e "$MS_REMOTE/incoming" ]
}

@test "collect apply: missing approved file reported and skipped, others transferred" {
    make_local_file CLAUDE.md "present"
    approve_collect CLAUDE.md projects/app/memory/app.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"MISSING  projects/app/memory/app.md"* ]]
    [ -f "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
    [ ! -e "$MS_REMOTE/incoming/testhost/projects/app/memory/app.md" ]
    # missing file is never recreated locally
    [ ! -e "$MS_LOCAL/projects/app/memory/app.md" ]
}

@test "collect apply: missing entry before a valid entry keeps path/hash pairs aligned" {
    make_local_file CLAUDE.md "present"
    approve_collect projects/app/memory/missing.md CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"MISSING  projects/app/memory/missing.md"* ]]
    [ -f "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
    cmp "$MS_LOCAL/CLAUDE.md" "$MS_REMOTE/incoming/testhost/CLAUDE.md"
    [ ! -e "$MS_REMOTE/incoming/testhost/projects/app/memory/missing.md" ]
}

@test "collect apply: invalid collect.allow line rejected before writes" {
    make_local_file CLAUDE.md "x"
    echo "not-a-hash  CLAUDE.md" > "$MS_CONFIG/collect.allow"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"invalid collect.allow line"* ]]
    [ ! -e "$MS_CONFIG/lock" ]
    [ ! -e "$MS_REMOTE/incoming" ]
}

@test "collect allow: unsafe/unapproved paths rejected" {
    local bad
    for bad in \
        '../evil.md' \
        '/etc/passwd' \
        'CLAUDE.local.md' \
        'settings.json' \
        'credentials.json' \
        '.env' \
        'hooks/../../../etc/passwd' \
        'projects/app/memory/other.txt' \
        'projects/app/memory/.hidden.md' \
        'projects/app/memory/sub/nested.md' \
        'projects/app/other/app.md' \
        'projects/--double/memory/x.md' \
        'projects/-/memory/x.md' \
        'projects/-ho st/memory/x.md' \
        'projects/-home;id/memory/x.md' \
        'projects/-home/memory/no-extension' \
        'hooks/sub/dir' \
        'hooks/.hidden' \
        'hooks/has space' \
        'hooks/back\slash' \
        'hooks/semi;colon' \
        'hooks/dollar$(id)' \
        'projects//memory/app.md' \
        'projects/./memory/app.md' \
        'randomfile.txt' \
        'hooks/key.pem' \
        'hooks/id_rsa' \
        ; do
        make_local_file CLAUDE.md "x"
        printf '%s  %s\n' "$(printf 'a%.0s' {1..64})" "$bad" > "$MS_CONFIG/collect.allow"
        run bash "$MS_REPO_ROOT/memory-sync" collect --apply
        [ "$status" -eq 1 ]
        [[ "$output" == *"unsafe or unapproved path"* ]]
        [ ! -e "$MS_CONFIG/lock" ]
        [ ! -e "$MS_MARKER" ]
    done
}

@test "collect: symlinked approved file refused" {
    make_local_file real.md "data"
    mkdir -p "$MS_LOCAL/projects/app/memory"
    ln -s "$MS_LOCAL/real.md" "$MS_LOCAL/projects/app/memory/app.md"
    approve_collect projects/app/memory/app.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"UNSAFE"* ]]
    [ ! -e "$MS_REMOTE/incoming" ]
}

@test "collect: symlink in parent directory refused" {
    mkdir -p "$MS_TEST_DIR/elsewhere/app/memory"
    echo "data" > "$MS_TEST_DIR/elsewhere/app/memory/app.md"
    ln -s "$MS_TEST_DIR/elsewhere" "$MS_LOCAL/projects"
    approve_collect projects/app/memory/app.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"UNSAFE"* ]]
    [ ! -e "$MS_REMOTE/incoming" ]
}

@test "collect apply: host namespacing — different host IDs land in different dirs" {
    make_local_file CLAUDE.md "shared content"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    write_memory_config local "MEMORY_HOST_ID=otherhost"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
    [ -f "$MS_REMOTE/incoming/otherhost/CLAUDE.md" ]
}

@test "collect apply: collision never overwrites remote content" {
    make_local_file CLAUDE.md "version one"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    # local content changes and is re-approved with the new hash
    make_local_file CLAUDE.md "version two"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"COLLISION  CLAUDE.md"* ]]
    grep -q "version one" "$MS_REMOTE/incoming/testhost/CLAUDE.md"
    ! grep -q "version two" "$MS_REMOTE/incoming/testhost/CLAUDE.md" || false
}

@test "collect apply ssh mode: one-way rsync argv and hardened ssh argv" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "content"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [ -e "$FAKE_LOG" ]
    # one-way rsync flags
    grep -q -- '--ignore-existing' "$FAKE_LOG"
    grep -q -- '--safe-links' "$FAKE_LOG"
    grep -q -- '--no-links' "$FAKE_LOG"
    grep -q -- '--protect-args' "$FAKE_LOG"
    grep -q -- '--from0' "$FAKE_LOG"
    grep -q -- '--files-from=-' "$FAKE_LOG"
    # hardened ssh options
    grep -q -- 'BatchMode=yes' "$FAKE_LOG"
    grep -q -- 'StrictHostKeyChecking=yes' "$FAKE_LOG"
    grep -q -- 'IdentitiesOnly=yes' "$FAKE_LOG"
    grep -q -- '-i .*/id_dummy' "$FAKE_LOG"
    grep -q -- '-p 2222' "$FAKE_LOG"
    grep -q -- 'ConnectTimeout=5' "$FAKE_LOG"
    # never any delete flag
    ! grep -q -- '--delete' "$FAKE_LOG" || false
    # files actually arrived (fake rsync emulated the transfer)
    [ -f "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
}

@test "collect apply: hooks are saved as data, never executed" {
    mkdir -p "$MS_LOCAL/hooks"
    printf '#!/bin/sh\ntouch %s\n' "$MS_MARKER" > "$MS_LOCAL/hooks/evil"
    chmod +x "$MS_LOCAL/hooks/evil"
    approve_collect hooks/evil
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [ ! -e "$MS_MARKER" ]
    [ -f "$MS_REMOTE/incoming/testhost/hooks/evil" ]
    cmp "$MS_LOCAL/hooks/evil" "$MS_REMOTE/incoming/testhost/hooks/evil"
}

# ---------------------------------------------------------------------------
# sync — dry-run and three-way behaviour (local mode)
# ---------------------------------------------------------------------------

@test "sync: missing sync.allow is an error" {
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 1 ]
    [[ "$output" == *"sync.allow"* ]]
}

@test "sync: unsafe path in sync.allow rejected before writes" {
    echo "../evil" > "$MS_CONFIG/sync.allow"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"unsafe or unapproved path"* ]]
    [ ! -e "$MS_CONFIG/lock" ]
    echo "settings.json" > "$MS_CONFIG/sync.allow"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_CONFIG/lock" ]
}

@test "sync dry-run: local-only approved file would-push, zero side effects" {
    make_local_file CLAUDE.md "content"
    approve_sync CLAUDE.md
    local before after
    before="$(tree_snapshot)"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"would-push   CLAUDE.md"* ]]
    after="$(tree_snapshot)"
    [ "$before" == "$after" ]
    [ ! -e "$MS_CONFIG/lock" ]
    [ ! -e "$FAKE_LOG" ]
}

@test "sync apply: local-only file pushed, base updated, snapshot taken" {
    make_local_file CLAUDE.md "content v1"
    make_local_file projects/app/memory/app.md "mem"
    approve_sync CLAUDE.md projects/app/memory/app.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"pushed      CLAUDE.md"* ]]
    [ -f "$MS_REMOTE/current/CLAUDE.md" ]
    [ -f "$MS_REMOTE/current/projects/app/memory/app.md" ]
    cmp "$MS_LOCAL/CLAUDE.md" "$MS_REMOTE/current/CLAUDE.md"
    # base mirrors local
    [ -f "$MS_CONFIG/last-sync/CLAUDE.md" ]
    cmp "$MS_LOCAL/CLAUDE.md" "$MS_CONFIG/last-sync/CLAUDE.md"
    # snapshot of pre-sync local state exists on the remote
    local snap
    snap="$(ls -d "$MS_REMOTE/snapshots/"*)"
    [ -f "$snap/local/CLAUDE.md" ]
    grep -q "content v1" "$snap/local/CLAUDE.md"
    # lock persists
    [ -e "$MS_CONFIG/lock" ]
}

@test "sync apply: remote-only approved file is pulled" {
    make_remote_file CLAUDE.md "from remote"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"would-pull   CLAUDE.md"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"pulled      CLAUDE.md"* ]]
    [ -f "$MS_LOCAL/CLAUDE.md" ]
    grep -q "from remote" "$MS_LOCAL/CLAUDE.md"
    [ -f "$MS_CONFIG/last-sync/CLAUDE.md" ]
}

@test "sync apply: local change (remote == base) is pushed" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_local_file CLAUDE.md "v2 local edit"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [[ "$output" == *"would-push   CLAUDE.md  (local changed)"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    grep -q "v2 local edit" "$MS_REMOTE/current/CLAUDE.md"
    grep -q "v2 local edit" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "sync apply: remote change (local == base) is pulled" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_remote_file CLAUDE.md "v2 remote edit"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [[ "$output" == *"would-pull   CLAUDE.md  (remote changed)"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    grep -q "v2 remote edit" "$MS_LOCAL/CLAUDE.md"
    grep -q "v2 remote edit" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "sync apply: identical change on both sides only updates base (no transfer)" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_local_file CLAUDE.md "v2 same everywhere"
    make_remote_file CLAUDE.md "v2 same everywhere"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"base-update  CLAUDE.md"* ]]
    [[ "$output" != *"would-push"* ]]
    [[ "$output" != *"would-pull"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"base-update  CLAUDE.md"* ]]
    [[ "$output" != *"would-push"* ]]
    [[ "$output" != *"would-pull"* ]]
    [[ "$output" == *"0 pushed, 0 pulled"* ]]
    grep -q "v2 same everywhere" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "sync apply: same new file on both sides only updates base" {
    make_local_file CLAUDE.md "brand new identical"
    make_remote_file CLAUDE.md "brand new identical"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"base-update  CLAUDE.md  (same new file on both sides)"* ]]
    [[ "$output" == *"0 pushed, 0 pulled"* ]]
    [ -f "$MS_CONFIG/last-sync/CLAUDE.md" ]
}

@test "sync: conflict when both sides changed differently — apply aborts, nothing transferred" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_local_file CLAUDE.md "local edit"
    make_remote_file CLAUDE.md "remote edit"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 1 ]
    [[ "$output" == *"CONFLICT     CLAUDE.md"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"aborting apply"* ]]
    # remote untouched, base untouched
    grep -q "remote edit" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "local edit" "$MS_REMOTE/current/CLAUDE.md" || false
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "sync: local deletion never propagates — conflict, apply aborts, remote keeps file" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    rm "$MS_LOCAL/CLAUDE.md"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 1 ]
    [[ "$output" == *"deleted locally"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ -f "$MS_REMOTE/current/CLAUDE.md" ]
    [ -f "$MS_CONFIG/last-sync/CLAUDE.md" ]
}

@test "sync: remote deletion never propagates — conflict, apply aborts, local keeps file" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    rm "$MS_REMOTE/current/CLAUDE.md"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"deleted remotely"* ]]
    [ -f "$MS_LOCAL/CLAUDE.md" ]
}

@test "sync: unapproved files are ignored (local and remote)" {
    make_local_file CLAUDE.md "approved"
    make_local_file projects/other/memory/other.md "unapproved local"
    make_remote_file projects/third/memory/third.md "unapproved remote"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [[ "$output" != *"other.md"* ]]
    [[ "$output" == *"ignored      projects/third/memory/third.md"* ]]
    [ ! -e "$MS_REMOTE/current/projects/other/memory/other.md" ]
    [ ! -e "$MS_LOCAL/projects/third/memory/third.md" ]
}

@test "sync apply: hooks are copied as data, never executed" {
    mkdir -p "$MS_LOCAL/hooks"
    printf '#!/bin/sh\ntouch %s\n' "$MS_MARKER" > "$MS_LOCAL/hooks/evil"
    chmod +x "$MS_LOCAL/hooks/evil"
    approve_sync hooks/evil
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [ ! -e "$MS_MARKER" ]
    [ -f "$MS_REMOTE/current/hooks/evil" ]
    cmp "$MS_LOCAL/hooks/evil" "$MS_REMOTE/current/hooks/evil"
    # and pulling a hook back does not execute it either
    rm "$MS_LOCAL/hooks/evil"
    make_remote_file hooks/evil2 "$(printf '#!/bin/sh\ntouch %s' "$MS_MARKER")"
    approve_sync hooks/evil hooks/evil2
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ ! -e "$MS_MARKER" ]
}

@test "sync apply: snapshots capture pre-sync local and remote state" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_local_file CLAUDE.md "v2"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    # two snapshots exist; the newest one holds pre-sync state (local v2, remote v1)
    local snaps newest
    snaps="$(ls -d "$MS_REMOTE/snapshots/"*)"
    [ "$(echo "$snaps" | wc -l)" -eq 2 ]
    newest="$(echo "$snaps" | sort | tail -1)"
    grep -q "^v2$" "$newest/local/CLAUDE.md"
    grep -q "^v1$" "$newest/remote/CLAUDE.md"
    # base mirrors post-sync local
    grep -q "^v2$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

# ---------------------------------------------------------------------------
# sync — locking
# ---------------------------------------------------------------------------

@test "sync apply: persistent flock — dry-run takes none, held lock fails apply fast" {
    make_local_file CLAUDE.md "content"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 0 ]
    [ ! -e "$MS_CONFIG/lock" ]
    # hold the lock in the background, then apply must fail immediately
    flock "$MS_CONFIG/lock" -c 'sleep 2' &
    local holder=$!
    sleep 0.3
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"lock"* ]]
    # wait for the holder to exit and release the lock (its child inherits the
    # lock fd, so killing the parent is not enough)
    wait "$holder" 2>/dev/null || true
    # after the holder releases, apply succeeds and the lock file persists
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [ -e "$MS_CONFIG/lock" ]
}

# ---------------------------------------------------------------------------
# sync — ssh mode with fake ssh/rsync markers
# ---------------------------------------------------------------------------

@test "sync dry-run ssh mode: may read remote via ssh, but no rsync and no writes" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "content"
    approve_sync CLAUDE.md
    local before after
    before="$(tree_snapshot)"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"would-push   CLAUDE.md"* ]]
    [ -e "$FAKE_LOG" ]
    grep -q '^ssh ' "$FAKE_LOG"
    ! grep -q '^rsync ' "$FAKE_LOG" || false
    after="$(tree_snapshot)"
    [ "$before" == "$after" ]
    [ ! -e "$MS_CONFIG/lock" ]
}

@test "sync apply ssh mode: push and pull work through fake ssh/rsync with hardened argv" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/current/CLAUDE.md" ]
    grep -q -- 'BatchMode=yes' "$FAKE_LOG"
    grep -q -- 'StrictHostKeyChecking=yes' "$FAKE_LOG"
    grep -q -- 'IdentitiesOnly=yes' "$FAKE_LOG"
    ! grep -q -- '--delete' "$FAKE_LOG" || false
    # remote edit -> pull over ssh
    : > "$FAKE_LOG"
    make_remote_file CLAUDE.md "v2 remote"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"pulled      CLAUDE.md"* ]]
    grep -q "v2 remote" "$MS_LOCAL/CLAUDE.md"
    grep -q '^rsync ' "$FAKE_LOG"
    grep -q -- '--protect-args' "$FAKE_LOG"
}

@test "sync ssh mode: local base is read locally, never over ssh" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    : > "$FAKE_LOG"
    run bash "$MS_REPO_ROOT/memory-sync" sync
    [ "$status" -eq 0 ]
    ! grep -q 'last-sync' "$FAKE_LOG" || false
}

@test "memory-sync: unsafe config rejected before writes even in ssh mode" {
    write_memory_config 'user@host; touch '"$MS_MARKER"
    make_local_file CLAUDE.md "x"
    approve_collect CLAUDE.md
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_MARKER" ]
    [ ! -e "$FAKE_LOG" ]
    [ ! -e "$MS_CONFIG/lock" ]
    [ ! -e "$MS_REMOTE/incoming" ]
    [ ! -e "$MS_REMOTE/current" ]
}

# ---------------------------------------------------------------------------
# Issue 1: real Claude project memory paths (leading-hyphen project dirs,
# arbitrary safe *.md memory basenames) must be accepted
# ---------------------------------------------------------------------------

REAL_PATHS=(
    "projects/-home-poki/memory/MEMORY.md"
    "projects/-mnt-world-projets-llms/memory/ai-box-access-layout.md"
    "projects/-mnt-world-projets-amber/memory/2-0-status-doc-audience.md"
)

@test "real Claude memory paths: collect dry-run and apply accept them" {
    local p
    for p in "${REAL_PATHS[@]}"; do
        make_local_file "$p" "content of $p"
    done
    approve_collect "${REAL_PATHS[@]}"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 0 ]
    for p in "${REAL_PATHS[@]}"; do
        [[ "$output" == *"OK       $p"* ]]
    done
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    for p in "${REAL_PATHS[@]}"; do
        [ -f "$MS_REMOTE/incoming/testhost/$p" ]
        cmp "$MS_LOCAL/$p" "$MS_REMOTE/incoming/testhost/$p"
    done
}

@test "real Claude memory paths: sync pushes and pulls them" {
    local p
    for p in "${REAL_PATHS[@]}"; do
        make_local_file "$p" "content of $p"
    done
    approve_sync "${REAL_PATHS[@]}"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    for p in "${REAL_PATHS[@]}"; do
        [ -f "$MS_REMOTE/current/$p" ]
        [ -f "$MS_CONFIG/last-sync/$p" ]
    done
    # remote edit of the leading-hyphen MEMORY.md path is pulled back
    make_remote_file "projects/-home-poki/memory/MEMORY.md" "remote edit of MEMORY.md"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"pulled      projects/-home-poki/memory/MEMORY.md"* ]]
    grep -q "remote edit of MEMORY.md" "$MS_LOCAL/projects/-home-poki/memory/MEMORY.md"
}

@test "real Claude memory paths: memory basename no longer tied to project name" {
    # same project dir, several differently-named memory files
    make_local_file "projects/-home-poki/memory/MEMORY.md" "index"
    make_local_file "projects/-home-poki/memory/topic-one.md" "topic one"
    make_local_file "projects/-home-poki/memory/2-0-status.md" "status"
    approve_sync "projects/-home-poki/memory/MEMORY.md" "projects/-home-poki/memory/topic-one.md" "projects/-home-poki/memory/2-0-status.md"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/current/projects/-home-poki/memory/MEMORY.md" ]
    [ -f "$MS_REMOTE/current/projects/-home-poki/memory/topic-one.md" ]
    [ -f "$MS_REMOTE/current/projects/-home-poki/memory/2-0-status.md" ]
}

@test "leading-hyphen project components still reject traversal and metacharacters" {
    local bad
    for bad in \
        'projects/../memory/x.md' \
        'projects/-../memory/x.md' \
        'projects/-ho st/memory/x.md' \
        'projects/-home;id/memory/x.md' \
        'projects/-home/memory/../../x.md' \
        'projects/-home/memory/.hidden.md' \
        'projects/-home/memory/x.txt' \
        'projects/--double/memory/x.md' \
        ; do
        echo "$bad" > "$MS_CONFIG/sync.allow"
        run bash "$MS_REPO_ROOT/memory-sync" sync --apply
        [ "$status" -eq 1 ]
        [[ "$output" == *"unsafe or unapproved path"* ]]
        [ ! -e "$MS_CONFIG/lock" ]
        [ ! -e "$MS_MARKER" ]
    done
}

# ---------------------------------------------------------------------------
# Issue 2: absolute paths may contain dotfile components (.ssh, .config);
# host IDs stay strict; MEMORY_REMOTE_PATH=/ is rejected
# ---------------------------------------------------------------------------

@test "MEMORY_SSH_IDENTITY with dotfile directory (.ssh) is accepted" {
    mkdir -p "$MS_TEST_DIR/home/poki/.ssh"
    head -c 32 /dev/urandom | base64 > "$MS_TEST_DIR/home/poki/.ssh/id_ed25519_memory"
    write_memory_config user@host.example.com \
        "MEMORY_SSH_IDENTITY=$MS_TEST_DIR/home/poki/.ssh/id_ed25519_memory"
    make_local_file CLAUDE.md "content"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 0 ]
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
    grep -q -- "-i $MS_TEST_DIR/home/poki/.ssh/id_ed25519_memory" "$FAKE_LOG"
}

@test "MEMORY_SSH_IDENTITY rejects dot-dot and metacharacter components" {
    mkdir -p "$MS_TEST_DIR/home/poki/.ssh"
    head -c 32 /dev/urandom | base64 > "$MS_TEST_DIR/home/poki/.ssh/id_ok"
    # the path below resolves (via /../) to an EXISTING file, so validation
    # must reject it because of the '..' component, not because it is missing
    head -c 32 /dev/urandom | base64 > "$MS_TEST_DIR/home/poki/id_ok"
    write_memory_config user@host.example.com \
        "MEMORY_SSH_IDENTITY=$MS_TEST_DIR/home/poki/.ssh/../id_ok"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [[ "$output" == *"unsafe component"* ]]
    [[ "$output" == *"MEMORY_SSH_IDENTITY"* ]]
    write_memory_config user@host.example.com \
        "MEMORY_SSH_IDENTITY=$MS_TEST_DIR/home/po ki/.ssh/id_ok"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 1 ]
    [ ! -e "$MS_CONFIG/lock" ]
}

@test "MEMORY_REMOTE_PATH with dotfile components is accepted" {
    write_memory_config local "MEMORY_REMOTE_PATH=$MS_REMOTE/.memory-store"
    make_local_file CLAUDE.md "content"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/.memory-store/incoming/testhost/CLAUDE.md" ]
}

@test "MEMORY_REMOTE_PATH=/ is rejected before any write" {
    write_memory_config local "MEMORY_REMOTE_PATH=/"
    make_local_file CLAUDE.md "content"
    approve_collect CLAUDE.md
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"root directory"* ]]
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_CONFIG/lock" ]
    [ ! -e /current ]
    [ ! -e /incoming ]
}

@test "MEMORY_REMOTE_PATH still rejects dot-dot, empty and metacharacter components" {
    write_memory_config local "MEMORY_REMOTE_PATH=$MS_REMOTE/../escape"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    write_memory_config local "MEMORY_REMOTE_PATH=$MS_REMOTE//double"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    write_memory_config local "MEMORY_REMOTE_PATH=$MS_REMOTE/a;b"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_CONFIG/lock" ]
}

@test "CLAUDE_DIR with dotfile directory (.claude) is accepted" {
    mkdir -p "$MS_TEST_DIR/home/poki/.claude"
    write_memory_config local "CLAUDE_DIR=$MS_TEST_DIR/home/poki/.claude"
    echo "content" > "$MS_TEST_DIR/home/poki/.claude/CLAUDE.md"
    ( cd "$MS_TEST_DIR/home/poki/.claude" && sha256sum CLAUDE.md ) > "$MS_CONFIG/collect.allow"
    run bash "$MS_REPO_ROOT/memory-sync" collect
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK       CLAUDE.md"* ]]
}

@test "MEMORY_HOST_ID stays strict (no leading hyphen or dot)" {
    local bad
    for bad in '-host' '.host' 'host.' 'ho st' 'host;x'; do
        write_memory_config local "MEMORY_HOST_ID=$bad"
        run bash "$MS_REPO_ROOT/memory-sync" collect --apply
        [ "$status" -eq 1 ]
        [ ! -e "$MS_CONFIG/lock" ]
    done
    write_memory_config local "MEMORY_HOST_ID=my-host_1.2"
    make_local_file CLAUDE.md "x"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/incoming/my-host_1.2/CLAUDE.md" ]
}

# ---------------------------------------------------------------------------
# Issue 3: plan/transfer race — staged, hash-verified-before-write transfers
# ---------------------------------------------------------------------------

@test "race: local edit after planning cannot overwrite the push destination" {
    make_local_file CLAUDE.md "planned content"
    approve_sync CLAUDE.md
    # concurrent edit lands after the (post-lock) gather, during staging
    install_sabotage_cp
    export CP_EDIT_SRC_BEFORE_MATCH="$MS_LOCAL/"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"local file changed after planning"* ]]
    # the concurrent edit happened locally but reached no destination
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_LOCAL/CLAUDE.md"
    [ ! -e "$MS_REMOTE/current" ]
    [ ! -e "$MS_CONFIG/last-sync" ]
}

@test "race: remote edit after planning cannot overwrite local, parent not created" {
    make_remote_file projects/app/memory/app.md "planned remote content"
    approve_sync projects/app/memory/app.md
    install_sabotage_cp
    export CP_EDIT_SRC_BEFORE_MATCH="$MS_REMOTE/current/"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"remote file changed after planning"* ]]
    # not even the local parent directory may be created before verification
    [ ! -e "$MS_LOCAL/projects" ]
    [ ! -e "$MS_LOCAL/projects/app/memory/app.md" ]
    [ ! -e "$MS_CONFIG/last-sync" ]
}

@test "race: local edit during push transfer — destination gets planned content, base update aborts" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_local_file CLAUDE.md "v2"
    install_sabotage_cp
    export CP_EDIT_FILE="$MS_LOCAL/CLAUDE.md"
    export CP_EDIT_MATCH='remote/current'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"aborting base update"* ]]
    # the push transferred the verified staged (planned) content, not the
    # concurrently-edited live file
    grep -q "^v2$" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "EVIL-CONCURRENT-EDIT" "$MS_REMOTE/current/CLAUDE.md" || false
    # the base update aborted: base still holds the previous synced state
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
    ! grep -q "EVIL-CONCURRENT-EDIT" "$MS_CONFIG/last-sync/CLAUDE.md" || false
    # and the concurrent edit is visible locally (it happened, just not propagated)
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_LOCAL/CLAUDE.md"
}

@test "race: collect re-hash of staged copies catches edits after preflight" {
    make_local_file CLAUDE.md "approved content"
    approve_collect CLAUDE.md
    install_sabotage_cp
    export CP_EDIT_SRC_BEFORE_MATCH="$MS_LOCAL/"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"staged copy"* ]]
    [ ! -e "$MS_REMOTE/incoming" ]
}

@test "collect apply: lock is taken before source preflight" {
    make_local_file CLAUDE.md "approved content"
    approve_collect CLAUDE.md
    install_sabotage_flock
    export FLOCK_SABOTAGE_FILE="$MS_LOCAL/CLAUDE.md"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"stale or unsafe"* ]]
    [ ! -e "$MS_REMOTE/incoming" ]
}

# ===========================================================================
# Issue 1: fail-closed enumeration and hashing
# ===========================================================================

@test "enum: ssh listing failure is fatal with pre-existing remote content (no fail-open overwrite)" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "vDIVERGED remote"
    approve_sync CLAUDE.md
    install_sabotage_ssh
    export SSH_FAIL_MATCH='find'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"enumerate remote directory"* ]]
    # fail-open would have treated the remote as empty and pushed v2 over
    # vDIVERGED — the remote content must be untouched
    grep -q "vDIVERGED remote" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "v2 local" "$MS_REMOTE/current/CLAUDE.md" || false
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
    grep -q "v2 local" "$MS_LOCAL/CLAUDE.md"
}

@test "enum: local remote-dir listing failure is fatal (chmod 000), content preserved" {
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "remote content"
    approve_sync CLAUDE.md
    chmod 000 "$MS_REMOTE/current"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"enumerate"* ]]
    chmod 755 "$MS_REMOTE/current"
    grep -q "remote content" "$MS_REMOTE/current/CLAUDE.md"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "enum: base listing failure is fatal (chmod 000)" {
    make_local_file CLAUDE.md "v1"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    approve_sync CLAUDE.md
    chmod 000 "$MS_CONFIG/last-sync"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"enumerate"* ]]
    chmod 755 "$MS_CONFIG/last-sync"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
    [ ! -e "$MS_REMOTE/current" ]
}

@test "enum: local hash failure is fatal — file not mistaken for absent (no pull overwrite)" {
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_sha256sum
    export SHA_FAIL_MATCH="$MS_LOCAL/CLAUDE.md"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"failed to hash local file"* ]]
    # fail-open would have stored an empty local hash, planned a pull and
    # overwritten the local file with the remote v1
    grep -q "v2 local" "$MS_LOCAL/CLAUDE.md"
    grep -q "^v1$" "$MS_REMOTE/current/CLAUDE.md"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "enum: remote path that exists but is not a directory is fatal" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    echo "i am a file" > "$MS_REMOTE/current"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"not a directory"* ]]
    [ ! -e "$MS_CONFIG/last-sync" ]
}

# ===========================================================================
# Issue 2: snapshot disclosure — sources staged+verified before remote writes
# ===========================================================================

@test "snapshot: live-source edit after staging cannot disclose into snapshot or push" {
    make_local_file CLAUDE.md "planned content"
    approve_sync CLAUDE.md
    install_sabotage_cp
    # edit the live local file right after the staging copy was made
    export CP_EDIT_FILE="$MS_LOCAL/CLAUDE.md"
    export CP_EDIT_MATCH='sync-staging'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"aborting base update"* ]]
    local snap
    snap="$(ls -d "$MS_REMOTE/snapshots/"*)"
    # snapshot and push used the verified staged content, not the live file
    grep -q "planned content" "$snap/local/CLAUDE.md"
    ! grep -q "EVIL-CONCURRENT-EDIT" "$snap/local/CLAUDE.md" || false
    grep -q "planned content" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -rq "EVIL-CONCURRENT-EDIT" "$MS_REMOTE" || false
    # the edit is still visible locally and the base update aborted
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_LOCAL/CLAUDE.md"
    [ ! -e "$MS_CONFIG/last-sync" ]
}

@test "snapshot: symlink swap of the live source after staging discloses nothing" {
    make_local_file CLAUDE.md "planned content"
    echo "EVIL-SECRET" > "$MS_TEST_DIR/evil-target"
    approve_sync CLAUDE.md
    install_sabotage_cp
    export CP_SWAP_SRC_SYMLINK_MATCH="$MS_LOCAL/"
    export CP_SWAP_TARGET="$MS_TEST_DIR/evil-target"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"symlink"* ]]
    local snap
    snap="$(ls -d "$MS_REMOTE/snapshots/"*)"
    grep -q "planned content" "$snap/local/CLAUDE.md"
    grep -q "planned content" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -rq "EVIL-SECRET" "$MS_REMOTE" || false
    [ -L "$MS_LOCAL/CLAUDE.md" ]
}

# ===========================================================================
# Issue 3: replan-under-lock and compare-and-write
# ===========================================================================

@test "toctou: state is re-gathered under the lock — remote edit at lock time becomes a conflict, not an overwrite" {
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_flock
    export FLOCK_SABOTAGE_FILE="$MS_REMOTE/current/CLAUDE.md"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"CONFLICT"* ]]
    # the post-lock gather saw the edit: conflict, no overwrite of the newer remote content
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "^v2 local$" "$MS_REMOTE/current/CLAUDE.md" || false
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "toctou: compare-and-write refuses to overwrite a destination edited after planning" {
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_sha256sum
    # when the destination is hashed for the compare-and-write check, a
    # concurrent edit lands first (the hash then reflects the edited content)
    export SHA_EDIT_MATCH='remote/current/CLAUDE.md'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"compare-and-write"* ]]
    grep -q "^v1$" "$MS_REMOTE/current/CLAUDE.md"
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "v2 local" "$MS_REMOTE/current/CLAUDE.md" || false
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "toctou: compare-and-write refuses a destination that appeared where the plan expected absent" {
    make_local_file CLAUDE.md "v1 local"
    approve_sync CLAUDE.md
    install_sabotage_cp
    # during the snapshot phase another writer creates the remote destination
    export CP_CREATE_FILE="$MS_REMOTE/current/CLAUDE.md"
    export CP_CREATE_MATCH='snapshots'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"compare-and-write"* ]]
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "v1 local" "$MS_REMOTE/current/CLAUDE.md" || false
    [ ! -e "$MS_CONFIG/last-sync" ]
}

@test "toctou: compare-and-write refuses to overwrite a local edit made before pull install" {
    make_local_file CLAUDE.md "v1"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v2 remote"
    approve_sync CLAUDE.md
    install_sabotage_cp
    # a local edit lands during the snapshot phase, before the pull install
    export CP_EDIT_FILE="$MS_LOCAL/CLAUDE.md"
    export CP_EDIT_MATCH='snapshots'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"compare-and-write"* ]]
    grep -q "^v1$" "$MS_LOCAL/CLAUDE.md"
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_LOCAL/CLAUDE.md"
    ! grep -q "v2 remote" "$MS_LOCAL/CLAUDE.md" || false
    grep -q "v2 remote" "$MS_REMOTE/current/CLAUDE.md"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "toctou: second apply process fails at the lock before any gathering or remote read" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    flock "$MS_CONFIG/lock" -c 'sleep 2' &
    local holder=$!
    sleep 0.3
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"lock"* ]]
    # died before gathering: no ssh/rsync calls at all, no writes
    [ ! -e "$FAKE_LOG" ]
    [ ! -e "$MS_REMOTE/current" ]
    [ ! -e "$MS_CONFIG/last-sync" ]
    wait "$holder" 2>/dev/null || true
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    [ -f "$MS_REMOTE/current/CLAUDE.md" ]
}

# ===========================================================================
# Issue 4: symlink-unsafe writes (dangling symlinks, symlinked parents)
# ===========================================================================

@test "symlink: dangling symlink at an approved local path is never treated as absent" {
    make_remote_file CLAUDE.md "remote v1"
    ln -s "$MS_TEST_DIR/escape-target" "$MS_LOCAL/CLAUDE.md" # dangling
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"symlink"* ]]
    [ ! -e "$MS_TEST_DIR/escape-target" ]
    [ -L "$MS_LOCAL/CLAUDE.md" ]
    grep -q "remote v1" "$MS_REMOTE/current/CLAUDE.md"
}

@test "symlink: symlinked parent on local pull install cannot escape CLAUDE_DIR" {
    mkdir -p "$MS_TEST_DIR/escape"
    ln -s "$MS_TEST_DIR/escape" "$MS_LOCAL/projects"
    make_remote_file projects/app/memory/app.md "remote mem"
    approve_sync projects/app/memory/app.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_TEST_DIR/escape/app/memory/app.md" ]
    [ ! -e "$MS_TEST_DIR/escape/app" ]
}

@test "symlink: symlinked parent on push destination cannot escape the remote root (local mode)" {
    mkdir -p "$MS_REMOTE/current"
    mkdir -p "$MS_TEST_DIR/escape"
    ln -s "$MS_TEST_DIR/escape" "$MS_REMOTE/current/projects"
    make_local_file projects/app/memory/app.md "local mem"
    approve_sync projects/app/memory/app.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ ! -e "$MS_TEST_DIR/escape/app/memory/app.md" ]
    [ ! -e "$MS_TEST_DIR/escape/app" ]
}

@test "symlink: symlinked parent on remote push cannot escape the remote root (ssh mode)" {
    write_memory_config user@host.example.com
    mkdir -p "$MS_REMOTE/current"
    mkdir -p "$MS_TEST_DIR/escape"
    ln -s "$MS_TEST_DIR/escape" "$MS_REMOTE/current/projects"
    make_local_file projects/app/memory/app.md "local mem"
    approve_sync projects/app/memory/app.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ -e "$FAKE_LOG" ]
    [ ! -e "$MS_TEST_DIR/escape/app/memory/app.md" ]
    [ ! -e "$MS_TEST_DIR/escape/app" ]
}

@test "symlink: collect incoming dir symlink cannot escape the remote root" {
    mkdir -p "$MS_REMOTE/incoming"
    mkdir -p "$MS_TEST_DIR/escape"
    ln -s "$MS_TEST_DIR/escape" "$MS_REMOTE/incoming/testhost"
    make_local_file CLAUDE.md "x"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [ -z "$(ls -A "$MS_TEST_DIR/escape")" ]
}

@test "symlink: base directory symlink is refused before any write" {
    mkdir -p "$MS_TEST_DIR/escape"
    ln -s "$MS_TEST_DIR/escape" "$MS_CONFIG/last-sync"
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"symlink"* ]]
    [ -z "$(ls -A "$MS_TEST_DIR/escape")" ]
    [ ! -e "$MS_REMOTE/current" ]
}

@test "symlink: destination final-component symlink is refused, outside file untouched" {
    mkdir -p "$MS_REMOTE/current"
    echo "outside content" > "$MS_TEST_DIR/outside-file"
    ln -s "$MS_TEST_DIR/outside-file" "$MS_REMOTE/current/CLAUDE.md"
    make_local_file CLAUDE.md "local v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"symlink"* ]]
    grep -q "outside content" "$MS_TEST_DIR/outside-file"
    ! grep -q "local v1" "$MS_TEST_DIR/outside-file" || false
}

# ===========================================================================
# Issue 5: base update transaction
# ===========================================================================

@test "base: later-file failure leaves the base entirely unchanged (atomic set)" {
    make_local_file CLAUDE.md "v2"
    make_local_file projects/app/memory/app.md "v2b"
    mkdir -p "$MS_CONFIG/last-sync/projects/app/memory"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    echo "v1b" > "$MS_CONFIG/last-sync/projects/app/memory/app.md"
    make_remote_file CLAUDE.md "v1"
    make_remote_file projects/app/memory/app.md "v1b"
    approve_sync CLAUDE.md projects/app/memory/app.md
    install_sabotage_cp
    export CP_FAIL_MATCH='base-new.*app\.md'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    # pushes completed, but the base swap never happened: no partial update
    grep -q "^v2$" "$MS_REMOTE/current/CLAUDE.md"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
    grep -q "^v1b$" "$MS_CONFIG/last-sync/projects/app/memory/app.md"
    ! ls -d "$MS_CONFIG"/.base-new.* >/dev/null 2>&1 || false
}

@test "base: source swap between hash and copy aborts before the swap" {
    make_local_file CLAUDE.md "v2"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_cp
    export CP_EDIT_SRC_BEFORE_DEST_MATCH='base-new'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"between hash and copy"* ]]
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_LOCAL/CLAUDE.md"
}

@test "base: file disappeared during the operation aborts the base update" {
    make_local_file CLAUDE.md "v2"
    make_local_file projects/app/memory/app.md "v2b"
    mkdir -p "$MS_CONFIG/last-sync/projects/app/memory"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    echo "v1b" > "$MS_CONFIG/last-sync/projects/app/memory/app.md"
    make_remote_file CLAUDE.md "v1"
    make_remote_file projects/app/memory/app.md "v1b"
    approve_sync CLAUDE.md projects/app/memory/app.md
    install_sabotage_cp
    export CP_DELETE_FILE="$MS_LOCAL/projects/app/memory/app.md"
    export CP_DELETE_MATCH='base-new'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"disappeared during sync"* ]]
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
    grep -q "^v1b$" "$MS_CONFIG/last-sync/projects/app/memory/app.md"
}

# ===========================================================================
# Issue 6: snapshot exclusivity and completion marker
# ===========================================================================

@test "snapshot: successful apply writes a .complete marker with host identity" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    local marker
    marker="$(find "$MS_REMOTE/snapshots" -name .complete)"
    [ -n "$marker" ]
    grep -q "host=testhost" "$marker"
}

@test "snapshot: failed snapshot leaves no .complete marker and is cleaned up" {
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_cp
    export CP_FAIL_MATCH='snapshots'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [ -z "$(find "$MS_REMOTE/snapshots" -name .complete 2>/dev/null)" ]
    [ -z "$(ls -A "$MS_REMOTE/snapshots" 2>/dev/null)" ]
    [ ! -e "$MS_REMOTE/current" ]
}

@test "snapshot: creation is exclusive and collision-safe (fixed clock)" {
    install_fake_date
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_local_file CLAUDE.md "v2"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    local dirs
    dirs="$(ls -d "$MS_REMOTE/snapshots/"*)"
    [ "$(echo "$dirs" | wc -l)" -eq 2 ]
    [ -f "$MS_REMOTE/snapshots/20260101T000000Z-testhost/.complete" ]
    [ -f "$MS_REMOTE/snapshots/20260101T000000Z-testhost-1/.complete" ]
    # the first snapshot was not overwritten by the second apply
    grep -q "^v1$" "$MS_REMOTE/snapshots/20260101T000000Z-testhost/local/CLAUDE.md"
    grep -q "^v2$" "$MS_REMOTE/snapshots/20260101T000000Z-testhost-1/local/CLAUDE.md"
}

@test "toctou: move-aside restores a push edit injected before the old rename" {
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_mv
    export MV_EDIT_SOURCE_MATCH="$MS_REMOTE/current/CLAUDE.md$"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"secure install failed"* ]]
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "^v2 local$" "$MS_REMOTE/current/CLAUDE.md" || false
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "toctou: move-aside restores a pull edit injected before the old rename" {
    make_local_file CLAUDE.md "v1"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v2 remote"
    approve_sync CLAUDE.md
    install_sabotage_mv
    export MV_EDIT_SOURCE_MATCH="$MS_LOCAL/CLAUDE.md$"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"secure install failed"* ]]
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_LOCAL/CLAUDE.md"
    ! grep -q "^v2 remote$" "$MS_LOCAL/CLAUDE.md" || false
    grep -q "^v2 remote$" "$MS_REMOTE/current/CLAUDE.md"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "install: temporary source is re-hashed before a local destination write" {
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_cp
    export CP_EDIT_DEST_AFTER_MATCH='remote/current/\.ms-install\..*/new$'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"rc=21"* ]]
    grep -q "^v1$" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "EVIL-UNPLANNED-CONTENT" "$MS_REMOTE/current/CLAUDE.md" || false
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "install: SSH remote staging is re-hashed before destination write" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_cp
    export CP_EDIT_DEST_AFTER_MATCH='remote/current/\.ms-install\..*/new$'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"rc=21"* ]]
    grep -q "^v1$" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "EVIL-UNPLANNED-CONTENT" "$MS_REMOTE/current/CLAUDE.md" || false
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "toctou: a destination appearing during replacement is never overwritten" {
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_ln
    export LN_CREATE_FILE="$MS_REMOTE/current/CLAUDE.md"
    export LN_CREATE_MATCH='current/CLAUDE.md$'
    export LN_CREATE_SRC_MATCH='/\.ms-install\.[^/]+/new$'
    export LN_MARKER="$MS_TEST_DIR/ln-marker"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    grep -q "EVIL-CONCURRENT-EDIT" "$MS_REMOTE/current/CLAUDE.md"
    ! grep -q "^v2 local$" "$MS_REMOTE/current/CLAUDE.md" || false
    local work
    work="$(find "$MS_REMOTE/current" -maxdepth 1 -type d -name '.ms-install.*' -print -quit)"
    [ -n "$work" ]
    grep -q "^v1$" "$work/old"
    grep -q "^v2 local$" "$work/new"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

# ===========================================================================
# Review follow-up: preservation reporting, snapshot errors, containment
# ===========================================================================

@test "install: symlink after failed new install reports preserved source" {
    printf 'outside content\n' > "$MS_TEST_DIR/outside-target"
    make_local_file CLAUDE.md "v2 local"
    approve_sync CLAUDE.md
    install_sabotage_ln
    export LN_CREATE_FILE="$MS_REMOTE/current/CLAUDE.md"
    export LN_CREATE_MATCH='current/CLAUDE.md$'
    export LN_CREATE_SRC_MATCH='/\.ms-install\.[^/]+/new$'
    export LN_CREATE_SYMLINK_TARGET="$MS_TEST_DIR/outside-target"
    export LN_MARKER="$MS_TEST_DIR/ln-marker"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    local work
    work="$(find "$MS_REMOTE/current" -maxdepth 1 -type d -name '.ms-install.*' -print -quit)"
    [ -n "$work" ]
    [[ "$output" == *"$work"* ]]
    grep -q "^v2 local$" "$work/new"
    [ -L "$MS_REMOTE/current/CLAUDE.md" ]
    [ "$(readlink -- "$MS_REMOTE/current/CLAUDE.md")" = "$MS_TEST_DIR/outside-target" ]
    grep -q "^outside content$" "$MS_TEST_DIR/outside-target"
    [ ! -e "$MS_CONFIG/last-sync/CLAUDE.md" ]
}

@test "install: symlink after failed replacement preserves old and new with path" {
    printf 'outside content\n' > "$MS_TEST_DIR/outside-target"
    make_local_file CLAUDE.md "v2 local"
    mkdir -p "$MS_CONFIG/last-sync"
    echo "v1" > "$MS_CONFIG/last-sync/CLAUDE.md"
    make_remote_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_ln
    export LN_CREATE_FILE="$MS_REMOTE/current/CLAUDE.md"
    export LN_CREATE_MATCH='current/CLAUDE.md$'
    export LN_CREATE_SRC_MATCH='/\.ms-install\.[^/]+/new$'
    export LN_CREATE_SYMLINK_TARGET="$MS_TEST_DIR/outside-target"
    export LN_MARKER="$MS_TEST_DIR/ln-marker"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    local work
    work="$(find "$MS_REMOTE/current" -maxdepth 1 -type d -name '.ms-install.*' -print -quit)"
    [ -n "$work" ]
    [[ "$output" == *"$work"* ]]
    grep -q "^v1$" "$work/old"
    grep -q "^v2 local$" "$work/new"
    [ -L "$MS_REMOTE/current/CLAUDE.md" ]
    [ "$(readlink -- "$MS_REMOTE/current/CLAUDE.md")" = "$MS_TEST_DIR/outside-target" ]
    grep -q "^outside content$" "$MS_TEST_DIR/outside-target"
    grep -q "^v1$" "$MS_CONFIG/last-sync/CLAUDE.md"
}

@test "snapshot: SSH transport failure aborts without collision retries" {
    write_memory_config user@host.example.com
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    install_sabotage_ssh
    # Match only the final mkdir command, not shipped function source or the
    # following test -e confirmation command.
    export SSH_FAIL_MATCH=$'\nmkdir -- .*/snapshots/'
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"failed to create snapshot directory (rc=2): 'snapshots/"* ]]
    [[ "$output" != *"could not create a unique snapshot directory"* ]]
    local attempts
    attempts="$(grep -c '^mkdir -- .*/snapshots/' "$FAKE_LOG" || true)"
    [ "$attempts" -eq 1 ]
    [ -z "$(find "$MS_REMOTE/snapshots" -name .complete -print 2>/dev/null)" ]
    [ ! -e "$MS_REMOTE/current/CLAUDE.md" ]
}

@test "snapshot: SSH name collision still uses the next suffix" {
    write_memory_config user@host.example.com
    install_fake_date
    make_local_file CLAUDE.md "v1"
    approve_sync CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    make_local_file CLAUDE.md "v2"
    run bash "$MS_REPO_ROOT/memory-sync" sync --apply
    [ "$status" -eq 0 ]
    local dirs
    dirs="$(ls -d "$MS_REMOTE/snapshots/"*)"
    [ "$(echo "$dirs" | wc -l)" -eq 2 ]
    [ -f "$MS_REMOTE/snapshots/20260101T000000Z-testhost/.complete" ]
    [ -f "$MS_REMOTE/snapshots/20260101T000000Z-testhost-1/.complete" ]
    grep -q "^v1$" "$MS_REMOTE/snapshots/20260101T000000Z-testhost/local/CLAUDE.md"
    grep -q "^v2$" "$MS_REMOTE/snapshots/20260101T000000Z-testhost-1/local/CLAUDE.md"
}

@test "collect: identical destination requires containment before success" {
    make_local_file CLAUDE.md "v1"
    approve_collect CLAUDE.md
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 0 ]
    install_sabotage_realpath
    export REALPATH_FAIL_MATCH='incoming/testhost/CLAUDE\.md$'
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"rc=22"* ]]
    grep -q "^v1$" "$MS_REMOTE/incoming/testhost/CLAUDE.md"
}

@test "collect: absent destination fails containment before link creation" {
    make_local_file CLAUDE.md "v1"
    approve_collect CLAUDE.md
    install_sabotage_realpath
    export REALPATH_FAIL_MATCH='incoming/testhost/CLAUDE\.md$'
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"rc=22"* ]]
    [ ! -e "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
}

@test "collect: lost-create-race identical destination requires containment" {
    make_local_file CLAUDE.md "v1"
    approve_collect CLAUDE.md
    install_sabotage_ln
    export LN_CREATE_FILE="$MS_REMOTE/incoming/testhost/CLAUDE.md"
    export LN_CREATE_MATCH='incoming/testhost/CLAUDE\.md$'
    export LN_CREATE_CONTENT="v1"
    export LN_MARKER="$MS_TEST_DIR/ln-marker"
    install_sabotage_realpath
    export REALPATH_FAIL_MATCH='incoming/testhost/CLAUDE\.md$'
    export REALPATH_FAIL_MARKER="$MS_TEST_DIR/ln-marker"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"rc=22"* ]]
    grep -q "^v1$" "$MS_REMOTE/incoming/testhost/CLAUDE.md"
}

@test "collect: pre-link containment is pinned after the copy window" {
    make_local_file CLAUDE.md "v1"
    approve_collect CLAUDE.md
    install_sabotage_cp
    export CP_CREATE_FILE="$MS_TEST_DIR/cp-marker"
    export CP_CREATE_MATCH='incoming/testhost/\.ms-install\.'
    install_sabotage_realpath
    export REALPATH_FAIL_MATCH='incoming/testhost/CLAUDE\.md$'
    export REALPATH_FAIL_MARKER="$MS_TEST_DIR/cp-marker"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"rc=22"* ]]
    [ ! -e "$MS_REMOTE/incoming/testhost/CLAUDE.md" ]
}

@test "collect: post-install containment failure is pinned without rollback" {
    make_local_file CLAUDE.md "v1"
    approve_collect CLAUDE.md
    install_sabotage_ln
    # The injection path is only a marker; the real destination link succeeds.
    export LN_CREATE_FILE="$MS_TEST_DIR/ln-marker"
    export LN_CREATE_MATCH='incoming/testhost/CLAUDE\.md$'
    export LN_MARKER="$MS_TEST_DIR/ln-marker"
    install_sabotage_realpath
    export REALPATH_FAIL_MATCH='incoming/testhost/CLAUDE\.md$'
    export REALPATH_FAIL_MARKER="$MS_TEST_DIR/ln-marker"
    run bash "$MS_REPO_ROOT/memory-sync" collect --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"rc=22"* ]]
    grep -q "^v1$" "$MS_REMOTE/incoming/testhost/CLAUDE.md"
}
