#!/usr/bin/env bash
# skills-ctl.sh: install, uninstall, refresh, and check Claude Code skills from this repository.
#
#   skills-ctl.sh [status] [--target DIR]
#   skills-ctl.sh install [--all] [--copy] [--force] [--target DIR] [skill ...]
#   skills-ctl.sh uninstall [--target DIR] <skill ...>
#   skills-ctl.sh refresh [--target DIR]
#   skills-ctl.sh update [--target DIR]
#   skills-ctl.sh has-installed [--target DIR]
#
# Registry-by-directory: every skills/<name>/SKILL.md is discovered at runtime, so adding a skill never edits code.
# Ownership invariant: an entry in the target directory is ours only if it is a symlink into this checkout's skills/
# directory, or a real directory recorded for this checkout in .homelab-skills-manifest. Foreign entries are never
# overwritten without confirmation (or --force) and never removed by uninstall; `synced` is unconditionally untouchable.
# Default installs use symlinks so `git pull` updates skills live; --copy exists for checkouts (such as worktrees)
# whose paths may disappear.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd)"
SKILLS_SRC="$REPO_ROOT/skills"
DEFAULT_TARGET="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
MANIFEST_NAME=".homelab-skills-manifest"
RESERVED_NAME="synced"

WHIPTAIL_DESC_MAX=60
PLAIN_DESC_MAX=80
WHIPTAIL_MIN_COLS=60
WHIPTAIL_DEFAULT_COLS=80
WHIPTAIL_DEFAULT_ROWS=24
WHIPTAIL_CHROME_COLS=4
WHIPTAIL_CHROME_ROWS=8
WHIPTAIL_MIN_LIST_ROWS=4

PROBLEMS=0
TARGET="$DEFAULT_TARGET"
MODE_COPY=0
INSTALL_ALL=0
FORCE=0
NAMES=()

ok()   { printf '  \033[32mok\033[0m    %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; PROBLEMS=$((PROBLEMS + 1)); }
warn() { printf '  \033[33mwarn\033[0m  %s\n' "$*"; }
info() { printf '  ..    %s\n' "$*"; }

manifest_path() { printf '%s/%s' "$TARGET" "$MANIFEST_NAME"; }

guard_not_reserved() {
    if [ "$1" = "$RESERVED_NAME" ]; then
        echo "error: '$RESERVED_NAME' is reserved and never touched by this installer" >&2
        return 1
    fi
}

validate_name() {
    local name="$1"
    guard_not_reserved "$name" || return 1
    case "$name" in
        ""|.|..|.*|*/*|"$MANIFEST_NAME")
            echo "error: invalid skill name '$name'" >&2
            return 1 ;;
    esac
}

discover_skills() {
    local f dir name
    shopt -s nullglob
    local found=()
    for f in "$SKILLS_SRC"/*/SKILL.md; do
        dir="$(dirname "$f")"
        name="$(basename "$dir")"
        [ "$name" = "$RESERVED_NAME" ] && continue
        found+=("$name")
    done
    shopt -u nullglob
    [ "${#found[@]}" -gt 0 ] || return 0
    printf '%s\n' "${found[@]}" | LC_ALL=C sort
}

# Parse YAML front-matter descriptions in one Python pass (handles quoted and folded/literal multiline values)
# and collapse whitespace so whiptail items do not clip or wrap unpredictably.
load_descriptions() {
    local max_len="$1"
    python3 - "$SKILLS_SRC" "$max_len" <<'PY'
import os, re, sys

skills_src = sys.argv[1]
max_len = int(sys.argv[2])

def parse_desc(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return ""
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return ""
    end = None
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            end = i
            break
    if end is None:
        return ""
    fm = lines[1:end]
    i = 0
    while i < len(fm):
        m = re.match(r"^description\s*:\s*(.*)$", fm[i])
        if not m:
            i += 1
            continue
        rest = m.group(1).strip()
        if rest in ("|", "|-", "|+", ">", ">-", ">+"):
            parts = []
            i += 1
            while i < len(fm) and (fm[i].startswith((" ", "\t")) or fm[i].strip() == ""):
                parts.append(fm[i].strip())
                i += 1
            val = " ".join(p for p in parts if p)
        elif rest.startswith('"') or rest.startswith("'"):
            quote = rest[0]
            buf = rest[1:]
            while not (buf.endswith(quote) and not buf.endswith("\\" + quote)):
                i += 1
                if i >= len(fm):
                    break
                buf += " " + fm[i].strip()
            if buf.endswith(quote):
                buf = buf[:-1]
            val = buf.replace('\\"', '"') if quote == '"' else buf.replace("''", "'")
        else:
            parts = [rest]
            i += 1
            while i < len(fm) and fm[i].startswith((" ", "\t")):
                parts.append(fm[i].strip())
                i += 1
            val = " ".join(p for p in parts if p)
        val = re.sub(r"\s+", " ", val).strip()
        if len(val) > max_len:
            val = val[: max(0, max_len - 3)].rstrip() + "..."
        return val
    return ""

if not os.path.isdir(skills_src):
    sys.exit(0)
for name in sorted(os.listdir(skills_src)):
    if name.startswith(".") or name == "synced":
        continue
    skill_md = os.path.join(skills_src, name, "SKILL.md")
    if os.path.isfile(skill_md):
        print(f"{name}\t{parse_desc(skill_md)}")
PY
}

manifest_get() {
    local name="$1" mf
    mf="$(manifest_path)"
    [ -f "$mf" ] || return 1
    awk -F '\t' -v n="$name" '$1 == n { print $2; found=1; exit } END { exit !found }' "$mf"
}

manifest_set() {
    local name="$1" mf tmp
    mf="$(manifest_path)"
    mkdir -p "$TARGET"
    tmp="$TARGET/.manifest.tmp-$$"
    {
        if [ -f "$mf" ]; then
            awk -F '\t' -v n="$name" '$1 != n' "$mf"
        fi
        printf '%s\t%s\n' "$name" "$REPO_ROOT"
    } > "$tmp" && mv "$tmp" "$mf"
}

manifest_del() {
    local name="$1" mf tmp
    mf="$(manifest_path)"
    [ -f "$mf" ] || return 0
    tmp="$TARGET/.manifest.tmp-$$"
    awk -F '\t' -v n="$name" '$1 != n' "$mf" > "$tmp" || { rm -f "$tmp"; return 1; }
    if [ -s "$tmp" ]; then
        mv "$tmp" "$mf"
    else
        rm -f "$tmp" "$mf"
    fi
}

# Classify what currently sits at $TARGET/<name> relative to this checkout.
entry_state() {
    local name="$1" dst="$TARGET/$1" expected="$SKILLS_SRC/$1" resolved owner
    if [ -L "$dst" ]; then
        resolved="$(realpath -m "$dst" 2>/dev/null)"
        if [ "$resolved" = "$expected" ]; then
            [ -e "$dst" ] && echo "own_link" || echo "own_dangling"
        else
            [ -e "$dst" ] && echo "foreign_link" || echo "foreign_dangling"
        fi
    elif [ -d "$dst" ]; then
        if owner="$(manifest_get "$name")"; then
            [ "$owner" = "$REPO_ROOT" ] && echo "own_copy" || echo "foreign_copy"
        else
            echo "foreign_dir"
        fi
    elif [ -e "$dst" ]; then
        echo "foreign_dir"
    else
        echo "missing"
    fi
}

is_worktree() {
    local git_dir common_dir
    git_dir="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-dir 2>/dev/null)" || return 1
    common_dir="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ "$git_dir" != "$common_dir" ]
}

warn_if_worktree() {
    if [ "$MODE_COPY" -eq 0 ] && is_worktree; then
        warn "skills: $REPO_ROOT is a git worktree; symlinks break if it is removed (use --copy for a standalone copy)"
    fi
}

confirm_overwrite() {
    local dst="$1" reason="$2" reply
    if [ "$FORCE" -eq 1 ]; then
        return 0
    fi
    if [ -t 0 ]; then
        read -r -p "Overwrite $dst ($reason)? [y/N] " reply || return 1
        case "$reply" in y|Y|yes|YES) return 0 ;; esac
        return 1
    fi
    echo "error: refusing to overwrite $dst ($reason); re-run interactively or with --force" >&2
    return 1
}

install_one() {
    local name="$1" mode="$2" src="$SKILLS_SRC/$1" dst="$TARGET/$1" state tmp
    validate_name "$name" || return 1
    if [ ! -f "$src/SKILL.md" ]; then
        echo "error: skill '$name' not found at $src/SKILL.md" >&2
        return 1
    fi
    mkdir -p "$TARGET"
    state="$(entry_state "$name")"

    case "$state" in
        foreign_dir)
            confirm_overwrite "$dst" "existing non-symlink directory not in manifest" || return 1
            ;;
        foreign_link)
            confirm_overwrite "$dst" "symlink to $(readlink "$dst")" || return 1
            ;;
        foreign_dangling)
            confirm_overwrite "$dst" "dangling symlink to $(readlink "$dst")" || return 1
            ;;
        foreign_copy)
            confirm_overwrite "$dst" "copy installed from $(manifest_get "$name")" || return 1
            ;;
    esac

    if [ "$mode" = "copy" ]; then
        # Stage the copy first so a failed cp never leaves the target half-deleted.
        tmp="$TARGET/.${name}.tmp-$$"
        rm -rf "$tmp"
        cp -a "$src" "$tmp" || { rm -rf "$tmp"; return 1; }
        rm -rf "$dst"
        mv "$tmp" "$dst" || { rm -rf "$tmp"; return 1; }
        manifest_set "$name"
        ok "skills/$name: installed (copy)"
    else
        if [ "$state" = "own_link" ]; then
            manifest_del "$name"
            ok "skills/$name: already installed (symlink)"
            return 0
        fi
        rm -rf "$dst"
        ln -s "$src" "$dst" || return 1
        manifest_del "$name"
        ok "skills/$name: installed (symlink -> $src)"
    fi
}

uninstall_one() {
    local name="$1" dst="$TARGET/$1" state
    validate_name "$name" || return 1
    state="$(entry_state "$name")"
    case "$state" in
        own_link|own_dangling)
            rm -f "$dst"
            manifest_del "$name"
            ok "skills/$name: removed symlink"
            ;;
        own_copy)
            rm -rf "$dst"
            manifest_del "$name"
            ok "skills/$name: removed copy"
            ;;
        missing)
            info "skills/$name: not installed"
            ;;
        foreign_dir)
            echo "error: refusing to remove $dst (not installed by this repository)" >&2
            return 1
            ;;
        foreign_link|foreign_dangling)
            echo "error: refusing to remove $dst (symlink points to $(readlink "$dst"), not this checkout)" >&2
            return 1
            ;;
        foreign_copy)
            echo "error: refusing to remove $dst (copy installed from $(manifest_get "$name"), not this checkout)" >&2
            return 1
            ;;
    esac
}

is_owned_installed() {
    case "$(entry_state "$1")" in
        own_link|own_copy) return 0 ;;
        *) return 1 ;;
    esac
}

is_owned_any() {
    case "$(entry_state "$1")" in
        own_link|own_copy|own_dangling) return 0 ;;
        *) return 1 ;;
    esac
}

has_installed_cmd() {
    local name entry base mf
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        is_owned_installed "$name" && return 0
    done < <(discover_skills)
    if [ -d "$TARGET" ]; then
        shopt -s nullglob
        for entry in "$TARGET"/*; do
            base="$(basename "$entry")"
            [ "$base" = "$RESERVED_NAME" ] && continue
            [ "$base" = "$MANIFEST_NAME" ] && continue
            is_owned_any "$base" && return 0
        done
        shopt -u nullglob
    fi
    mf="$(manifest_path)"
    [ -f "$mf" ] && awk -F '\t' -v r="$REPO_ROOT" '$2 == r { found=1; exit } END { exit !found }' "$mf"
}

refresh_cmd() {
    local name state refreshed=0 rc=0
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        state="$(entry_state "$name")"
        case "$state" in
            own_link)
                ok "skills/$name: symlink up to date"
                refreshed=$((refreshed + 1))
                ;;
            own_copy)
                install_one "$name" copy || rc=1
                refreshed=$((refreshed + 1))
                ;;
        esac
    done < <(discover_skills)
    if [ "$refreshed" -eq 0 ]; then
        info "skills: none installed from this checkout, nothing refreshed"
    fi
    return "$rc"
}

status_cmd() {
    local name state src dst owner avail=0 installed=0 entry base
    declare -A seen=()
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        seen["$name"]=1
        avail=$((avail + 1))
        src="$SKILLS_SRC/$name"
        dst="$TARGET/$name"
        state="$(entry_state "$name")"
        case "$state" in
            own_link)
                installed=$((installed + 1))
                ok "skills/$name: installed (symlink)"
                ;;
            own_copy)
                installed=$((installed + 1))
                if diff -rq "$src" "$dst" >/dev/null 2>&1; then
                    ok "skills/$name: installed (copy)"
                else
                    warn "skills/$name: installed copy differs from checkout (homelab skills update)"
                fi
                ;;
            missing)
                info "skills/$name: not installed"
                ;;
            foreign_dir)
                warn "skills/$name: foreign directory at $dst (not managed by this repo)"
                ;;
            foreign_link)
                warn "skills/$name: foreign symlink -> $(readlink "$dst")"
                ;;
            foreign_copy)
                owner="$(manifest_get "$name")"
                warn "skills/$name: copy managed by another checkout ($owner)"
                ;;
            own_dangling|foreign_dangling)
                bad "skills/$name: broken symlink -> $(readlink "$dst")"
                ;;
        esac
    done < <(discover_skills)

    # Scan target for dangling symlinks (outside synced/) and orphaned copies removed from skills/.
    if [ -d "$TARGET" ]; then
        shopt -s nullglob
        for entry in "$TARGET"/*; do
            base="$(basename "$entry")"
            [ "$base" = "$RESERVED_NAME" ] && continue
            [ "$base" = "$MANIFEST_NAME" ] && continue
            [ -n "${seen[$base]:-}" ] && continue
            if [ -L "$entry" ] && [ ! -e "$entry" ]; then
                bad "skills/$base: broken symlink -> $(readlink "$entry")"
            elif [ -d "$entry" ] && owner="$(manifest_get "$base")" && [ "$owner" = "$REPO_ROOT" ]; then
                installed=$((installed + 1))
                warn "skills/$base: installed copy, source missing from repo (homelab skills uninstall $base)"
            fi
        done
        shopt -u nullglob
    fi

    if [ "$avail" -eq 0 ]; then
        warn "skills: no skills found in $SKILLS_SRC"
    elif [ "$installed" -eq 0 ]; then
        warn "skills: 0/$avail installed (homelab skills install)"
    fi
    [ "$PROBLEMS" -eq 0 ]
}

reconcile_selection() {
    local mode="$1"; shift
    local -A wanted=()
    local name rc=0
    for name in "$@"; do
        [ -n "$name" ] || continue
        wanted["$name"]=1
    done
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        if [ -n "${wanted[$name]:-}" ]; then
            install_one "$name" "$mode" || rc=1
        elif is_owned_any "$name"; then
            uninstall_one "$name" || rc=1
        fi
    done < <(discover_skills)
    return "$rc"
}

interactive_whiptail() {
    local mode="$1" desc_max="$WHIPTAIL_DESC_MAX"
    local -a items=() selected=()
    local name desc state on_off
    local cols rows list_rows raw

    cols="$(tput cols 2>/dev/null || echo "$WHIPTAIL_DEFAULT_COLS")"
    rows="$(tput lines 2>/dev/null || echo "$WHIPTAIL_DEFAULT_ROWS")"
    cols=$((cols - WHIPTAIL_CHROME_COLS))
    [ "$cols" -lt "$WHIPTAIL_MIN_COLS" ] && cols="$WHIPTAIL_MIN_COLS"
    list_rows=$((rows - WHIPTAIL_CHROME_ROWS))
    [ "$list_rows" -lt "$WHIPTAIL_MIN_LIST_ROWS" ] && list_rows="$WHIPTAIL_MIN_LIST_ROWS"

    while IFS=$'\t' read -r name desc; do
        [ -n "$name" ] || continue
        state="$(entry_state "$name")"
        case "$state" in own_link|own_copy|own_dangling) on_off=ON ;; *) on_off=OFF ;; esac
        items+=("$name" "$desc" "$on_off")
    done < <(load_descriptions "$desc_max")

    [ "${#items[@]}" -gt 0 ] || { warn "skills: no skills found in $SKILLS_SRC"; return 0; }
    [ "$list_rows" -gt $(( ${#items[@]} / 3 )) ] && list_rows=$(( ${#items[@]} / 3 ))

    raw="$(whiptail --separate-output --title "homelab skills" \
        --checklist "Choose skills to install (uncheck to remove):" \
        "$rows" "$cols" "$list_rows" "${items[@]}" 3>&1 1>&2 2>&3)" || {
        echo "cancelled"
        return 0
    }
    while IFS= read -r name; do
        [ -n "$name" ] && selected+=("$name")
    done <<< "$raw"
    reconcile_selection "$mode" "${selected[@]}"
}

interactive_plain() {
    local mode="$1"
    local -a names=() descs=() selected=()
    local name desc mark i=0 input tok
    echo "Skills in $SKILLS_SRC (target: $TARGET):"
    while IFS=$'\t' read -r name desc; do
        [ -n "$name" ] || continue
        i=$((i + 1))
        names+=("$name")
        descs+=("$desc")
        if is_owned_any "$name"; then mark="x"; else mark=" "; fi
        printf '  %d) [%s] %s - %s\n' "$i" "$mark" "$name" "$desc"
    done < <(load_descriptions "$PLAIN_DESC_MAX")

    [ "$i" -gt 0 ] || { warn "skills: no skills found in $SKILLS_SRC"; return 0; }
    printf 'Enter numbers to keep installed (e.g. "1 3", "all", "none", or Enter to cancel): '
    read -r input || { echo ""; echo "cancelled"; return 0; }
    input="$(printf '%s' "$input" | tr ',' ' ')"
    case "$input" in
        ""|q|Q|cancel)
            echo "cancelled"
            return 0 ;;
        all|ALL)
            selected=("${names[@]}") ;;
        none|NONE)
            selected=() ;;
        *)
            for tok in $input; do
                case "$tok" in
                    ''|*[!0-9]*)
                        echo "error: invalid selection '$tok'" >&2; return 2 ;;
                esac
                if [ "$tok" -lt 1 ] || [ "$tok" -gt "$i" ]; then
                    echo "error: selection '$tok' out of range 1..$i" >&2; return 2
                fi
                selected+=("${names[$((tok - 1))]}")
            done ;;
    esac
    reconcile_selection "$mode" "${selected[@]}"
}

install_cmd() {
    local mode="symlink" rc=0 name
    [ "$MODE_COPY" -eq 1 ] && mode="copy"
    warn_if_worktree

    if [ "$INSTALL_ALL" -eq 1 ]; then
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            install_one "$name" "$mode" || rc=1
        done < <(discover_skills)
        return "$rc"
    fi

    if [ "${#NAMES[@]}" -gt 0 ]; then
        for name in "${NAMES[@]}"; do
            install_one "$name" "$mode" || rc=1
        done
        return "$rc"
    fi

    if [ -t 0 ] && [ -t 1 ] && command -v whiptail >/dev/null 2>&1; then
        interactive_whiptail "$mode"
    else
        interactive_plain "$mode"
    fi
}

uninstall_cmd() {
    local name rc=0
    [ "${#NAMES[@]}" -gt 0 ] || { echo "usage: $0 uninstall [--target DIR] <skill ...>" >&2; return 2; }
    for name in "${NAMES[@]}"; do
        uninstall_one "$name" || rc=1
    done
    return "$rc"
}

usage() { sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

ACTION="${1:-status}"
[ "$#" -gt 0 ] && shift

# Parse flags in any position after the subcommand so both `install --copy foo` and `install foo --copy` work.
while [ "$#" -gt 0 ]; do
    case "$1" in
        --target)
            [ "$#" -ge 2 ] || { echo "error: --target requires a directory" >&2; exit 2; }
            TARGET="$2"; shift 2 ;;
        --target=*)
            TARGET="${1#--target=}"; shift ;;
        --all)   INSTALL_ALL=1; shift ;;
        --copy)  MODE_COPY=1; shift ;;
        --force) FORCE=1; shift ;;
        --)      shift; NAMES+=("$@"); break ;;
        -h|--help) usage; exit 0 ;;
        -*)      echo "error: unknown flag '$1'" >&2; exit 2 ;;
        *)       NAMES+=("$1"); shift ;;
    esac
done

case "$ACTION" in
    status)             status_cmd ;;
    install|reinstall)  install_cmd ;;
    uninstall|remove)   uninstall_cmd ;;
    refresh)            refresh_cmd ;;
    has-installed)      has_installed_cmd ;;
    update)             exec "$REPO_ROOT/homelab" skills update --target "$TARGET" ;;
    help|-h|--help)     usage ;;
    *)                  echo "usage: $0 status|install|uninstall|refresh|update [--target DIR] ..." >&2; exit 2 ;;
esac
