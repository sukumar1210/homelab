#!/usr/bin/env bash
# test_skills.sh: end-to-end checks for bin/skills-ctl.sh and `homelab skills` against throwaway repos, HOME, and target
# directories. Never touches ~/.claude/skills or /srv/sources/homelab. Run from anywhere: ./test_skills.sh
set -uo pipefail
SRC="$(cd "$(dirname "$(realpath "$0")")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
FAILS=0
CHECKS=0
check() {
    CHECKS=$((CHECKS + 1))
    if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; FAILS=$((FAILS + 1)); fi
}

git_() { git -c user.name=test -c user.email=test@test "$@"; }

# Build a throwaway upstream + checkout containing the real pr-self-review plus a synthetic skill (proves discovery
# needs no code change) and a stand-in `synced` directory inside the target.
mkdir -p "$T/home/.claude" "$T/target/synced" "$T/bin"
echo "keep" > "$T/target/synced/sentinel.txt"

cp -r "$SRC/." "$T/up" && rm -rf "$T/up/.git"
mkdir -p "$T/up/skills/alpha-skill"
cat > "$T/up/skills/alpha-skill/SKILL.md" <<'EOF'
---
name: alpha-skill
description: >
  Multi-line folded description
  for testing front-matter parsing.
---
# alpha-skill
EOF
# Also prove skills/synced/ in repo is ignored and never installed.
mkdir -p "$T/up/skills/synced"
printf -- '---\nname: synced\ndescription: must be ignored\n---\n' > "$T/up/skills/synced/SKILL.md"

git_ -C "$T/up" init -q -b main && git_ -C "$T/up" add -A && git_ -C "$T/up" commit -qm base
git clone -q "$T/up" "$T/repo"

# Stand-ins so `homelab status` / `homelab update` never touch system units or sudo.
printf '#!/bin/sh\necho "$*" >> %s/sudo.log\nexit 0\n' "$T" > "$T/bin/sudo"
printf '#!/bin/sh\necho "$*" >> %s/systemctl.log\nexit 1\n' "$T" > "$T/bin/systemctl"
chmod +x "$T/bin/sudo" "$T/bin/systemctl"

# Override target via env var and CLI flag; prove --target wins over CLAUDE_SKILLS_DIR.
hl() {
    HOME="$T/home" PATH="$T/bin:$PATH" CLAUDE_SKILLS_DIR="$T/env-target" \
        "$T/repo/homelab" "$@" > "$T/out" 2>&1
}
ctl() {
    HOME="$T/home" PATH="$T/bin:$PATH" CLAUDE_SKILLS_DIR="$T/target" \
        "$T/repo/bin/skills-ctl.sh" "$@" > "$T/out" 2>&1
}

# 1. Empty target status warns (never OK) and exits 0; env var override works.
ctl status; rc=$?
check "empty status warns and exits 0 (never ok)"   '[ "$rc" -eq 0 ] && grep -qE "warn.*skills: 0/2 installed" "$T/out" && ! grep -qE "ok.*skills/" "$T/out"'

# 2. --target overrides CLAUDE_SKILLS_DIR.
hl skills install --all --target "$T/target"; rc=$?
check "install --all exits 0 via --target"          '[ "$rc" -eq 0 ] && [ -L "$T/target/alpha-skill" ] && [ -L "$T/target/pr-self-review" ] && [ ! -e "$T/env-target" ]'
check "install --all ignores repo skills/synced"    '[ "$(cat "$T/target/synced/sentinel.txt")" = "keep" ] && [ ! -L "$T/target/synced" ]'
check "install --all is idempotent on rerun"        'hl skills install --all --target "$T/target" && grep -q "already installed (symlink)" "$T/out" && [ -L "$T/target/pr-self-review" ]'

# 3. Interactive plain fallback (no TTY, no whiptail): pre-checks installed, unchecking removes only unchecked skill.
printf '2\n' | HOME="$T/home" PATH="$T/bin:/usr/bin:/bin" "$T/repo/homelab" skills install --target "$T/target" > "$T/out" 2>&1; rc=$?
check "plain prompt parses folded description"      '[ "$rc" -eq 0 ] && grep -q "Multi-line folded description for testing" "$T/out"'
check "plain prompt uncheck removes only unchecked" '[ ! -e "$T/target/alpha-skill" ] && [ -L "$T/target/pr-self-review" ]'

# 4. Additive named install + explicit uninstall.
hl skills install alpha-skill --target "$T/target"; rc=$?
check "named install is additive"                   '[ "$rc" -eq 0 ] && [ -L "$T/target/alpha-skill" ] && [ -L "$T/target/pr-self-review" ]'
hl skills uninstall alpha-skill --target "$T/target"; rc=$?
check "uninstall removes only named skill"          '[ "$rc" -eq 0 ] && [ ! -e "$T/target/alpha-skill" ] && [ -L "$T/target/pr-self-review" ] && [ -f "$T/repo/skills/alpha-skill/SKILL.md" ]'

# 5. Switching symlink <-> --copy needs no --force; manifest records copy; stale copy warns; homelab update refreshes.
hl skills install --copy pr-self-review --target "$T/target"; rc=$?
check "symlink -> --copy needs no --force"          '[ "$rc" -eq 0 ] && [ -d "$T/target/pr-self-review" ] && [ ! -L "$T/target/pr-self-review" ] && grep -q "^pr-self-review	" "$T/target/.homelab-skills-manifest"'
echo "<!-- upstream change -->" >> "$T/up/skills/pr-self-review/SKILL.md"
git_ -C "$T/up" add -A && git_ -C "$T/up" commit -qm "update skill"
HOME="$T/home" PATH="$T/bin:$PATH" CLAUDE_SKILLS_DIR="$T/target" "$T/repo/homelab" update > "$T/out" 2>&1; rc=$?
check "homelab update refreshes installed copy"     '[ "$rc" -eq 0 ] && grep -q "upstream change" "$T/target/pr-self-review/SKILL.md"'
check "homelab update skips unselected skills"      '[ ! -e "$T/target/alpha-skill" ]'
# Stale copy detection before refresh.
echo "<!-- local drift -->" >> "$T/target/pr-self-review/SKILL.md"
ctl status; rc=$?
check "stale copy warns and is not reported ok"     '[ "$rc" -eq 0 ] && grep -qE "warn.*skills/pr-self-review: installed copy differs" "$T/out"'
hl skills install pr-self-review --target "$T/target"; rc=$?
check "--copy -> symlink needs no --force"          '[ "$rc" -eq 0 ] && [ -L "$T/target/pr-self-review" ] && [ ! -e "$T/target/.homelab-skills-manifest" ]'

# 6. Foreign real directory & foreign symlink guards (plus --force on foreign dir only).
mkdir -p "$T/target/alpha-skill"
echo "foreign" > "$T/target/alpha-skill/keep.txt"
hl skills install alpha-skill --target "$T/target"; rc=$?
check "refuses to overwrite foreign directory"      '[ "$rc" -ne 0 ] && [ -f "$T/target/alpha-skill/keep.txt" ]'
hl skills uninstall alpha-skill --target "$T/target"; rc=$?
check "refuses to uninstall foreign directory"      '[ "$rc" -ne 0 ] && [ -f "$T/target/alpha-skill/keep.txt" ]'
ctl status; rc=$?
check "status warns on foreign directory"           '[ "$rc" -eq 0 ] && grep -qE "warn.*skills/alpha-skill: foreign directory" "$T/out"'
hl skills install --force alpha-skill --target "$T/target"; rc=$?
check "--force overwrites foreign directory"        '[ "$rc" -eq 0 ] && [ -L "$T/target/alpha-skill" ]'

mkdir -p "$T/other/alpha-skill"
rm -f "$T/target/alpha-skill" && ln -s "$T/other/alpha-skill" "$T/target/alpha-skill"
hl skills install alpha-skill --target "$T/target"; rc=$?
check "refuses to overwrite foreign symlink"        '[ "$rc" -ne 0 ] && [ "$(readlink "$T/target/alpha-skill")" = "$T/other/alpha-skill" ]'
hl skills uninstall alpha-skill --target "$T/target"; rc=$?
check "refuses to uninstall foreign symlink"        '[ "$rc" -ne 0 ] && [ -L "$T/target/alpha-skill" ]'
ctl status; rc=$?
check "status warns on foreign symlink"             '[ "$rc" -eq 0 ] && grep -qE "warn.*skills/alpha-skill: foreign symlink" "$T/out"'
rm -f "$T/target/alpha-skill"

# 7. synced is unconditionally protected, even with --force.
hl skills install --force synced --target "$T/target"; rc=$?
check "refuses install --force synced"              '[ "$rc" -ne 0 ] && [ "$(cat "$T/target/synced/sentinel.txt")" = "keep" ]'
hl skills uninstall --force synced --target "$T/target"; rc=$?
check "refuses uninstall --force synced"            '[ "$rc" -ne 0 ] && [ "$(cat "$T/target/synced/sentinel.txt")" = "keep" ]'

# 8. Dangling symlink makes status exit 1; uninstall cleans own dangling link only.
ln -s "$T/nowhere" "$T/target/broken-foreign"
ctl status; rc=$?
check "foreign dangling symlink makes status fail"  '[ "$rc" -eq 1 ] && grep -qE "FAIL.*skills/broken-foreign: broken symlink" "$T/out"'
hl skills uninstall broken-foreign --target "$T/target"; rc=$?
check "refuses to uninstall foreign dangling link"  '[ "$rc" -ne 0 ] && [ -L "$T/target/broken-foreign" ]'
rm -f "$T/target/broken-foreign"

ln -s "$T/repo/skills/removed-skill" "$T/target/removed-skill"
ctl status; rc=$?
check "own dangling symlink makes status fail"      '[ "$rc" -eq 1 ] && grep -qE "FAIL.*skills/removed-skill: broken symlink" "$T/out"'
hl skills uninstall removed-skill --target "$T/target"; rc=$?
check "uninstall removes own dangling symlink"      '[ "$rc" -eq 0 ] && [ ! -L "$T/target/removed-skill" ]'

# 9. Worktree warning fires on symlink install from a linked worktree.
git_ -C "$T/repo" worktree add -q -b wt-test "$T/wt"
HOME="$T/home" PATH="$T/bin:$PATH" "$T/wt/bin/skills-ctl.sh" install alpha-skill --target "$T/wt-target" > "$T/out" 2>&1; rc=$?
check "warns when installing symlink from worktree" '[ "$rc" -eq 0 ] && grep -q "git worktree" "$T/out" && grep -q "\-\-copy" "$T/out"'

# 10. synced sentinel survived the entire flow untouched.
check "synced sentinel untouched end-to-end"        '[ "$(cat "$T/target/synced/sentinel.txt")" = "keep" ] && [ ! -L "$T/target/synced" ]'

# 11. Real target sanity check untouched by tests: never referenced above.
echo "($CHECKS checks)"
[ "$FAILS" -eq 0 ] && echo "all passed" || { echo "$FAILS failed"; exit 1; }
