# claude-sync — Mistral Vibe contributor guide

## Scope

These instructions are for Mistral Vibe work on this repository. The product
still syncs Claude Code data; Claude references in the implementation are
intentional. Do not globally replace them with Mistral/Vibe terminology.

`skills/` and `.claude-plugin/` are Claude Code product payload, not Vibe
contributor skills. Do not invoke `claude`, `/claude-sync:*`, or Claude plugin
workflows implicitly.

## Architecture

- `claude-sync`: MD5-based three-way sync using rsync/SSH or a Git subdirectory.
  Its default payload and exclusions are defined in the script; `plugins.list`
  is generated and merged separately.
- `memory-sync`: independent SHA-256-based collection and three-way sync. It
  shares no code, configuration, or state with `claude-sync`.
- `test/`: Bats tests and local/fake test helpers.
- `README.md`: user overview. `docs/memory-sync.md`: detailed memory-sync
  design. Current code and tests are authoritative when older documents differ.
  `docs/git-backend-learn-*.md` files are historical plans, not instructions.

## Safety invariants

- Keep `claude-sync` and `memory-sync` independent; do not merge their config,
  state, hashing, approval, or deletion models.
- For `claude-sync`, preserve conflict detection, conflict-only explicit
  resolve, separate plugin-list merging, local backups before pull/delete, and
  filtered-copy handling of `settings.json`. Non-conflicting changes and
  one-sided deletions can propagate.
- For `memory-sync`, preserve dry-run-by-default, exact path approval, and
  SHA-256 approval for `collect`. Only the documented Claude memory/hook path
  shapes are eligible; sensitive files remain excluded.
- `memory-sync collect` is one-way and never overwrites or deletes.
  `memory-sync sync` never propagates deletions; any conflict or deletion
  aborts apply before transfer.
- Preserve side-effect-free config parsing, strict path/symlink validation,
  hardened SSH, fail-closed enumeration/hashing, lock-before-state-gathering,
  staged source verification, expected-destination hashes, no-clobber installs,
  complete-marker snapshots, and transactional base updates with rollback.
- Hooks and other payload files are data; never execute them.
- Do not claim protection or atomicity beyond the limits documented in
  `docs/memory-sync.md`.

## Development and tests

- Do not read or print real user configs, credentials, tokens, keys, auth
  files, `.env` files, session/history data, or other secret-bearing files.
- Do not run product sync/apply/init/update workflows against real user state
  during routine development. Tests must use temporary directories, local
  mode, fake SSH/rsync binaries, or local Git repositories; no external hosts.
- Run focused tests for the changed area, then the full suite before finishing:

  ```bash
  bats test/test_sync.bats
  bats test/test_git.bats
  bats test/test_memory_sync.bats
  bats test/
  ```

- Do not hardcode test counts. Add regression coverage for security, conflict,
  deletion, symlink, and race behavior whenever changing those paths.
