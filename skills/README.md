# Skills

Claude Code skills owned by this repository. Each skill is one directory directly under `skills/`:

```
skills/
  README.md
  <skill-name>/
    SKILL.md          # required; YAML front matter + instructions
    ...               # optional sibling files referenced by the skill
```

`bin/skills-ctl.sh` (invoked as `homelab skills ...`) discovers skills by scanning `skills/*/SKILL.md`. Adding a skill
needs no code change: add the directory and commit it.

## Front matter

Start `SKILL.md` with YAML front matter containing `name` and a one-line (or quoted / block-scalar) `description`:

```yaml
---
name: my-skill
description: One-line summary of what this skill does and when to use it.
---
```

The installer collapses whitespace in `description` and truncates it to fit the terminal checklist (`whiptail` or the
plain numbered fallback).

## Rules and naming

- **Never name a skill `synced`.** `~/.claude/skills/synced` is reserved and unconditionally ignored/rejected by the
  installer (even with `--force`).
- Avoid leading dots, slashes, and `.homelab-skills-manifest` (used by `--copy` mode to record ownership).
- Keep sibling assets inside the skill's own directory so both symlink and `--copy` installs are self-contained.

## Symlink vs. `--copy` (and worktrees)

By default, `homelab skills install` creates a symlink `~/.claude/skills/<name> -> <checkout>/skills/<name>` so
`homelab update` (`git pull`) updates installed skills with no reinstall.

If you install from a **git worktree** (e.g. `~/sources/worktrees/homelab/<branch>`), removing that worktree later
breaks every symlink pointing into it (which `homelab skills status` flags as a broken symlink and exits 1). Either:

- install from the main checkout (`/srv/sources/homelab`), or
- pass `--copy`, which copies the directory into the target and records `<name>\t<repo_root>` in
  `<target>/.homelab-skills-manifest` so `status` can detect stale copies and `update`/`uninstall` know what this repo
  owns.
