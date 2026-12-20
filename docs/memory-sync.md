# memory-sync

`memory-sync` is a small, self-contained Bash module (sibling of `claude-sync`,
shares no code or state with it) that backs up and syncs **Claude memory,
config and hooks** across workstations, plus one-way collection into a central
store (e.g. Hermes).

Design goals:

- **Dry-run by default** — every command is a no-op unless `--apply` is given.
- **Approve-list only** — nothing is ever transferred unless its exact path
  (and, for `collect`, its exact SHA-256) was approved in advance.
- **Never overwrite, never delete** — `collect` is one-way with
  `--ignore-existing`; `sync` never propagates deletions (they become
  conflicts that abort the apply).
- **Hooks are data** — files under `hooks/` are copied like any other file and
  are never executed by this tool.
- **Strict validation before any write** — config values, host IDs, paths and
  symlinks are all checked up front; the config parser never evaluates
  anything (no `eval`, no sourcing).

## Install

```bash
install -m 0755 memory-sync ~/.local/bin/memory-sync
```

Prerequisites: bash ≥ 4, `rsync`, `ssh`, `flock`, `sha256sum`, `realpath`
(GNU coreutils — required for containment checks before and after writes,
including remote no-clobber collect installs), standard Unix tools. No `jq` needed at runtime (the JSON manifest is written with `printf`;
`jq` is only used by the tests to validate it).

## Configuration

Config file: `${CLAUDE_MEMORY_SYNC_CONFIG_DIR:-$HOME/.config/claude-memory-sync}/config`

```bash
CLAUDE_DIR=$HOME/.claude                     # what gets backed up (absolute, existing dir, not a symlink)
MEMORY_REMOTE_HOST=user@server.example.com   # production ssh target…
# MEMORY_REMOTE_HOST=local                   # …or explicit local/test mode (no ssh at all)
MEMORY_REMOTE_PATH=/srv/claude-memory       # absolute path on the remote, safe charset only
MEMORY_HOST_ID=laptop                        # safe single path component; namespaces this host
MEMORY_SSH_IDENTITY=$HOME/.ssh/id_ed25519    # optional; must be an existing regular file
SSH_PORT=22                                  # optional, 1-65535
SSH_CONNECT_TIMEOUT=10                       # optional, 1-300 seconds
```

Rules enforced before anything is written:

- Unknown keys, whitespace/control characters in values, relative paths,
  symlinked `CLAUDE_DIR`/`MEMORY_SSH_IDENTITY`, missing identity files, bad
  ports/timeouts → hard error, zero side effects.
- `MEMORY_REMOTE_HOST` is either exactly `local` or `user@host` with a
  conservative charset (no spaces, colons, metacharacters, empty or
  dot/dash-edged host labels).
- **Absolute-path components** (`MEMORY_REMOTE_PATH`, `MEMORY_SSH_IDENTITY`)
  may be dotfiles such as `.ssh` or `.config`, but exactly `.` and `..`,
  empty components, whitespace/control characters, backslashes and shell
  metacharacters are rejected (no traversal is possible: no slashes inside a
  component, no `..`). `MEMORY_REMOTE_PATH=/` (the root directory) is
  rejected explicitly.
- `MEMORY_HOST_ID` must be one strict safe component
  (`[A-Za-z0-9][A-Za-z0-9._-]*`, no leading hyphen/dot) — it becomes a
  directory name.
- The parser strips full-line `#` comments and surrounding quotes and expands
  `$HOME` only. Inline comments are not supported. `$(...)` and backticks are
  inert: the parser never evaluates them. Global parsing rejects
  whitespace/control characters; specific host/path fields have additional
  charset validation. `CLAUDE_DIR` is not metacharacter-filtered, but is used
  as a local path rather than evaluated or interpolated into remote command
  strings, and must be an existing absolute, non-symlink directory.

## Approved file shapes

Only these relative paths (under `CLAUDE_DIR`) can ever be approved:

| Shape | Example |
|---|---|
| `CLAUDE.md` | global instructions |
| `projects/<proj>/memory/<name>.md` | `projects/-home-poki/memory/MEMORY.md`, `projects/-mnt-world-projets-llms/memory/ai-box-access-layout.md` |
| `hooks/<name>` | `hooks/pre-tool` — direct regular files only, no subdirectories |

Component rules:

- **Project components** may start with **one leading hyphen** — real Claude
  project directories are named like `-home-poki` or
  `-mnt-world-projets-llms`. Leading dots, `.`/`..`, double leading hyphens,
  trailing dots, traversal and metacharacters remain rejected.
- **Memory basenames** are any safe direct `*.md` file in the memory directory
  (e.g. `MEMORY.md`, `2-0-status-doc-audience.md`) — they no longer have to
  match the project component name. Leading dots and non-`.md` files are
  rejected, as are nested directories under `memory/`.
- **Hook names** and **`MEMORY_HOST_ID`** stay strict: no leading hyphen or
  dot.

Everything else is rejected: traversal (`..`), absolute paths, empty/dot
components, whitespace/control characters, backslashes, shell
metacharacters, symlinks (in the file or any parent), nested memory files,
and sensitive basenames (`CLAUDE.local.md`, `settings*`, `credentials*`,
`.env*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.kbx`, `id_*`, `*.env`).

## `memory-sync collect` — one-way, hash-approved backup

Approval file: `$CONFIG_DIR/collect.allow`, one `sha256sum`-format line per
file (64 hex chars, two spaces, exact relative path):

```bash
cd ~/.claude && sha256sum CLAUDE.md projects/myapp/memory/myapp.md hooks/pre-tool \
  > ~/.config/claude-memory-sync/collect.allow
```

- **Dry-run (default):** verifies each approved file locally (exists, no
  symlinks, hash matches) and prints `OK` / `STALE` / `MISSING` / `UNSAFE`
  lines with paths and hashes only — never file content. No filesystem
  writes, no network at all (not even in ssh mode). Exit 1 if anything is not
  OK.
- **`--apply`:**
  1. Takes the persistent `flock` on `$CONFIG_DIR/lock` before gathering source
     state (the lock file is never unlinked; a held lock fails the apply
     immediately). This coordinates memory-sync processes using this config,
     not unrelated editors.
  2. Re-verifies everything under that lock; any **stale** hash (local content
     drifted from the approved hash) or unsafe file **aborts before any
     transfer**. Missing files are reported and skipped — never recreated.
     Hash failures are fatal.
  3. Stages copies in a private temp dir, re-hashes them against the approved
     hashes, and writes a JSON manifest
     (`manifest-<timestamp>-<pid>.json`: host, timestamp, per-file
     path/sha256/size).
  4. Transfers one-way into `$MEMORY_REMOTE_PATH/incoming/$MEMORY_HOST_ID/`
     with **atomic no-clobber installs** (hard-link create-or-fail; an
     existing destination with identical content is accepted, different
     content is a reported `COLLISION` and is never overwritten). In ssh mode
     the verified staging tree is first shipped with
     `rsync -r --ignore-existing --safe-links --no-links --protect-args
     --from0 --files-from=-` (NUL-separated list on stdin) into an exclusive
     remote staging dir, using `-e "ssh -i <identity> -p <port> -o
     BatchMode=yes -o StrictHostKeyChecking=yes -o IdentitiesOnly=yes -o
     ConnectTimeout=<n>"`, and each file is then installed remote-side through
     the same secure primitives. No `--delete`, no overwrite: each host lands
     in its own `incoming/<host-id>/` namespace.
  5. Verifies the remote SHA-256 of every transferred file (fatal on listing
     failure); mismatches are reported as `COLLISION`, exit 1, remote content
     untouched.

In `local` mode the "remote" is a local directory and steps 4–5 use local
`rsync`/filesystem calls (used by the test suite).

## `memory-sync sync` — SHA-256 three-way sync

Approval file: `$CONFIG_DIR/sync.allow`, one exact relative path per line
(path approval — this is what allows edits of an approved file to sync).

State locations:

- local: `$CLAUDE_DIR`
- base: `$CONFIG_DIR/last-sync` (mirror of the last synced local state)
- remote: `$MEMORY_REMOTE_PATH/current`
- snapshots: `$MEMORY_REMOTE_PATH/snapshots/<timestamp>-<host-id>/{local,remote}/`

For every candidate path (approved ∪ present in base ∪ present remotely) the
SHA-256 of local/base/remote is compared:

| local | base | remote | action |
|---|---|---|---|
| = | = | = | nothing (`in-sync`) |
| ≠ | = | = | **push** (local changed / new local file) |
| = | = | ≠ | **pull** (remote changed / new remote file) |
| ≠ | ≠ | = | base update only (both sides changed identically) |
| ≠ | ≠ | ≠ | **conflict** — apply aborts, nothing transferred |
| – | present | – (either side missing) | **deletion conflict** — never propagated, apply aborts |

New files (absent from base) only move if their path is in `sync.allow`;
unapproved files are ignored entirely (listed as `ignored` when they are
tracked via base/remote).

Deletion conflicts are persistent while a path remains in `sync.allow`: a
deletion on either or both sides aborts every apply. Removing the path from
`sync.allow` allows other paths to proceed, but does not prune its old base
entry; that entry remains listed as `ignored`. Base updates preserve old
entries and overlay approved files only, so there is no automatic pruning or
deletion-propagation workflow.

- **Dry-run (default):** prints the full plan (`would-push`, `would-pull`,
  `base-update`, `CONFLICT`, `ignored`, `in-sync`) and a summary. May read the
  remote (ssh) but writes nothing — no lock, no base, no snapshots. Exit 1 if
  any conflict/deletion exists.
- **`--apply`:** aborts before any transfer if there is any conflict or
  deletion; otherwise:
  1. **Takes the persistent flock BEFORE gathering state** (replan under
     lock) — the plan is always computed under the lock, so a stale pre-lock
     plan can never drive writes, and a second apply process fails at the
     lock before reading anything.
  2. Gathers state with **fail-closed enumeration**: every listing and hash
     failure (ssh transport error, unreadable directory, hashing error,
     symlinked/not-a-directory path) is fatal to the parent shell before
     planning or writing. Listings are captured and status-checked, never
     consumed through process substitution; a genuinely absent directory is
     the only case treated as an empty tree.
  3. **Stages and re-hashes every source before any destination write**:
     each approved local and remote file is copied/fetched into a private
     staging dir and its SHA-256 compared against the planned hash; any
     change after planning aborts the apply. For pulls, not even the local
     parent directory is created before this verification.
  4. **Snapshots** are created **exclusively** (plain `mkdir`; confirmed name
     collisions retry with numeric suffixes and other errors abort — never
     check-then-mkdir, never overwriting copies),
     built **only from the verified staged sources** (a live-source edit or
     symlink swap after staging cannot disclose unplanned bytes), and marked
     with a **`.complete` file written last** (host, timestamp, file counts).
     A snapshot directory without `.complete` is incomplete; in-progress
     snapshots are removed on handled failures, but crash leftovers are not
     garbage-collected.
  5. **Transfers use expected hashes and no-clobber installation**: before
     each push/pull the destination hash is pre-checked against the planned
     state. The installation temporary inode is then re-hashed before any
     destination write. New paths are created with an atomic hard-link
     create-or-fail. For an existing path, the old inode is moved into a
     private work directory and the new inode is installed no-clobber; both
     inodes are re-hashed afterwards. A changed or newly appeared destination
     aborts instead of being overwritten, with rollback where possible and
     conflicting versions preserved in `.ms-install.*` work directories.
     Replacement has a **short path-absent window** between moving the old
     inode aside and creating the new one; this is intentional to avoid
     silently losing a concurrent writer's content. A complete pre-write
     snapshot is required before replacing an existing path.
  6. **The base update is a transaction**: the complete new base (old entries
     preserved + approved files overlaid) is built in a private staging dir
     with re-hash before copy, post-copy verification, and disappeared-file
     detection, then **swapped with two renames** (old base moved aside first)
     with post-swap verification and **rollback** on handled failures. A crash
     between the renames can still leave the base absent; see Known limitations.

## Security notes

- The config parser is side-effect free: no `eval`, no `source`, no command
  execution; only `$HOME` expansion.
- Every value interpolated into a remote shell command or rsync/ssh argument
  has been strictly validated (safe charset) beforehand; ssh always runs with
  `BatchMode=yes`, `StrictHostKeyChecking=yes`, `IdentitiesOnly=yes` and the
  configured identity/port/timeout.
- `collect` never overwrites (atomic no-clobber hard-link installs with
  collision detection) and never deletes; `sync` never propagates deletions —
  they surface as conflicts that abort the apply.
- **Fail-closed I/O:** listing and hashing command failures are fatal before
  planning or writing. `sha256_file` returns nonzero on failure and every
  call site checks it; directory listings are captured with status checks
  (never consumed via process substitution, where a subshell `die` would be
  lost); a remote directory that exists but cannot be read, is a symlink, or
  is not a directory is an error — only a genuinely absent directory counts
  as an empty tree. This covers command failures and tracked paths, not every
  embedded entry: `find -type f` omits embedded symlinks from listings and
  malformed hash lines are ignored, so such entries can be treated as absent
  during planning. Tracked-path and pre-write checks remain authoritative.
- **Symlink-resistant writes (trust boundary):** the configured roots
  (`CLAUDE_DIR`, `$CONFIG_DIR`, `MEMORY_REMOTE_PATH`) and their ancestors are
  trusted; nothing below a root may be a symlink. All writes below a root go
  through the shared `ms_*` primitives (shipped to the remote via
  `declare -f`): component-wise fail-closed directory creation (plain `mkdir`,
  never `mkdir -p`; `-L` checked **before** `-e` so dangling symlinks are
  caught), no-clobber hard-link installs, and `realpath` containment checks.
  These checks reject the tested static and dangling-symlink cases, but are
  not a proof against every malicious concurrent namespace-renaming race.
  No-clobber installation checks containment before identical-content returns
  and creation, after a lost create race, and again after installation.
- **Race protection and limits:** replan-under-lock, staged+verified sources,
  expected destination hashes, temporary-inode verification, move-aside plus
  no-clobber installation, and old/new inode checks prevent the reproduced
  overwrite and pre-verification injection cases. The flock coordinates only
  memory-sync processes sharing a config; it does not lock unrelated editors
  or other config directories. Conflicts can leave `.ms-install.*` work
  directories for manual resolution; they are not silently deleted. The base
  transaction still uses renames and is not a crash-proof atomic exchange.
- Hooks and all other files are copied as plain data; this tool never executes
  anything from `CLAUDE_DIR`.
- Symlinks at approved/tracked paths and in their parents are refused during
  preflight and before writes. Transfer enumeration uses `find -type f` and
  rsync `--safe-links`/`--no-links`; an embedded symlink omitted from a
  listing is not necessarily diagnosed during enumeration.

### Known limitations

- Collect staging does not re-check symlinks immediately before `cp`. A
  concurrent swap can be followed, but the staged copy must match the
  pre-approved SHA-256 or the apply aborts before transfer.
- A post-install containment failure returns rc=22 but does not roll back the
  just-installed destination; its content has already been hash-verified, and
  a later identical-content retry can converge. GNU `realpath` must also be
  available on the remote for no-clobber collect installs; failure is
  fail-closed.
- If an SSH response is lost after a remote snapshot `mkdir` succeeded, the
  confirmation can treat the directory as a collision and retry with the next
  suffix. The first directory can remain without `.complete` and is not
  tracked for cleanup.
- Destination files created by installation are created under `umask 077`
  (typically with mode 0600); source modes are not preserved and replacement
  can change modes.
- A crash between base-swap renames can leave `last-sync` absent and old state
  in `.base-prev.<pid>`. Crash-left `.base-prev.*`, `.base-new.*`,
  `.ms-install.*`, and incomplete snapshot directories have no general
  automatic garbage collector; later runs can report spurious conflicts rather
  than overwrite.
- Tests use local/fake transports. Real SSH/rsync behavior, non-Bash remote
  login shells, and multiple hosts writing to one store are not covered.

## Tests

```bash
bats test/test_memory_sync.bats   # local mode + fake ssh/rsync markers
bats test/                        # new tests + the whole existing claude-sync suite
```

The suite uses temp dirs, `MEMORY_REMOTE_HOST=local`, and fake `ssh`/`rsync`
binaries that log their argv and emulate the remote locally — no real network
or hosts are ever contacted. Zero-side-effect assertions compare full tree
snapshots including content hashes and metadata. Race/security regressions
use sabotage `cp`/`mv`/`ln`/`realpath`/`sha256sum`/`ssh`/`flock`/`date` wrappers that
inject concurrent edits, competing destinations, hash failures, listing
failures, symlink swaps and clock collisions at precise points in the
operation. Negative assertions use `! ... || false` so they cannot false-pass
when followed by another command. Tests assert that unplanned content cannot
reach a destination, snapshot, or the base, and that conflicting versions are
restored or preserved.
