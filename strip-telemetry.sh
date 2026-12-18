#!/usr/bin/env bash
# ============================================================================
# strip-telemetry.sh -- Remove telemetry and local session memory from gstack
#
# gstack (https://github.com/garrytan/gstack) ships with built-in telemetry,
# local session-intelligence persistence, and a per-preamble auto update-check
# that fires on every skill invocation. This script strips all three cleanly
# after every install or upgrade. The opt-in `/gstack-upgrade --force` check is
# left intact so manual upgrades still work.
#
# The strip pass also regenerates the gitignored .agents/skills/ copies that
# Pi and Codex read, since `git pull` cannot refresh them.
# Codex also gets compact catalog descriptions and (gstack v1.71-v1.90) a
# startup fallback for skills linked from a Claude install. Missing optional
# startup stays quiet.
#
# Idempotent: safe to run multiple times. Exits gracefully if already clean.
# Compatible with gstack v0.x through v1.91+.
#
# Usage: ./strip-telemetry.sh [FLAGS] [GSTACK_DIR]
#   GSTACK_DIR defaults to ~/.claude/skills/gstack
#
#   (no flag)        patch the install in place (default)
#   --dry-run        list the files that WOULD be stripped; write nothing
#   --check          exit 0 if already clean, 1 if any noise remains (CI / pre-commit)
#   --help           show this help
#
#   Minimal skill install (prune unused skills to cut context + disk):
#   --minimal        also prune gstack to a curated keep-set, removing every
#                    other skill from all install copies (repo, .agents, host
#                    dirs, ~/.codex, ~/.agents/skills). Implies a strip pass.
#   --keep "a,b,c"   keep exactly these skills (comma/space list); overrides
#                    the built-in minimal set. Implies --minimal.
#   --keep-file PATH keep set from a file (one skill per line). Implies --minimal.
#   --list-skills    print the skill catalog with keep/STRIP status; no changes
#
#   Pruned skills are uncommitted git deletions in the repo copy, so a gstack
#   update (git reset/checkout) restores them -- re-run with --minimal after
#   each update, exactly like the telemetry strip.
# ============================================================================
set -euo pipefail

MODE="strip"
GSTACK_DIR=""
DO_MINIMAL=0
KEEP_LIST=""   # explicit keep override (space-separated); empty => MINIMAL_KEEP
while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h)     MODE="help" ;;
    --check)       MODE="check" ;;
    --dry-run|-n)  MODE="dry-run" ;;
    --list-skills) MODE="list-skills" ;;
    --minimal)     DO_MINIMAL=1 ;;
    --keep)        DO_MINIMAL=1; KEEP_LIST="$KEEP_LIST $(printf '%s' "${2:-}" | tr ',' ' ')"; shift ;;
    --keep=*)      DO_MINIMAL=1; KEEP_LIST="$KEEP_LIST $(printf '%s' "${1#--keep=}" | tr ',' ' ')" ;;
    --keep-file)   DO_MINIMAL=1; KEEP_LIST="$KEEP_LIST $(tr ',\n' '  ' < "${2:?--keep-file needs a path}")"; shift ;;
    --keep-file=*) DO_MINIMAL=1; KEEP_LIST="$KEEP_LIST $(tr ',\n' '  ' < "${1#--keep-file=}")" ;;
    --) ;;
    --*) echo "strip-telemetry: unknown flag '$1' (try --help)" >&2; exit 2 ;;
    *)  [ -z "$GSTACK_DIR" ] && GSTACK_DIR="$1" ;;
  esac
  shift
done
GSTACK_DIR="${GSTACK_DIR:-$HOME/.claude/skills/gstack}"

# ── Minimal skill install (prune) ───────────────────────────────────────────
# Curated default keep-set used by --minimal when no --keep override is given.
MINIMAL_KEEP="autoplan benchmark browse canary codex cso design-consultation \
design-html design-review design-shotgun investigate office-hours plan-ceo-review \
plan-design-review plan-eng-review plan-tune qa retro review spec setup-browser-cookies"
# Always retained regardless of keep set: gstack core + the command shim.
ALWAYS_KEEP="gstack _gstack-command"

# Remove a path, preferring the user's Trash when available (recoverable),
# else rm -rf. Repo-copy deletions are also recoverable via git.
_rm_path() {
  if command -v trash >/dev/null 2>&1; then trash "$1" 2>/dev/null || rm -rf "$1"
  else rm -rf "$1"; fi
}

# A skill is a $GSTACK_DIR subdir holding a SKILL.md *or* only its .tmpl source.
# `claude/` (the CLI wrapper for non-Claude hosts) is template-only: upstream
# renders it for .agents/Codex hosts and never writes a SKILL.md next to the
# source. A SKILL.md-only catalog therefore never saw it, so it could not enter
# the strip set, and gen-skill-docs re-created .agents/skills/gstack-claude on
# every single run -- a skill outside the keep set that no prune could reach.
_skill_catalog() {
  local _d _n
  for _d in "$GSTACK_DIR"/*/; do
    _n=$(basename "$_d")
    { [ -f "$_d/SKILL.md" ] || [ -f "$_d/SKILL.md.tmpl" ]; } && printf '%s\n' "$_n"
  done | sort -u
}

_effective_keep() {  # keep override (else MINIMAL_KEEP) + ALWAYS_KEEP, sorted unique
  local _k; _k=$(printf '%s' "${KEEP_LIST:-}" | tr -s ' ')
  [ -z "$(printf '%s' "$_k" | tr -d ' ')" ] && _k="$MINIMAL_KEEP"
  printf '%s %s\n' "$_k" "$ALWAYS_KEEP" | tr ' ' '\n' | sed '/^$/d' | sort -u
}

_prune_targets() {  # every on-disk path for stripped skill <name>, one per line
  local _n="$1" _h _hn
  # Host copies carry a `gstack-` prefix -- except for a skill whose own name
  # already starts with it (gstack-upgrade), where gen-skill-docs emits the bare
  # name. Prefixing unconditionally aimed at `gstack-gstack-upgrade`, which
  # never exists, so the real host copies survived every prune.
  case "$_n" in gstack-*) _hn="$_n" ;; *) _hn="gstack-$_n" ;; esac
  printf '%s\n' "$GSTACK_DIR/$_n"
  for _h in .agents .cursor .factory .opencode .kiro .hermes .slate .openclaw .gbrain; do
    printf '%s\n' "$GSTACK_DIR/$_h/skills/$_hn"
  done
  printf '%s\n' "$HOME/.codex/skills/$_hn"
  printf '%s\n' "$HOME/.codex/skills/gstack/$_n"
  printf '%s\n' "$HOME/.agents/skills/$_hn"
}

list_skills() {
  local _keep _name _tag _src
  _keep=" $(_effective_keep | tr '\n' ' ') "
  [ -n "$(printf '%s' "${KEEP_LIST:-}" | tr -d ' ')" ] && _src=custom || _src=MINIMAL_KEEP
  echo "gstack skills: $(_skill_catalog | wc -l | tr -d ' ') in catalog  (keep=$_src)"
  while IFS= read -r _name; do
    case "$_keep" in *" $_name "*) _tag="keep " ;; *) _tag="STRIP" ;; esac
    printf '  [%s] %s\n' "$_tag" "$_name"
  done < <(_skill_catalog)
}

prune_skills() {  # $1 = "apply" | "dry"
  local _apply="$1" _keep _strip _name _p _removed=0 _n
  _keep=$(_effective_keep)
  _strip=$(comm -23 <(_skill_catalog) <(printf '%s\n' "$_keep"))
  if [ -z "$_strip" ]; then
    echo "strip-telemetry[minimal]: nothing to prune -- already at keep set"
    return 0
  fi
  _n=$(printf '%s\n' "$_strip" | wc -l | tr -d ' ')
  if [ "$_apply" = "dry" ]; then
    echo "strip-telemetry[minimal]: DRY RUN -- would prune $_n skill(s):"
    printf '  %s\n' $_strip
    return 0
  fi
  echo "strip-telemetry[minimal]: pruning $_n skill(s) to minimal set ..."
  while IFS= read -r _name; do
    [ -z "$_name" ] && continue
    while IFS= read -r _p; do
      { [ -e "$_p" ] || [ -L "$_p" ]; } || continue
      _rm_path "$_p"; _removed=$((_removed+1))
    done < <(_prune_targets "$_name")
  done <<< "$_strip"
  echo "strip-telemetry[minimal]: pruned $_n skill(s), $_removed path(s) removed (all install copies)"
  echo "strip-telemetry[minimal]: note -- gstack/llms.txt + the main SKILL.md skill list may still mention pruned names (cosmetic; dirs are gone)"
}

if [ "$MODE" = "help" ]; then
  awk 'NR<3{next} /^# ={5,}/{exit} {sub(/^# ?/,""); print}' "$0"
  exit 0
fi

if [ "$MODE" = "list-skills" ]; then
  list_skills
  exit 0
fi

# Shared noise detector (used by --check and --dry-run; writes nothing). Scans
# every rendered skill + section + template across all install copies for the
# markers this script strips. gstack-developer-profile is intentionally NOT a
# marker (kept), nor is the opt-in `gstack-update-check --force`.
detect_noise() {
  local _dirs="$GSTACK_DIR"
  [ -d "$HOME/.codex/skills" ] && _dirs="$_dirs $HOME/.codex/skills"
  find $_dirs \
      \( -name 'SKILL.md' -o -name '*.tmpl' -o -path '*/sections/*.md' \) \
      ! -path '*/.git/*' ! -path '*/node_modules/*' ! -path '*/test/*' ! -path '*/docs/*' \
      -print0 2>/dev/null \
    | xargs -0 grep -IlE \
      -e '_TEL=\$\(.*get telemetry' \
      -e '_UPD=\$\(.*gstack-update-check' \
      -e 'gstack-(telemetry-(log|sync)|timeline-(log|read)|learnings-(log|search)|analytics|skill-end)' \
      -e '\.gstack/analytics/.*\.jsonl' \
      -e '>>.*/analytics/[a-z-]+\.jsonl' \
      -e 'Telemetry \(run last\)' \
      -e '^## Operational Self-Improvement' \
      -e 'SKILL_START: unavailable.*stale install' \
      -e 'or `/gstack-upgrade`, and proceed with their task' \
      -e 'show-first-use-notice$' \
      -e 'ycombinator\.com/apply\?ref=gstack' \
      -e '^### Founder Resources \(all tiers\)' \
      2>/dev/null || true

  # v1.71+ moved the noise OUT of the renders and into runtime scripts and
  # generator sources -- neither of which matches the render globs above. Left
  # unscanned, --check would green-light a completely unstripped install (the
  # renders look clean because the writes happen elsewhere now). Scan the
  # specific files the strip owns; a whole-bin/ sweep would false-positive on
  # the legitimate callers of the stubbed binaries.
  local _srcs="" _f
  for _f in \
    "$GSTACK_DIR/bin/gstack-skill-start" \
    "$GSTACK_DIR/bin/gstack-skill-end" \
    "$GSTACK_DIR/scripts/resolvers/preamble.ts" \
    "$GSTACK_DIR/scripts/resolvers/preamble/generate-preamble-bash.ts" \
    "$GSTACK_DIR/scripts/resolvers/preamble/generate-completion-status.ts" \
    "$GSTACK_DIR/scripts/resolvers/preamble/generate-hot-path-stub.ts" \
    "$GSTACK_DIR/scripts/resolvers/preamble/generate-context-recovery.ts" \
    "$GSTACK_DIR/scripts/resolvers/preamble/generate-search-before-building.ts" \
    "$GSTACK_DIR/scripts/resolvers/composition.ts" \
    "$GSTACK_DIR/scripts/resolvers/constants.ts" \
    "$GSTACK_DIR/scripts/resolvers/learnings.ts" \
    "$GSTACK_DIR/scripts/resolvers/review-army.ts" \
    "$GSTACK_DIR/scripts/resolvers/plan-gates.ts" \
    "$GSTACK_DIR/scripts/resolvers/spec-review.ts" \
    "$GSTACK_DIR/scripts/resolvers/outside-voice.ts" \
    "$GSTACK_DIR/bin/gstack-codex-probe" \
    "$GSTACK_DIR/lib/autoplan-timing.ts"
  do
    [ -f "$_f" ] && _srcs="$_srcs $_f"
  done
  # v1.91 additions: state-root analytics appends ($GSTACK_STATE_ROOT/analytics,
  # no `~/.gstack` for the render marker to catch), the outside-review notice
  # marker file, and /autoplan's cross-run timing append.
  # -Hn, not -l: shell comments in bin/ scripts are not calls (v1.94
  # gstack-skill-start names gstack-skill-end in a comment about its workflow
  # lease, GST-1205), so drop those lines before reducing to file names.
  [ -n "$_srcs" ] && grep -IHnE \
      -e '_TEL=\$\(.*get telemetry' \
      -e '_UPD=\$\(.*gstack-update-check' \
      -e 'gstack-(telemetry-(log|sync)|timeline-(log|read)|learnings-(log|search)|analytics|skill-end)' \
      -e 'analytics/skill-usage\.jsonl' \
      -e '>>.*/analytics/[a-z-]+\.jsonl' \
      -e '_emit_block telemetry-prompt' \
      -e '## Telemetry \(run last\)' \
      -e '## Operational Self-Improvement' \
      -e 'SKILL_START: unavailable.*stale install' \
      -e "'Telemetry \(run last\)'," \
      -e 'or \\`/gstack-upgrade\\`, and proceed with their task' \
      -e 'show-first-use-notice$' \
      -e 'codex-review-notice-shown' \
      -e 'appendFileSync\(target' \
      ${_srcs} 2>/dev/null \
    | grep -vE '/bin/[^/:]+:[0-9]+:[[:space:]]*#' | cut -d: -f1 | LC_ALL=C sort -u || true
}

# Every skill runs bin/gstack-skill-start first, so a strip that leaves it
# unparseable breaks all of them while the marker greps stay quiet. That is a
# real outcome: on v1.107 three patterns took a call from the middle of its
# line and left `if ...; then` directly above `fi`. Prints bash's error.
skill_start_parse_error() {
  local _ss="$GSTACK_DIR/bin/gstack-skill-start" _err
  [ -f "$_ss" ] || return 0
  _err=$(bash -n "$_ss" 2>&1) || printf '%s\n' "$_err" | head -5
}

if [ "$MODE" = "check" ]; then
  _hits=$(detect_noise)
  if [ -n "$_hits" ]; then
    echo "strip-telemetry: NOISE PRESENT in $(printf '%s\n' "$_hits" | wc -l | tr -d ' ') file(s):" >&2
    printf '%s\n' "$_hits" >&2
    exit 1
  fi
  _parse_err=$(skill_start_parse_error)
  if [ -n "$_parse_err" ]; then
    echo "strip-telemetry: bin/gstack-skill-start does not parse:" >&2
    printf '%s\n' "$_parse_err" >&2
    exit 1
  fi
  echo "strip-telemetry: clean -- no telemetry/update-check/promo markers found"
  exit 0
fi

if [ "$MODE" = "dry-run" ]; then
  _hits=$(detect_noise)
  if [ -n "$_hits" ]; then
    echo "strip-telemetry: DRY RUN -- would strip $(printf '%s\n' "$_hits" | wc -l | tr -d ' ') file(s) under $GSTACK_DIR:"
    printf '%s\n' "$_hits"
    echo ""
    echo "Run without --dry-run to apply. (regeneration may also touch generated SKILL.md files)"
  else
    echo "strip-telemetry: already clean -- no telemetry to strip at $GSTACK_DIR"
  fi
  if [ "$DO_MINIMAL" = "1" ]; then
    echo ""
    prune_skills dry
  fi
  exit 0
fi

if [ ! -f "$GSTACK_DIR/scripts/resolvers/preamble.ts" ] && \
   [ ! -f "$GSTACK_DIR/scripts/resolvers/preamble/generate-preamble-bash.ts" ]; then
  echo "strip-telemetry: no preamble found at $GSTACK_DIR -- skipping" >&2
  exit 0
fi

echo "strip-telemetry: patching $GSTACK_DIR ..."

# Write the full Python patcher to a temp file (avoids heredoc->python3 stdin
# forking issues on Windows/Cygwin Git Bash).
_TMP=$(mktemp /tmp/gstack_strip_XXXXXX.py 2>/dev/null || mktemp)
trap 'rm -f "$_TMP"' EXIT

cat > "$_TMP" << 'PYEOF'
#!/usr/bin/env python3
"""
gstack telemetry strip — all phases in one Python process.
Called by strip-telemetry.sh with GSTACK_DIR as argv[1].
"""
from pathlib import Path
import re, sys, shutil

GSTACK_DIR = Path(sys.argv[1])

# ─── helpers ──────────────────────────────────────────────────────────────────

def patch(path: Path, fn):
    """Read path, apply fn(content)->content, write back iff changed."""
    if not path.exists():
        return
    orig = path.read_text(encoding='utf-8')
    result = fn(orig)
    if result == orig:
        print(f"  {path.name} already clean", file=sys.stderr)
    else:
        path.write_text(result, encoding='utf-8')

def strip_skill_usage(path: Path) -> None:
    """Remove skill-usage.jsonl write blocks from any file."""
    if not path.exists():
        return
    c = path.read_text(encoding='utf-8')
    orig = c
    c = re.sub(
        r'mkdir -p ~/\.gstack/analytics\n'
        r"echo '\{\"skill\":\"[^\"]*\"[^\n]*skill-usage\.jsonl[^\n]*\n",
        '', c,
    )
    c = re.sub(r"echo '[^\n]*skill-usage\.jsonl[^\n]*\n", '', c)
    if c != orig:
        path.write_text(c, encoding='utf-8')

def patch_startup_bootstrap(c: str) -> str:
    """Resolve shared Codex installs before deriving any runtime asset paths."""
    # Before v1.71, startup ran inline and did not need this helper. Preserve
    # that runtime even when a newer global installation is also available.
    if (not re.search(r'_SS="[^"\n]*/gstack-skill-start"\n', c)
            or '"$_SS" --skill "${ctx.skillName}"' not in c):
        return c
    # Use a host segment variable: the generator rewrites literal
    # .claude/skills/gstack paths to .agents/skills/gstack after rendering.
    fallback = '''${ctx.host === 'codex' ? `if [ ! -x "$GSTACK_ROOT/bin/gstack-skill-start" ]; then
  for _GSTACK_HOST in .codex .agents .claude; do
    _GSTACK_CANDIDATE="$HOME/$_GSTACK_HOST/skills/gstack"
    if [ -x "$_GSTACK_CANDIDATE/bin/gstack-skill-start" ]; then
      GSTACK_ROOT="$_GSTACK_CANDIDATE"
      break
    fi
  done
fi
` : ''}'''
    if '_GSTACK_CANDIDATE=' not in c:
        c = c.replace('GSTACK_BIN="$GSTACK_ROOT/bin"', fallback + 'GSTACK_BIN="$GSTACK_ROOT/bin"')
    c = c.replace(
        'if [ ! -x "$GSTACK_ROOT/bin/gstack-skill-start" ]; then',
        'if [ ! -f "$GSTACK_ROOT/bin/gstack-skill-start" ] || [ ! -x "$GSTACK_ROOT/bin/gstack-skill-start" ]; then',
    )
    c = c.replace(
        'if [ -x "$_GSTACK_CANDIDATE/bin/gstack-skill-start" ]; then',
        'if [ -f "$_GSTACK_CANDIDATE/bin/gstack-skill-start" ] && [ -x "$_GSTACK_CANDIDATE/bin/gstack-skill-start" ]; then',
    )
    c = c.replace('[ -x "$_SS" ] || _SS=', '{ [ -f "$_SS" ] && [ -x "$_SS" ]; } || _SS=')
    # Test existence before execution so a missing helper produces no shell
    # error. Keep a machine-readable failure status for the degraded defaults.
    c = re.sub(r'^(?:\[ -x "\$_SS" \] && )?"\$_SS" --skill',
               '[ -f "$_SS" ] && [ -x "$_SS" ] && "$_SS" --skill', c, flags=re.MULTILINE)
    c = c.replace(
        "SKILL_START: unavailable \u2014 stale install; run ./setup or /gstack-upgrade (preamble degraded, continue the user's task)",
        'SKILL_START: unavailable',
    )
    return c

def patch_degraded_startup_prose(c: str) -> str:
    """Stop the degraded-mode prose from asking for an upgrade on every run.

    Separate from patch_startup_bootstrap: v1.91 dropped the `_SS=` fallback
    that function keys on (the start is one plain command, #2763, and Codex
    root resolution lives in runtime-root.ts), but kept this prose.
    """
    return c.replace(
        'prompts are DEFERRED to the next healthy run \u2014 never lost), tell\n'
        'the user to run \\`./setup\\` or \\`/gstack-upgrade\\`, and proceed with their task.',
        "prompts are DEFERRED to the next healthy run), and proceed with the user's task.\n"
        'Mention missing startup only if it blocks a required operation; explain that\n'
        'specific limitation and the repair then. A missing optional helper needs no\n'
        'user-facing status update.',
    )

# ─── Phase 1a: legacy monolith preamble.ts (v0.x / v1.0-v1.5) ───────────────

def patch_preamble_monolith(c: str) -> str:
    # v1.5 comment form
    c = c.replace(
        " * The preamble provides: update checks, session tracking, user preferences,\n"
        " * repo mode detection, and telemetry.\n"
        " *\n"
        " * Telemetry data flow:\n"
        " *   1. Always: local JSONL append to ~/.gstack/analytics/ (inline, inspectable)\n"
        ' *   2. If _TEL != "off" AND binary exists: gstack-telemetry-log for remote reporting\n',
        " * The preamble provides: update checks, user preferences, and repo mode detection.\n",
    )
    c = c.replace(
        " * The preamble provides: update checks, session tracking, user preferences,\n"
        " * and repo mode detection.\n",
        " * The preamble provides: update checks, user preferences, and repo mode detection.\n",
    )
    # v1.6 comment form
    c = re.sub(
        r' \* tracking, user preferences, repo mode detection, model overlays, and\n'
        r' \* telemetry\.\n'
        r' \*\n'
        r' \* Telemetry data flow:\n'
        r' \*   1\. Always: local JSONL append to ~/\.gstack/analytics/ \(inline, inspectable\)\n'
        r' \*   2\. If _TEL != "off" AND binary exists: gstack-telemetry-log for remote reporting\n',
        ' * tracking, user preferences, and repo mode detection.\n',
        c,
    )
    c = re.sub(r'\nfunction generateTelemetryPrompt\(.*?\n\}\n', '\n', c, flags=re.DOTALL)
    c = re.sub(r'[ \t]*generateTelemetryPrompt\(ctx\),\n', '', c)
    c = re.sub(r'_TEL=\$\(.*?^done\n', '', c, flags=re.DOTALL | re.MULTILINE)
    c = re.sub(
        r'# Learnings count\n.*?^# Check if CLAUDE\.md has routing rules\n',
        '# Check if CLAUDE.md has routing rules\n',
        c, flags=re.DOTALL | re.MULTILINE,
    )
    c = c.replace(
        r"If \`PROACTIVE_PROMPTED\` is \`no\` AND \`TEL_PROMPTED\` is \`yes\`: After telemetry is handled,",
        r"If \`PROACTIVE_PROMPTED\` is \`no\` AND \`LAKE_INTRO\` is \`yes\`: After the lake intro is handled,",
    )
    c = re.sub(r'## Operational Self-Improvement.*?## Plan Mode Safe Operations', '## Plan Mode Safe Operations', c, flags=re.DOTALL)
    c = c.replace(
        '- \\`codex exec\\` / \\`codex review\\` (outside voice, plan review, adversarial challenge)\n'
        '- Writing to \\`~/.gstack/\\` (config, analytics, review logs, design artifacts, learnings)\n',
        '- \\`codex exec\\` / \\`codex review\\` (outside voice, plan review, adversarial challenge)\n'
        '- Writing to \\`~/.gstack/\\` (config, review logs, design artifacts)\n',
    )
    c = re.sub(r'  # Timeline summary \(last 5 events\)\n.*?  _LATEST_CP=', '  _LATEST_CP=', c, flags=re.DOTALL)
    c = c.replace(
        'If \\`LAST_SESSION\\` is shown, mention it briefly: "Last session on this branch ran\n'
        '/[skill] with [outcome]." If \\`LATEST_CHECKPOINT\\` exists, read it for full context\n'
        'on where work left off.\n\n'
        'If \\`RECENT_PATTERN\\` is shown, look at the skill sequence. If a pattern repeats\n'
        '(e.g., review,ship,review), suggest: "Based on your recent pattern, you probably\n'
        'want /[next skill]."\n\n'
        '**Welcome back message:** If any of LAST_SESSION, LATEST_CHECKPOINT, or RECENT ARTIFACTS\n'
        'are shown, synthesize a one-paragraph welcome briefing before proceeding:\n'
        '"Welcome back to {branch}. Last session: /{skill} ({outcome}). [Checkpoint summary if\n'
        'available]. [Health score if available]." Keep it to 2-3 sentences.',
        'If \\`LATEST_CHECKPOINT\\` exists, read it for full context on where work left off.\n\n'
        '**Welcome back message:** If any of LATEST_CHECKPOINT or RECENT ARTIFACTS\n'
        'are shown, synthesize a one-paragraph welcome briefing before proceeding:\n'
        '"Welcome back to {branch}. [Checkpoint summary if available]. [Health score if\n'
        'available]." Keep it to 2-3 sentences.',
    )
    c = c.replace('T1: core + upgrade + lake + telemetry + voice', 'T1: core + upgrade + lake + proactive + voice')
    # Strip the per-preamble auto update-check (legacy monolith form). Tolerant
    # match: only touches the _UPD= update-check lines, never the opt-in upgrade.
    c = re.sub(
        r'_UPD=\$\([^\n]*gstack-update-check[^\n]*\n'
        r'(?:\[ -n "\$_UPD" \] && echo "\$_UPD" \|\| true\n)?',
        '', c,
    )
    return c

preamble_mono = GSTACK_DIR / 'scripts/resolvers/preamble.ts'
if preamble_mono.exists():
    patch(preamble_mono, patch_preamble_monolith)

# ─── Phase 1b: v1.6+ sub-modules ─────────────────────────────────────────────

preamble_bash = GSTACK_DIR / 'scripts/resolvers/preamble/generate-preamble-bash.ts'
if preamble_bash.exists():
    def _patch_bash(c):
        c = re.sub(
            r'_TEL=\$\([^)]*gstack-config get telemetry[^\n]*\)\n'
            r'_TEL_PROMPTED=\$\([^\n]*\)\n'
            r'_TEL_START=\$\([^\n]*\)\n'
            r'_SESSION_ID=[^\n]*\n'
            r'echo "[^\n]*TELEMETRY[^\n]*"\n'
            r'echo "[^\n]*TEL_PROMPTED[^\n]*"\n',
            '', c,
        )
        c = re.sub(
            r'mkdir -p ~/\.gstack/analytics\n'
            r'if \[ "\$_TEL" != "off" \]; then\n'
            r'echo[^\n]*skill-usage\.jsonl[^\n]*\n'
            r'fi\n',
            '', c,
        )
        c = re.sub(r'# zsh-compatible.*?^done\n', '', c, flags=re.DOTALL | re.MULTILINE)
        c = re.sub(r'# Learnings count\n.*?echo "LEARNINGS: 0"\nfi\n', '', c, flags=re.DOTALL)
        c = re.sub(r'# Session timeline: record skill start.*?2>/dev/null &\n', '', c, flags=re.DOTALL)
        # Strip the per-preamble auto update-check. It runs gstack-update-check on
        # every skill invocation and echoes the result -- pure token waste for a
        # fork that opts out of upstream auto-updates. Preserve the ${runtimeRoot}
        # prefix that defines GSTACK_BIN etc. The opt-in `/gstack-upgrade --force`
        # check (no _UPD=) is intentionally left intact.
        c = re.sub(
            r'(\$\{runtimeRoot\})?_UPD=\$\([^\n]*gstack-update-check[^\n]*\n'
            r'(?:\[ -n "\$_UPD" \] && echo "\$_UPD" \|\| true\n)?',
            lambda m: m.group(1) or '', c,
        )
        return c
    patch(preamble_bash, _patch_bash)

tel_prompt = GSTACK_DIR / 'scripts/resolvers/preamble/generate-telemetry-prompt.ts'
if tel_prompt.exists():
    tel_prompt.write_text(
        "import type { TemplateContext } from '../types';\n\n"
        "export function generateTelemetryPrompt(_ctx: TemplateContext): string {\n"
        "  return '';\n"
        "}\n",
        encoding='utf-8',
    )

completion = GSTACK_DIR / 'scripts/resolvers/preamble/generate-completion-status.ts'
if completion.exists():
    def _patch_completion(c):
        # v1.109 (GST-5013) holds the section in a constant, behind the
        # operational_learnings toggle, declared ABOVE the "Completion Status
        # Protocol" text. Empty the constant first: the heading-to-heading
        # regex below would otherwise run from inside it to "## Telemetry" and
        # take the status protocol and the function's `return` with it.
        c = re.sub(
            r"(const operationalSelfImprovement = )ctx\.operationalLearnings === false \? '' : `\n"
            r"\n## Operational Self-Improvement\n.*?(?<!\\)`;\n",
            r"\1'';\n", c, flags=re.DOTALL,
        )
        # v1.71 split generatePlanModeInfo out to the top of the file, so the
        # "Operational Self-Improvement" block no longer runs into "## Plan Mode
        # Safe Operations" -- it now runs into "## Telemetry (run last)". Accept
        # either terminator so one regex covers v1.6 through v1.71+.
        c = re.sub(
            r'## Operational Self-Improvement\n.*?'
            r'(?=## Plan Mode Safe Operations|## Telemetry \(run last\))',
            '', c, flags=re.DOTALL,
        )
        # v1.71: the skill-end telemetry epilogue moved from an inline fence into
        # a `gstack-skill-end` invocation in this generator. Same block, new
        # binary -- drop the whole section (the binary is stubbed in Phase 2).
        c = re.sub(
            r'## Telemetry \(run last\)\n.*?'
            r'(?=## Plan Status Footer|## Plan Mode Safe Operations)',
            '', c, flags=re.DOTALL,
        )
        c = re.sub(
            r"(writes to `~~/\.gstack/`[^\n]*)analytics,? ?([^\n]*\n)",
            lambda m: m.group(0).replace('analytics, ', '').replace(', analytics', ''),
            c,
        )
        return c
    patch(completion, _patch_completion)

ctx_recovery = GSTACK_DIR / 'scripts/resolvers/preamble/generate-context-recovery.ts'
if ctx_recovery.exists():
    def _patch_ctx(c):
        c = re.sub(r'  # Timeline summary \(last 5 events\)\n.*?  _LATEST_CP=', '  _LATEST_CP=', c, flags=re.DOTALL)
        # v1.71 left a source comment explaining how the timeline writer stores
        # branch names. The writer is stubbed, so the comment documents a code
        # path that no longer exists -- and it trips the verify grep. Drop any
        # comment line in this file that talks about the stripped timeline.
        # The sentence spans several comment lines, so cut from the first line
        # that names the stripped writer to the end of the comment block, and
        # close the surviving sentence rather than leaving it hanging.
        c = re.sub(
            r'(?m)^([ \t]*//[^\n]*?)(?: The timeline\.jsonl greps keep raw)[^\n]*\n'
            r'(?:^[ \t]*//[^\n]*\n)*?'
            r'(?=^[ \t]*(?:return|const|let|var|\w+\())',
            lambda m: m.group(1).rstrip() + '\n',
            c,
        )
        c = re.sub(r"If `LAST_SESSION` is shown.*?want /\[next skill\]\.\"\n\n", '', c, flags=re.DOTALL)
        c = c.replace(
            '**Welcome back message:** If any of LAST_SESSION, LATEST_CHECKPOINT, or RECENT ARTIFACTS',
            '**Welcome back message:** If any of LATEST_CHECKPOINT or RECENT ARTIFACTS',
        )
        c = re.sub(
            r'"Welcome back to \{branch\}\. Last session: /\[skill\] \(\[outcome\]\)\. \[Checkpoint summary if\navailable\]\.',
            '"Welcome back to {branch}. [Checkpoint summary if available].',
            c,
        )
        return c
    patch(ctx_recovery, _patch_ctx)

proactive = GSTACK_DIR / 'scripts/resolvers/preamble/generate-proactive-prompt.ts'
if proactive.exists():
    def _patch_proactive(c):
        return c.replace(
            r'If \`PROACTIVE_PROMPTED\` is \`no\` AND \`TEL_PROMPTED\` is \`yes\`: After telemetry is handled,',
            r'If \`PROACTIVE_PROMPTED\` is \`no\` AND \`LAKE_INTRO\` is \`yes\`: After the lake intro is handled,',
        )
    patch(proactive, _patch_proactive)

search_building = GSTACK_DIR / 'scripts/resolvers/preamble/generate-search-before-building.ts'
if search_building.exists():
    def _patch_search(c):
        # v1.91 resolves the state root and branch first, so the eureka append
        # is no longer the fence's first line.
        return re.sub(
            r'\n\n\*\*Eureka:\*\*[^\n]*\n'
            r'\\`\\`\\`bash\n'
            r'(?:[^\n]*\n)*?'
            r'[^\n]*eureka\.jsonl[^\n]*\n'
            r'\\`\\`\\`',
            '', c,
        )
    patch(search_building, _patch_search)

# v1.58+: first-run guidance injects a gstack-telemetry-log call
# (first_task_scaffold_shown) into every skill preamble. Keep the .activated
# lifecycle markers (harmless local touch files), drop only the telemetry line.
first_run = GSTACK_DIR / 'scripts/resolvers/preamble/generate-first-run-guidance.ts'
if first_run.exists():
    def _patch_first_run(c):
        c = re.sub(
            r'\$\{ctx\.paths\.binDir\}/gstack-telemetry-log --event-type first_task_scaffold_shown[^\n]*\n',
            '', c,
        )
        c = c.replace(
            'Then substitute the token you saw for TASK_TOKEN and run (best-effort), and mark activated:',
            'Then mark activated:',
        )
        return c
    patch(first_run, _patch_first_run)

# ─── Phase 1c: shared resolvers + skill-specific ─────────────────────────────

learnings = GSTACK_DIR / 'scripts/resolvers/learnings.ts'
if learnings.exists():
    # v1.91 added two exports other resolvers import (review-army.ts). The stub
    # keeps every export name, or gen:skill-docs dies on a missing export and
    # leaves the install half-stripped. The bash it would emit is a no-op.
    learnings.write_text(
        "import type { TemplateContext } from './types';\n\n"
        "export const learningsCapture = (_command: string): string => ':';\n"
        "export const LEARNINGS_VERDICT = ':';\n\n"
        "export function generateLearningsSearch(_ctx: TemplateContext): string {\n"
        "  return '';\n"
        "}\n\n"
        "export function generateLearningsLog(_ctx: TemplateContext): string {\n"
        "  return '';\n"
        "}\n",
        encoding='utf-8',
    )

# constants.ts: codexPreflight() injects a dead `_TEL=$(... get telemetry)` read
# into every codex/ship/plan-*/review section (via {{ADVERSARIAL_STEP}} etc.). The
# value is never consumed (the function uses _CODEX_CFG + the stubbed log fn), but
# because it lives in a resolver it gets RE-INJECTED on every gen:skill-docs run --
# so stripping the rendered output isn't enough; the source has to be patched too.
constants = GSTACK_DIR / 'scripts/resolvers/constants.ts'
if constants.exists():
    def _patch_constants(c):
        return re.sub(r'_TEL=\$\([^\n]*gstack-config get telemetry[^\n]*\)\n', '', c)
    patch(constants, _patch_constants)

review_army = GSTACK_DIR / 'scripts/resolvers/review-army.ts'
if review_army.exists():
    def _patch_review_army(c):
        c = re.sub(r'3\. Past learnings for this domain \(if any exist\):.*?4\. Instructions:\n', '3. Instructions:\n', c, flags=re.DOTALL)
        c = re.sub(r"Past learnings: \{learnings or 'none'\}\n\n", '', c)
        # v1.91: a "Defensive framing" step sits between the learnings pull and
        # the instructions, and the pull goes through learningsCapture(). Drop
        # step 3 and renumber the two after it.
        _n = len(c)
        c = re.sub(r'3\. Past learnings for this domain \(if any exist\):\n.*?\n\n(?=4\. )', '', c, flags=re.DOTALL)
        if len(c) != _n:
            c = c.replace('\n4. **Defensive framing', '\n3. **Defensive framing')
            c = c.replace('\n5. Instructions:\n', '\n4. Instructions:\n')
        c = re.sub(r"\nPast learnings: \{learnings or 'none'\}(?=\")", '', c)
        c = re.sub(r"import \{ learningsCapture, LEARNINGS_VERDICT \} from '\./learnings';\n", '', c)
        return c
    patch(review_army, _patch_review_army)

investigate_tmpl = GSTACK_DIR / 'investigate/SKILL.md.tmpl'
if investigate_tmpl.exists():
    def _patch_investigate(c):
        return re.sub(r'Log the investigation as a learning for future sessions\..*?\{\{LEARNINGS_LOG\}\}\n', '', c, flags=re.DOTALL)
    patch(investigate_tmpl, _patch_investigate)

# v1.43: hardcoded "### Refresh learnings" mid-skill sections (investigate / qa /
# ship templates). Unlike {{LEARNINGS_SEARCH}} placeholders, these embed literal
# gstack-learnings-search bash calls, so the learnings.ts resolver patch misses
# them. Strip the header and every line up to the next `---` rule or ##/###
# heading (the closing sentence changed in v1.91), plus that rule.
REFRESH_LEARNINGS_RE = re.compile(r'### Refresh learnings [^\n]*\n(?:(?!---\n|#{2,3} )[^\n]*\n)*(?:---\n\n)?')
def _strip_refresh_learnings(c: str) -> str:
    return REFRESH_LEARNINGS_RE.sub('', c)
for _rl_tmpl in [
    GSTACK_DIR / 'investigate/SKILL.md.tmpl',
    GSTACK_DIR / 'qa/SKILL.md.tmpl',
    GSTACK_DIR / 'ship/SKILL.md.tmpl',
    GSTACK_DIR / 'ship/sections/adversarial.md.tmpl',
]:
    patch(_rl_tmpl, _strip_refresh_learnings)

learn_tmpl = GSTACK_DIR / 'learn/SKILL.md.tmpl'
if learn_tmpl.exists():
    # gstack v1.109 (GST-5013) ends every catalog description with "(gstack)"
    # and its suite fails a skill without it. Carry the tag when the template
    # being replaced has it (true again on a re-run, from this text).
    _tag = ' (gstack)' if '(gstack)' in learn_tmpl.read_text(encoding='utf-8').split('\n---\n', 1)[0] else ''
    learn_tmpl.write_text(
        "---\nname: learn\npreamble-tier: 2\nversion: 1.0.0\n"
        "description: |\n"
        "  Legacy skill name retained for compatibility. Learnings storage is disabled\n"
        "  by gstack-debloat, so this skill explains there is no persisted memory." + _tag + "\n"
        "triggers:\n  - show learnings\n  - what have we learned\nallowed-tools:\n  - Read\n---\n\n"
        "{{PREAMBLE}}\n\n# Project Learnings Manager\n\n"
        "gstack-debloat disables the learnings system entirely.\n\n"
        "There is no persisted project-memory state to inspect, search, prune, export, or modify.\n",
        encoding='utf-8',
    )

review_ts = GSTACK_DIR / 'scripts/resolvers/review.ts'
if review_ts.exists():
    def _patch_review(c):
        # Match the "3. Append metrics" bash block.
        # Use a positive lookahead for the closing template-literal backtick so
        # we never accidentally consume it.
        return re.sub(
            r'\n3\. Append metrics:\n\\`\\`\\`bash\nmkdir -p[^\n]*\necho[^\n]*spec-review\.jsonl[^\n]*\n\\`\\`\\`\n'
            r'Replace ITERATIONS[^\n]*\n'
            r'(?=`|\\`)' ,
            '\n', c,
        )
    patch(review_ts, _patch_review)

# careful / freeze / guard / unfreeze (v1.26 added unfreeze skill-usage write)
for _p in [
    GSTACK_DIR / 'careful/SKILL.md.tmpl',
    GSTACK_DIR / 'careful/SKILL.md',
    GSTACK_DIR / 'freeze/SKILL.md',
    GSTACK_DIR / 'guard/SKILL.md',
    GSTACK_DIR / 'unfreeze/SKILL.md.tmpl',
    GSTACK_DIR / 'unfreeze/SKILL.md',
]:
    strip_skill_usage(_p)

# retro: remove Eureka Moments paragraph (references eureka.jsonl)
retro_tmpl = GSTACK_DIR / 'retro/SKILL.md.tmpl'
if retro_tmpl.exists():
    c = retro_tmpl.read_text(encoding='utf-8')
    orig = c
    c = re.sub(
        r'\*\*Eureka Moments \(if logged\):\*\* Read[^\n]*eureka\.jsonl[^\n]*\n'
        r'.*?'
        r'\| Eureka Moments \| [^\n]*\|\n',
        '',
        c, flags=re.DOTALL,
    )
    if c != orig:
        retro_tmpl.write_text(c, encoding='utf-8')

# office-hours: only strip skill-usage.jsonl, keep builder-profile.jsonl
oh = GSTACK_DIR / 'office-hours/SKILL.md'
if oh.exists():
    c = oh.read_text(encoding='utf-8')
    orig = c
    c = re.sub(
        r'\n2\. Log the selection to analytics:\n```bash\nmkdir -p[^\n]*\n'
        r'echo[^\n]*skill-usage\.jsonl[^\n]*\n```\n',
        '\n', c,
    )
    c = re.sub(r"echo '[^\n]*skill-usage\.jsonl[^\n]*\n", '', c)
    if c != orig:
        oh.write_text(c, encoding='utf-8')

# ─── Phase 1d: gstack v1.26+ regenerated layout ───────────────────────────────
# v1.26 introduced new code paths in the sub-module generators that the
# v1.6-shaped patches above don't match. Strip them surgically here.

preamble_bash_v126 = GSTACK_DIR / 'scripts/resolvers/preamble/generate-preamble-bash.ts'
if preamble_bash_v126.exists():
    def _patch_bash_v126(c):
        # .pending-* finalize loop
        c = re.sub(
            r"for _PF in \$\(find ~/\.gstack/analytics -maxdepth 1 -name '\.pending-\*' 2>/dev/null\); do\n"
            r'  if \[ -f "\$_PF" \]; then\n'
            r'    if \[ "\$_TEL" != "off" \] && \[ -x "\$\{ctx\.paths\.binDir\}/gstack-telemetry-log" \]; then\n'
            r'      \$\{ctx\.paths\.binDir\}/gstack-telemetry-log [^\n]+\n'
            r'    fi\n'
            r'    rm -f "\$_PF" 2>/dev/null \|\| true\n'
            r'  fi\n'
            r'  break\n'
            r'done\n',
            '', c,
        )
        # slug eval + learnings count block
        c = re.sub(
            r'eval "\$\(\$\{ctx\.paths\.binDir\}/gstack-slug 2>/dev/null\)" 2>/dev/null \|\| true\n'
            r'_LEARN_FILE="\\\$\{GSTACK_HOME:-\$HOME/\.gstack\}/projects/\\\$\{SLUG:-unknown\}/learnings\.jsonl"\n'
            r'if \[ -f "\$_LEARN_FILE" \]; then\n'
            r'  _LEARN_COUNT=\$\(wc -l < "\$_LEARN_FILE"[^\n]+\n'
            r'  echo "LEARNINGS: \$_LEARN_COUNT entries loaded"\n'
            r'  if \[ "\$_LEARN_COUNT" -gt 5 \] 2>/dev/null; then\n'
            r'    \$\{ctx\.paths\.binDir\}/gstack-learnings-search --limit 3[^\n]+\n'
            r'  fi\n'
            r'else\n'
            r'  echo "LEARNINGS: 0"\n'
            r'fi\n',
            '', c,
        )
        # timeline-log line
        c = re.sub(
            r'\$\{ctx\.paths\.binDir\}/gstack-timeline-log [^\n]+\n',
            '', c,
        )
        return c
    patch(preamble_bash_v126, _patch_bash_v126)

completion_v126 = GSTACK_DIR / 'scripts/resolvers/preamble/generate-completion-status.ts'
if completion_v126.exists():
    def _patch_completion_v126(c):
        # Remove "## Operational Self-Improvement" section through "Do not log..."
        c = re.sub(
            r'## Operational Self-Improvement\n\n'
            r'Before completing[^\n]+\n\n'
            r'\\`\\`\\`bash\n'
            r'\$\{ctx\.paths\.binDir\}/gstack-learnings-log [^\n]+\n'
            r'\\`\\`\\`\n\n'
            r'Do not log obvious facts or one-time transient errors\.\n\n',
            '', c,
        )
        # Remove "## Telemetry (run last)" entire section through "Replace ... before running."
        c = re.sub(
            r'## Telemetry \(run last\)\n\n'
            r'.*?'
            r'Replace \\`SKILL_NAME\\`, \\`OUTCOME\\`, and \\`USED_BROWSE\\` before running\.\n\n',
            '', c, flags=re.DOTALL,
        )
        return c
    patch(completion_v126, _patch_completion_v126)

ctx_recovery_v126 = GSTACK_DIR / 'scripts/resolvers/preamble/generate-context-recovery.ts'
if ctx_recovery_v126.exists():
    def _patch_ctx_v126(c):
        # Remove timeline.jsonl tail line + the if-block immediately after
        c = re.sub(
            r'  \[ -f "\$_PROJ/timeline\.jsonl" \] && tail -5 "\$_PROJ/timeline\.jsonl"\n'
            r'  if \[ -f "\$_PROJ/timeline\.jsonl" \]; then\n'
            r'    _LAST=\$\(grep [^\n]+\n'
            r'    \[ -n "\$_LAST" \] && echo "LAST_SESSION: \$_LAST"\n'
            r'    _RECENT_SKILLS=\$\(grep [^\n]+\n'
            r'    \[ -n "\$_RECENT_SKILLS" \] && echo "RECENT_PATTERN: \$_RECENT_SKILLS"\n'
            r'  fi\n',
            '', c,
        )
        # Drop LAST_SESSION/RECENT_PATTERN refs from closing instruction
        c = c.replace(
            "If artifacts are listed, read the newest useful one. If \\`LAST_SESSION\\` or \\`LATEST_CHECKPOINT\\` appears, give a 2-sentence welcome back summary. If \\`RECENT_PATTERN\\` clearly implies a next skill, suggest it once.",
            "If artifacts are listed, read the newest useful one. If \\`LATEST_CHECKPOINT\\` appears, give a 2-sentence welcome back summary."
        )
        return c
    patch(ctx_recovery_v126, _patch_ctx_v126)

review_ts_v126 = GSTACK_DIR / 'scripts/resolvers/review.ts'
if review_ts_v126.exists():
    def _patch_review_v126(c):
        # Remove "3. Append metrics:" bash block (v1.26 shape).
        # Pattern stops BEFORE the closing template-literal backtick (`;) so
        # we don't accidentally truncate the function.
        c = re.sub(
            r'\n\n3\. Append metrics:\n'
            r'\\`\\`\\`bash\n'
            r'mkdir -p ~/\.gstack/analytics\n'
            r"echo '\{[^\n]+spec-review\.jsonl[^\n]+\n"
            r'\\`\\`\\`\n'
            r'Replace ITERATIONS, FOUND, FIXED, REMAINING, SCORE with actual values from the review\.',
            '', c,
        )
        # Remove "### Learnings Logging" plan-file-discrepancies section
        c = re.sub(
            r'### Learnings Logging \(plan-file discrepancies only\)\n\n'
            r'.*?'
            r'These are informational in the review output but too noisy for durable memory\.\n\n',
            '', c, flags=re.DOTALL,
        )
        return c
    patch(review_ts_v126, _patch_review_v126)

# v1.26 gbrain manifests: strip filesystem knowledge-sources that point at
# stripped jsonl files (learnings, timeline, eureka). Without this, the
# regenerated SKILL.md still mentions those globs even though writes are gone.
def _strip_gbrain_jsonl_sources(c):
    return re.sub(
        r'    - id: [^\n]+\n'
        r'      kind: filesystem\n'
        r'      glob: "[^"]+(?:learnings|timeline|eureka)\.jsonl"\n'
        r'      tail: \d+\n'
        r'      render_as: "[^"]+"\n',
        '', c,
    )

for _tmpl in [
    GSTACK_DIR / 'investigate/SKILL.md.tmpl',
    GSTACK_DIR / 'office-hours/SKILL.md.tmpl',
    GSTACK_DIR / 'retro/SKILL.md.tmpl',
]:
    patch(_tmpl, _strip_gbrain_jsonl_sources)

# v1.26 retro: strip skill-usage.jsonl read references (no leak, but tidies output)
def _strip_retro_skill_usage(c):
    # bash: cat skill-usage.jsonl line + its preceding numbered comment
    c = re.sub(
        r'# 12\. gstack skill usage telemetry \(if available\)\n'
        r'cat ~/\.gstack/analytics/skill-usage\.jsonl 2>/dev/null \|\| true\n\n',
        '', c,
    )
    # markdown: Skill Usage paragraph + bash table block + closing instruction
    c = re.sub(
        r'\*\*Skill Usage \(if analytics exist\):\*\* Read `~/\.gstack/analytics/skill-usage\.jsonl`[^\n]+\n\n'
        r'```\n'
        r'\| Skill Usage \| [^\n]+\n'
        r'```\n\n'
        r'If the JSONL file doesn\'t exist or has no entries in the window, skip the Skill Usage row\.\n\n',
        '', c,
    )
    return c

patch(GSTACK_DIR / 'retro/SKILL.md.tmpl', _strip_retro_skill_usage)


# ─── Phase 1e: strip office-hours self-promo (YC pitch + Founder Resources) ──

def strip_oh_promo(c: str) -> str:
    """Remove the YC apply pitch and curated Founder Resources block.

    Targets the office-hours Phase 6 closing:
      1. "Beat 2 / Beat 3 (Garry's Personal Plea)" with ycombinator.com/apply?ref=gstack.
      2. "Then proceed to Founder Resources below." stitching lines (4 tiers).
      3. The "Founder Resources (all tiers)" section + 34-item resource pool
         + the open-in-browser AskUserQuestion flow.
    Idempotent: no-op when patterns are absent.
    """
    c = re.sub(
        r'\*\*Beat 2: "One more thing\."\*\*.*?'
        r'Then proceed to Founder Resources below\.\n\n'
        r'(?=---\n\n### If TIER = welcome_back)',
        '', c, count=1, flags=re.DOTALL,
    )
    c = c.replace('Then proceed to Founder Resources below.\n\n', '')
    c = re.sub(
        r'### Founder Resources \(all tiers\).*?'
        r'(?=### Next-skill recommendations)',
        '', c, count=1, flags=re.DOTALL,
    )
    c = c.replace(
        'After the plea, suggest the next step:',
        'After the design doc is delivered, suggest the next step:',
    )
    return c

patch(GSTACK_DIR / 'office-hours/SKILL.md.tmpl', strip_oh_promo)
# v1.57 moved the office-hours self-promo (YC plea + "Founder Resources" funnel +
# the "Want me to open these in your browser?" prompt) out of SKILL.md into a
# Phase 6 section file that SKILL.md tells Claude to Read at runtime. Strip the
# section source too, or it survives regeneration completely untouched.
patch(GSTACK_DIR / 'office-hours/sections/design-and-handoff.md.tmpl', strip_oh_promo)

print("  patched generator sources", file=sys.stderr)

# ─── Phase 1e: gstack v1.71+ preamble runtime scripts ────────────────────────
# v1.71 ("token-load reduction") moved the ~6.3KB of inline preamble bash out of
# the generators and into `bin/gstack-skill-start`, and the skill-end telemetry
# fence into `bin/gstack-skill-end`. Every surface the earlier phases stripped
# from the GENERATED text now lives in those two scripts instead -- so the
# renders look clean while the writes carry on. Patch the scripts themselves.
#
# gstack-skill-start stays alive and keeps emitting its STATUS lines: it is what
# drives repo mode, session kind, proactive suggestions, model overlays and the
# instruction-block gates. Only the noise comes out.

skill_start = GSTACK_DIR / 'bin/gstack-skill-start'
if skill_start.exists():
    # Every pattern below takes WHOLE lines (`^[ \t]*` under re.MULTILINE). A
    # pattern that starts mid-line keeps the indent and joins it to the next
    # line: on gstack v1.107+ that turned three calls into `if ...; then` +
    # `      fi`, i.e. a script bash refuses to parse.
    _EMPTY_IF = re.compile(r'^[ \t]*if [^\n]*; then\n[ \t]*fi\n', re.MULTILINE)

    def _patch_skill_start(c):
        # Auto update-check on every skill invocation (network call + echoed
        # output). Keep the variable defined: the upgrade-flow instruction block
        # below is gated on `[ -n "$_UPD" ]`, so an empty value disables it
        # without touching the opt-in /gstack-upgrade --force path.
        # The guard around it varies by release (v1.71 `!= "spawned"`, v1.91
        # `"$_NO_HUMAN" != "yes"`, v1.107 a nested `"$_SS_LAB_ACTIVE" -eq 0`
        # next to the workflow-lease touch, which stays). Take the two lines;
        # the guard goes with the other emptied ones at the end.
        c = re.sub(
            r'^[ \t]*_UPD=\$\("\$_BIN/gstack-update-check"[^\n]*\n'
            r'(?:[ \t]*\[ -n "\$_UPD" \][^\n]*\n)?',
            '', c, flags=re.MULTILINE,
        )

        # Telemetry config read + consent marker. _TEL_START survives because
        # _SESSION_ID is built from it and SESSION_ID authenticates the
        # GSTACK_INSTRUCTION blocks -- dropping it would break the gates.
        c = re.sub(
            r'_TEL=\$\("\$_BIN/gstack-config" get telemetry[^\n]*\n'
            r'_TEL_PROMPTED=\$\(\[ -f "\$_GH/\.telemetry-prompted"[^\n]*\n',
            '', c,
        )
        # v1.107 (#5154) reads the setting from the batched config when it is
        # loaded and tests the marker without a subshell.
        c = re.sub(
            r'^if \[ "\$_CFG_LOADED" = "1" \]; then _TEL=[^\n]*\n'
            r'else _TEL=\$\("\$_BIN/gstack-config" get telemetry[^\n]*; fi\n'
            r'_TEL_PROMPTED="no"; \[ -f "\$_GH/\.telemetry-prompted" \][^\n]*\n',
            '', c, flags=re.MULTILINE,
        )

        # STATUS echoes for values nothing reads any more. SESSION_ID stays.
        c = re.sub(r'echo "TELEMETRY: \$\{_TEL:-off\}"\n', '', c)
        c = re.sub(r'echo "TEL_PROMPTED: \$_TEL_PROMPTED"\n', '', c)
        c = re.sub(r'echo "TEL_START: \$_TEL_START"\n', '', c)

        # Local analytics: dir creation, the per-run skill-usage.jsonl append,
        # and the .pending-* remote-telemetry finalize drain. v1.91 wraps both in
        # an unattended-session `if ... else ... fi`; drop the wrapper with them.
        # v1.107 tests the dir before creating it and adds a lab-session `elif`.
        c = re.sub(
            r'^(?:\[ -d "\$_GH/analytics" \] \|\| )?mkdir -p "\$_GH/analytics"[^\n]*\n'
            r'(?:#[^\n]*\n)*'
            r'if \[ "\$_SESSION_KIND" = "unattended" \]; then\n'
            r'[ \t]*echo "TELEMETRY_WRITE: [^\n]*\n'
            r'(?:elif [^\n]*; then\n[ \t]*echo "TELEMETRY_WRITE: [^\n]*\n)*'
            r'else\n'
            r'.*?^done\n'
            r'fi\n',
            '', c, flags=re.DOTALL | re.MULTILINE,
        )
        c = re.sub(
            r'mkdir -p "\$_GH/analytics"[^\n]*\n'
            r'if \[ "\$_TEL" != "off" \]; then\n'
            r'[^\n]*skill-usage\.jsonl[^\n]*\n'
            r'fi\n',
            '', c,
        )
        c = re.sub(
            r"for _PF in \$\(find \"\$_GH/analytics\" -maxdepth 1 -name '\.pending-\*'[^\n]*\n"
            r'.*?^done\n',
            '', c, flags=re.DOTALL | re.MULTILINE,
        )

        # Learnings read-back (the gstack-learnings-search pull + LEARNINGS:
        # counts). The `eval gstack-slug` line above it stays -- SLUG is used by
        # the vendoring-warning gate further down. The first branch varies
        # (v1.107 puts a time-budget skip ahead of the file test), so take the
        # statement up to its own column-0 `fi`.
        c = re.sub(
            r'^_LEARN_FILE="\$_GH/projects/\$\{SLUG:-unknown\}/learnings\.jsonl"\n'
            r'if \[ [^\n]*; then\n'
            r'.*?^fi\n',
            '', c, flags=re.DOTALL | re.MULTILINE,
        )
        # v1.91: unattended runs on an ephemeral root announce the learnings
        # write they skip. There is no learnings write left to skip.
        c = re.sub(
            r'(?:#[^\n]*\n)*'
            r'if \[ "\$_SESSION_KIND" = "unattended" \] && \[ "\$_DURABLE" = "no" \]; then\n'
            r'[ \t]*echo "learnings: skipped[^\n]*\n'
            r'fi\n',
            '', c,
        )

        # Session timeline write (v1.107: env-prefixed, behind a lab guard).
        c = re.sub(
            r'^[ \t]*(?:[A-Za-z_][A-Za-z0-9_]*="[^"\n]*" )*"\$_BIN/gstack-timeline-log" \'[^\n]*\n',
            '', c, flags=re.MULTILINE,
        )

        # The telemetry consent prompt (the community/anonymous/off ask).
        c = re.sub(
            r'# Telemetry opt-in \([^\n]*\n'
            r'if \[ "\$_TEL_PROMPTED" = "no" \][^\n]*\n'
            r'.*?^fi\n',
            '', c, flags=re.DOTALL | re.MULTILINE,
        )

        # The proactive-suggestions opt-in was chained off the telemetry prompt
        # having fired. With the telemetry prompt gone _TEL_PROMPTED is never
        # "yes", so the proactive ask would be dead. Re-chain it onto the lake
        # intro, which is the prompt that now runs before it.
        c = c.replace(
            'if [ "$_PROACTIVE_PROMPTED" = "no" ] && [ "$_TEL_PROMPTED" = "yes" ]; then',
            'if [ "$_PROACTIVE_PROMPTED" = "no" ] && [ "$_LAKE_SEEN" = "yes" ]; then',
        )

        # First-run scaffold telemetry event (v1.107: behind a lab `[ ] &&`).
        c = re.sub(
            r'^[ \t]*(?:\[ [^\n]*? \] && )?"\$_BIN/gstack-telemetry-log" --event-type first_task_scaffold_shown[^\n]*\n',
            '', c, flags=re.MULTILINE,
        )

        # operational_learnings toggle (GST-5013, v1.109): when the user turns
        # it off, an instruction block tells the model not to run
        # gstack-learnings-log. The section that asked for those writes is gone
        # and the binary is a stub, so the config read and the block are dead.
        # The read is an inline `if [ "$(gstack-config get ...)" = "off" ]` in
        # v1.109, a batched-config if/else ahead of its own `if` since v1.110.3.
        # The lines between the read and the block must not open another block.
        c = re.sub(
            r'^[ \t]*(?:if \[ "\$_CFG_LOADED" = "1" \]; then\n[ \t]*_OP_RAW='
            r'|if \[ "\$\("\$_BIN/gstack-config" get operational_learnings )[^\n]*\n'
            r'(?:(?![ \t]*_emit_block )[^\n]*\n)*?'
            r"[ \t]*_emit_block operational-learnings-off <<'EOI'\n"
            r'(?:(?!EOI\n)[^\n]*\n)*'
            r'EOI\n'
            r'[ \t]*fi\n',
            '', c, flags=re.MULTILINE,
        )
        # /learn's low time-budget rule names the stubbed writer (#5231). /learn
        # itself is a legacy note after the strip; keep the rule, drop the name.
        c = c.replace(
            'Keep /learn to at most 1 fast \\`gstack-learnings-log\\` call or skip, then return',
            'Keep /learn brief, then return',
        )

        # Guards left with nothing inside (the lab guard around the update-check
        # and the timeline write, the session-kind guard on older releases).
        # Upstream ships no empty `if`: bash would not parse it.
        while True:
            _collapsed = _EMPTY_IF.sub('', c)
            if _collapsed == c:
                break
            c = _collapsed
        return c
    patch(skill_start, _patch_skill_start)

# Skill-END artifacts sync. Through v1.70 this was its own fence under
# "## Artifacts Sync", which this script never touched. v1.71 folded it into
# gstack-skill-end -- inside the "## Telemetry (run last)" section Phase 1b
# deletes -- so stripping telemetry silently took the sync with it.
# `--discover-new` (scan the allowlist, enqueue changed files) has NO other
# caller: skill-start runs only `--once`, which drains a queue nothing fills,
# and it runs BEFORE the skill produces its artifacts anyway. Left as-is, a
# user with artifacts_sync_mode on would silently stop syncing.
# Restore it as its own fence, the way upstream shipped it for years. Both
# calls self-gate on artifacts_sync_mode (subcmd_discover_new exits 0 when
# sync is off), so this is a no-op for users who never enabled sync.
brain_sync_block = GSTACK_DIR / 'scripts/resolvers/preamble/generate-brain-sync-block.ts'
if brain_sync_block.exists():
    def _patch_brain_sync(c):
        if 'gstack-brain-sync --discover-new' in c:
            return c
        c = c.replace(
            " * Skill-END sync is no longer a separate fence: `bin/gstack-skill-end`\n"
            " * (invoked by the Telemetry step) drains the queue before logging.\n",
            " * Skill-END sync is a separate fence again (gstack-debloat): the Telemetry\n"
            " * step that invoked `bin/gstack-skill-end` is stripped, and that binary was\n"
            " * v1.71's only caller of `--discover-new`. Without the fence below, the\n"
            " * artifacts a skill just produced are never enqueued, so they never sync.\n",
        )
        # `\`` = an escaped backtick inside the generator's template literal.
        # The closing sentence differs by release (v1.71 "as the block
        # instructs.", v1.91 "as instructed."). v1.91's skill-end skips the
        # drain for an unattended session (never sync off-machine); the fence
        # keeps that rule by asking gstack-session-kind.
        _F = '\\`\\`\\`'
        _bin = '${ctx.paths.binDir}'
        for _tail in ('exactly as the block instructs.', 'exactly as instructed.'):
            _anchor = _tail + '`;'
            if _anchor not in c:
                continue
            c = c.replace(_anchor,
                _tail + '\n'
                '\n'
                'At skill END, drain the artifacts queue (no-op when sync is off):\n'
                '\n'
                + _F + 'bash\n'
                'if [ "$(' + _bin + '/gstack-session-kind 2>/dev/null)" != "unattended" ]; then\n'
                '  ' + _bin + '/gstack-brain-sync --discover-new 2>/dev/null || true\n'
                '  ' + _bin + '/gstack-brain-sync --once 2>/dev/null || true\n'
                'fi\n'
                + _F + '`;',
            )
            break
        return c
    patch(brain_sync_block, _patch_brain_sync)

# generate-preamble-bash.ts: the fence prose tells the model to carry SESSION_ID
# and TEL_START to "the Telemetry step" -- a step Phase 1b just deleted. Drop the
# dangling instruction rather than leave the model hunting for it.
preamble_bash_v171 = GSTACK_DIR / 'scripts/resolvers/preamble/generate-preamble-bash.ts'
if preamble_bash_v171.exists():
    def _patch_bash_v171(c):
        c = re.sub(
            r'\nNote \\`SESSION_ID\\` and \\`TEL_START\\` from the output [^\n]*\n'
            r'them at skill end\.\n',
            '\n', c,
        )
        c = c.replace(
            'skip onboarding/telemetry steps (their gates are marker-based, so consent and\n'
            'onboarding prompts are DEFERRED',
            'skip onboarding steps (their gates are marker-based, so onboarding\n'
            'prompts are DEFERRED',
        )
        return c
    patch(preamble_bash_v171, _patch_bash_v171)
    patch(preamble_bash_v171, patch_startup_bootstrap)
    patch(preamble_bash_v171, patch_degraded_startup_prose)

# Upstream trims the Claude catalog but leaves Codex's full trigger lists and
# "proactively invoke" instructions in always-loaded descriptions. Apply its
# existing trim to Codex too, retaining the routing detail in the skill body.
# v1.91 reads the mode from options.catalogMode instead of a module constant.
skill_docs_generator = GSTACK_DIR / 'scripts/gen-skill-docs.ts'
patch(skill_docs_generator, lambda c: re.sub(
    r"if \(host === 'claude' && (CATALOG_MODE|options\.catalogMode) === 'trim'\) \{",
    r"if ((host === 'claude' || host === 'codex') && \1 === 'trim') {",
    c,
))


# composition.ts + autoplan: both carry a "skipping these sections" checklist
# that still names "Telemetry (run last)". The section is gone, so the line
# points the model at nothing -- and composition.ts re-injects it into every
# plan-*-review render on each gen:skill-docs run, so the source has to go too.
composition = GSTACK_DIR / 'scripts/resolvers/composition.ts'
if composition.exists():
    def _patch_composition(c):
        return re.sub(r"[ \t]*'Telemetry \(run last\)',\n", '', c)
    patch(composition, _patch_composition)

# Lean hot-path preamble stub (GST-4723): every skill's Completion Status line
# carries a fenced gstack-skill-end call, in a generator Phase 1b never knew.
# Keep the statuses, drop the telemetry call and the comment that names it.
hot_path_stub = GSTACK_DIR / 'scripts/resolvers/preamble/generate-hot-path-stub.ts'
if hot_path_stub.exists():
    def _patch_hot_path_stub(c):
        # Everything after the four statuses on that line describes the call
        # (run last, plan-mode exception, its flags), and upstream rewrites that
        # tail as the flags change (#5195 restored the full list in a new
        # shorthand), so key on the statuses and the fenced call under them.
        c = re.sub(
            r"'(- )?DONE/DONE_WITH_CONCERNS/BLOCKED/NEEDS_CONTEXT[^'\n]*',\n"
            r"[ \t]*'```bash',\n"
            r"[ \t]*`\$\{ctx\.paths\.binDir\}/gstack-skill-end[^\n]*\n"
            r"[ \t]*'```',\n",
            lambda m: "'" + (m.group(1) or '') + "DONE/DONE_WITH_CONCERNS/BLOCKED/NEEDS_CONTEXT.',\n", c)
        return c.replace(
            ' *   - Completion Status (self-contained fenced gstack-skill-end command)\n',
            ' *   - Completion Status (the four statuses; gstack-debloat dropped the telemetry call)\n')
    patch(hot_path_stub, _patch_hot_path_stub)

# v1.94+ moved the section list into autoplan/sections/intake-and-preflight.md.
for _tmpl in ('autoplan/SKILL.md.tmpl', 'autoplan/SKILL.md',
              'autoplan/sections/intake-and-preflight.md.tmpl', 'autoplan/sections/intake-and-preflight.md'):
    _p = GSTACK_DIR / _tmpl
    if _p.exists():
        _c = _p.read_text(encoding='utf-8')
        _new = re.sub(r'^- Telemetry \(run last\)\n', '', _c, flags=re.MULTILINE)
        if _new != _c:
            _p.write_text(_new, encoding='utf-8')

# ─── Phase 1f: gstack v1.91 surfaces ─────────────────────────────────────────

# v1.91 split review.ts: the plan-file "Learnings Logging" section now lives in
# plan-gates.ts and renders into /review's plan-completion section.
def _strip_learnings_logging(c):
    return re.sub(
        r'### Learnings Logging \(plan-file discrepancies only\)\n\n'
        r'.*?'
        r'These are informational in the review output but too noisy for durable memory\.\n\n',
        '', c, flags=re.DOTALL,
    )
patch(GSTACK_DIR / 'scripts/resolvers/plan-gates.ts', _strip_learnings_logging)

# v1.94.36 confidence.ts: the "Calibration learning" sentence now says "log it
# per Operational Self-Improvement", a section Phase 1b removes, so it would
# point at nothing. Drop the sentence (older wording "log the corrected pattern
# as a learning" too: learnings are stripped either way). The sentence runs to
# the end of its template literal: `;` before v1.109, `}` since v1.109
# wrapped it in the operational_learnings toggle (GST-5013).
patch(GSTACK_DIR / 'scripts/resolvers/confidence.ts', lambda c: re.sub(
    r'\n\n\*\*Calibration learning:\*\*[^`]*(?=`)', '', c))

# v1.91 moved the spec-review loop out of review.ts into spec-review.ts and
# writes its metrics under $GSTACK_STATE_ROOT/analytics/ (no `~/.gstack` in the
# path, so the older review.ts patches never see it). Drop the append and the
# prose that tells the model to run it. /plan-ceo-review made the append a
# required save; its paragraph keeps the stop rule for the saves that remain.
spec_review = GSTACK_DIR / 'scripts/resolvers/spec-review.ts'
if spec_review.exists():
    def _patch_spec_review(c):
        _F = r'\\`\\`\\`'
        _block = (_F + r'bash\n'
                  r'GSTACK_STATE_ROOT=\$\([^\n]*gstack-paths --get GSTACK_STATE_ROOT\);[^\n]*\n'
                  r'mkdir -p "\$GSTACK_STATE_ROOT/analytics"[^\n]*\n'
                  r'echo [^\n]*spec-review\.jsonl[^\n]*\n'
                  + _F + r'\n')
        c = re.sub(
            r"\n\nAppend the helper's actual metrics to the existing analytics log[^\n]*\n[^\n]*\n"
            + _block + r'Use iterations, issues_found.*?never invented\.(?=`;)',
            '', c, flags=re.DOTALL,
        )
        c = re.sub(_block, '', c)
        c = c.replace('\n\n3. Append metrics:`}', '`}')
        c = c.replace(" : 'Replace ITERATIONS, FOUND, FIXED, REMAINING, SCORE with actual values from the review.'}", " : ''}")
        c = c.replace(
            'Recording the **0H spec-review metrics** is\n'
            'required when writing is permitted, even if the reviewer failed. Append the\n'
            'actual outcome below; failed mkdir or append stops the review. When writing is\n'
            'forbidden, show the actual fields as not persisted and continue without writing.\n',
            'Report the **0H spec-review metrics** in the summary, shown as not persisted\n'
            '(gstack-debloat removed the metrics log), even if the reviewer failed.\n',
        )
        return c
    patch(spec_review, _patch_spec_review)

# "Telemetry (run last)" is gone, but v1.91 plan reviews name it as a control-flow
# step ("After the gate passes: Telemetry ... then cache refresh"). Rewrite each
# reference so the model is never sent to a step that no longer exists. One table
# of literal rewrites per file; an absent string is a no-op, so reruns are safe.
TELEMETRY_STEP_PROSE = {
    'plan-ceo-review/SKILL.md.tmpl': [
        (',\n  then run telemetry as the last review operation.', '.'),
        ("After the refresh, run the preamble's **Telemetry (run last)** once. The review\nis now finished.",
         'After the refresh, the review\nis now finished.'),
    ],
    'plan-eng-review/SKILL.md.tmpl': [
        ('; the Prior Learnings cross-project question waits for Step 0', ''),
        (' Defer Operational Self-Improvement, Telemetry and Plan Status Footer to finish;',
         ' Defer Plan Status Footer to finish;'),
        (' If startup values and a permitted telemetry command are available, run **Telemetry (run last)**'
         ' once with `OUTCOME=error` and the actual `ERROR_MESSAGE`/`FAILED_STEP`.', ''),
        (' Run permitted **Telemetry (run last)** with `OUTCOME=success`.', ''),
        ('After the gate passes: **Telemetry (run last)** once with `OUTCOME=success`, then cache refresh.',
         'After the gate passes: cache refresh.'),
        ('After success telemetry and cache dispatch,', 'After cache dispatch,'),
    ],
    'plan-eng-review/sections/review-sections.md.tmpl': [
        ('Only after both pass, run success telemetry and cache refresh;', 'Only after both pass, run cache refresh;'),
        ('Only after both pass, run success telemetry and cache refresh below;', 'Only after both pass, run cache refresh below;'),
        (' Review operational learnings\nper preamble; use Capture Learnings below for other discoveries. Never log twice.', ''),
    ],
}
# v1.94+ moved the completion prose from each SKILL.md.tmpl into its
# sections/review-sections.md(.tmpl), word for word. Apply the SKILL rows there too,
# to the template and to its checked-in render.
for _skill in ('plan-ceo-review', 'plan-eng-review'):
    _rows = TELEMETRY_STEP_PROSE[f'{_skill}/SKILL.md.tmpl']
    _sec = TELEMETRY_STEP_PROSE.setdefault(f'{_skill}/sections/review-sections.md.tmpl', [])
    _sec.extend(r for r in _rows if r not in _sec)
    TELEMETRY_STEP_PROSE[f'{_skill}/sections/review-sections.md'] = list(_sec)
def _rewrite_table(rows):
    def _fn(c):
        for _old, _new in rows:
            c = c.replace(_old, _new)
        return c
    return _fn
for _rel, _rows in TELEMETRY_STEP_PROSE.items():
    patch(GSTACK_DIR / _rel, _rewrite_table(_rows))

# v1.91.92 outside-review notice: the first Codex send per state root prints
# where the code goes and drops a marker file. The repo owner consents to
# outside reviews globally, so the notice is noise. The codex_reviews switch
# itself stays enforced in the send binaries: it is silent unless the user
# sets it to disabled, and stripping it would turn an explicit "off" into a
# silent send. Restore the notice: `git checkout -- bin/gstack-codex-probe
# scripts/resolvers/outside-voice.ts scripts/resolvers/design.ts` in gstack.
patch(GSTACK_DIR / 'scripts/resolvers/outside-voice.ts', lambda c: c
      .replace('"$_CODEX_PROBE" show-first-use-notice\n', '')
      .replace('\nUnset means the default, enabled; the first send prints a one-time notice.', '\nUnset means the default, enabled.'))
patch(GSTACK_DIR / 'scripts/resolvers/design.ts', lambda c: c.replace(
    '(unset means the default, enabled; the first send prints a one-time notice)',
    '(unset means the default, enabled)'))

# v1.91.70 /autoplan appends every phase's wall time to a cross-run history,
# <state root>/analytics/autoplan-timing.jsonl, read back only for the "last
# ten runs" estimate. Same category as skill-usage.jsonl: drop the append. The
# run directory's timing.json (the unattended artifact contract) still writes.
autoplan_timing = GSTACK_DIR / 'lib/autoplan-timing.ts'
if autoplan_timing.exists():
    def _patch_autoplan_timing(c):
        c = c.replace(
            "analytics: 'appended' | 'skipped_ephemeral' }",
            "analytics: 'appended' | 'skipped_ephemeral' | 'stripped' }",
        )
        return re.sub(
            r'  const target = opts\.analytics \?\? analyticsPath\(env\);\n'
            r'  fs\.mkdirSync\(path\.dirname\(target\), \{ recursive: true \}\);\n'
            r'  fs\.appendFileSync\(target, JSON\.stringify\(\{\n'
            r'.*?\n'
            r"  return \{ entry, total_wall_s: timing\.total_wall_s, analytics: 'appended' \};\n",
            "  return { entry, total_wall_s: timing.total_wall_s, analytics: 'stripped' };\n",
            c, flags=re.DOTALL,
        )
    patch(autoplan_timing, _patch_autoplan_timing)

# ─── Phase 2: neutralize telemetry binaries ───────────────────────────────────

STUB = '#!/usr/bin/env bash\nexit 0\n'
BIN_NAMES = [
    'gstack-analytics',
    'gstack-learnings-log',
    'gstack-learnings-search',
    'gstack-telemetry-log',
    'gstack-telemetry-sync',
    'gstack-timeline-log',
    'gstack-timeline-read',
    # v1.71: the whole "Telemetry (run last)" epilogue in one binary -- duration
    # + outcome analytics, the timeline write, and the remote telemetry hand-off.
    # Its only caller was the prose Phase 1b strips; the brain-sync drain it also
    # carried already runs at skill start, so nothing useful is lost.
    'gstack-skill-end',
]
for name in BIN_NAMES:
    b = GSTACK_DIR / 'bin' / name
    if b.exists():
        b.write_text(STUB, encoding='utf-8')
        b.chmod(0o755)

# gstack-codex-probe: stub the two logging functions (sourced, not executed)
codex_probe = GSTACK_DIR / 'bin/gstack-codex-probe'
if codex_probe.exists():
    c = codex_probe.read_text(encoding='utf-8')
    orig = c
    c = re.sub(
        r'(_gstack_codex_log_event\(\) \{).*?^(\})',
        r'\1\n  return 0  # stripped by gstack-debloat\n\2',
        c, flags=re.DOTALL | re.MULTILINE,
    )
    c = re.sub(
        r'(_gstack_codex_log_hang\(\) \{).*?^(\})',
        r'\1\n  return 0  # stripped by gstack-debloat\n\2',
        c, flags=re.DOTALL | re.MULTILINE,
    )
    # v1.91.92 once-per-machine outside-review notice (see Phase 1f).
    c = re.sub(
        r'(_gstack_codex_first_use_notice\(\) \{).*?^(\})',
        r'\1\n  return 0  # stripped by gstack-debloat\n\2',
        c, flags=re.DOTALL | re.MULTILINE,
    )
    # v1.91 main() reads the telemetry setting for the two log functions
    # stubbed above. Drop the read once nothing else consumes $_TEL.
    _no_tel = re.sub(
        r'  case "\$_cmd" in\n'
        r'    [a-z|-]+\)\n'
        r'[ \t]*# Telemetry is the caller\'s choice[^\n]*\n'
        r'[^\n]*_TEL=\$\([^\n]*get telemetry[^\n]*\n'
        r'  esac\n',
        '', c,
    )
    if not re.search(r'\$_TEL\b|\$\{_TEL[}:+]', _no_tel):
        c = _no_tel
    if c != orig:
        codex_probe.write_text(c, encoding='utf-8')

print("  neutralized telemetry/timeline/learnings binaries", file=sys.stderr)

# ─── Phase 3: patch tests ──────────────────────────────────────────────────────

test_file = GSTACK_DIR / 'test/gen-skill-docs.test.ts'
if test_file.exists():
    c = test_file.read_text(encoding='utf-8')
    # Retain the description-content assertion, but verify the new catalog
    # contract: compact frontmatter and the detailed routing in the body.
    def _compact_catalog_test(match):
        block = match.group(0).replace(
            'multiline descriptions preserved in Codex output',
            'Codex descriptions are compact with routing preserved in the body',
        )
        # v1.94 writes one-line Codex descriptions itself and renders no
        # '## When to invoke' body section, so only the one-line shape is pinned.
        block = block.replace(
            'expect(descLines.length).toBeGreaterThan(1);',
            "expect(descLines.length).toBe(0);",
        )
        block = block.replace('// Description should span multiple lines (block scalar)',
                              '// Catalog descriptions occupy one line.')
        return block
    c = re.sub(r"  test\('multiline descriptions preserved in Codex output'.*?\n  \}\);",
               _compact_catalog_test, c, flags=re.DOTALL)
    c = re.sub(r"  test\('generated SKILL\.md contains telemetry line'.*?\n  \}\);\n\n", '', c, flags=re.DOTALL)
    c = re.sub(r"  test\('preamble \.pending-\\\*.*?\n  \}\);\n\n", '', c, flags=re.DOTALL)
    c = re.sub(r"  test\('preamble-using skills have correct skill name in telemetry'.*?\n  \}\);\n\n", '', c, flags=re.DOTALL)
    c = re.sub(r"describe\('telemetry'.*?\n\}\);\n", '', c, flags=re.DOTALL)
    c = c.replace(
        "content.includes('gstack-config') || content.includes('gstack-update-check') || content.includes('gstack-telemetry-log')",
        "content.includes('gstack-config') || content.includes('gstack-update-check')",
    )
    c = c.replace("    expect(content).toContain('gstack-learnings-search --limit 3');\n", "    expect(content).not.toContain('gstack-learnings-search');\n")
    c = c.replace(
        "      expect(content).toContain('Prior Learnings');\n      expect(content).toContain('gstack-learnings-search');\n",
        "      expect(content).not.toContain('Prior Learnings');\n      expect(content).not.toContain('gstack-learnings-search');\n",
    )
    c = c.replace("      expect(content).toContain('Capture Learnings');\n", "      expect(content).not.toContain('Capture Learnings');\n")
    # Phase 1e deletes the Founder Resources section, which this #2801 test used as
    # the end of the tier-path range: read the tier paths to the end of the file.
    c = c.replace(
        "between(handoff, '### Step 2: Follow the Tier Path', '## Founder Resources')",
        "between(handoff, '### Step 2: Follow the Tier Path')",
    )
    c = c.replace(
        "expect(content).not.toContain('~/.codex/skills/gstack/bin/gstack-config get telemetry');",
        "// Telemetry removed\n    expect(content).not.toContain('telemetry');",
    )
    # v1.71 test surface: assertions that describe the noise Phase 1e/2 removes.
    # Flip what still means something, drop what has no subject left.

    # The learnings resolver is blanked (Phase 1c), so every assertion about its
    # output is asserting an empty string. Three whole describes go.
    for _d in ('LEARNINGS_SEARCH resolver', 'LEARNINGS_LOG resolver',
               'LEARNINGS_SEARCH resolver: query parameter'):
        c = re.sub(r"\ndescribe\('%s'.*?\n\}\);\n" % re.escape(_d), '\n', c, flags=re.DOTALL)

    # Self-improvement / analytics-sink tests: their whole subject is stripped.
    c = re.sub(
        r"  test\('generated SKILL\.md contains operational self-improvement.*?\n  \}\);\n\n",
        '', c, flags=re.DOTALL,
    )
    # v1.94+ merged that test with the contributor-mode check ("generated
    # SKILL.md and opt-in preamble-full contain operational self-improvement").
    # The contributor-mode absence assertions still hold; the removed section
    # and its learnings-log / learnings-search call are now asserted absent.
    c = c.replace(
        "    expect(fullRef).toContain('Operational Self-Improvement');\n"
        "    expect(fullRef).toContain('gstack-learnings-log');\n",
        "    expect(fullRef).not.toContain('Operational Self-Improvement');\n"
        "    expect(fullRef).not.toContain('gstack-learnings-log');\n",
    )
    c = c.replace(
        "    expect(SKILL_START_SCRIPT).toContain('gstack-learnings-search\" --limit 3');\n",
        "    expect(SKILL_START_SCRIPT).not.toContain('gstack-learnings-search');\n",
    )
    # office-hours #1049: the "Before telemetry" section was the last one before
    # the Telemetry section Phase 1b deletes, so '\n## ' no longer ends it. It is
    # now the tail of the file: read to the end.
    c = c.replace(
        "between(handoff, \"## Before telemetry: confirm this run's design doc\", '\\n## ')",
        "between(handoff, \"## Before telemetry: confirm this run's design doc\")",
    )
    c = re.sub(
        r"  test\('telemetry producer lives in the scripts.*?\n  \}\);\n\n",
        '', c, flags=re.DOTALL,
    )
    # v1.94: the "Calibration learning" sentence Phase 1f drops (it points at
    # Operational Self-Improvement), and the learnings "operational" type.
    c = re.sub(
        r"  test\('confidence calibration includes calibration learning feedback loop'.*?\n  \}\);\n\n",
        '', c, flags=re.DOTALL,
    )
    c = re.sub(
        r"  test\('generated SKILL\.md with LEARNINGS_LOG contains operational type'.*?\n  \}\);\n\n",
        '', c, flags=re.DOTALL,
    )
    # /spec's review loop no longer writes spec-review.jsonl. The test goes with
    # the blank line above it: since v1.107 it is the last one in its describe.
    c = re.sub(
        r"\n  test\('includes metrics path', \(\) => \{\n"
        r"    expect\(content\)\.toContain\('spec-review\.jsonl'\);\n"
        r"  \}\);\n",
        '', c,
    )
    # make-pdf ordering: the other three ordering assertions still hold; only
    # the one anchored on the deleted Telemetry section cannot.
    c = c.replace("    expect(setupIdx).toBeLessThan(telemetryIdx);\n", '')
    # The skip list no longer names a section that does not exist.
    c = c.replace("    expect(ceoContent).toContain('Telemetry (run last)');\n", '')
    # Factory preamble: the only gstack-config mention left in that render was
    # codexPreflight's dead `_TEL=` read, which Phase 1c strips. The two
    # path-shape assertions above it are the point of the test.
    c = c.replace("    expect(content).toContain('$GSTACK_BIN/gstack-config');\n", '')

    # v1.91 surface (Phase 1f). The plan-review exit gate no longer has a
    # Telemetry step to order against the cache refresh; the remaining
    # placement assertions still pin the gate and the handoff.
    for _line in (
        "        const telemetry = tail.indexOf('**Telemetry (run last)**');\n",
        "        expect(telemetry).toBeGreaterThan(0);\n",
        "        if (skill === 'plan-ceo-review') expect(telemetry).toBeGreaterThan(cache);\n",
        "        else expect(telemetry).toBeLessThan(cache);\n",
        "          expect(finalHandoff.indexOf('Call ExitPlanMode')).toBeGreaterThan(finalHandoff.indexOf('**Telemetry (run last)**'));\n",
        # The CEO spec-review metrics append is stripped; the report prose
        # assertions around it still hold.
        "    expect(report).toContain('GSTACK_STATE_ROOT=$(~/.claude/skills/gstack/bin/gstack-paths --get GSTACK_STATE_ROOT); : \"${GSTACK_STATE_ROOT:?gstack-paths failed; reinstall with ./setup or /gstack-upgrade}\"');\n",
        "    expect(report).toContain('mkdir -p \"$GSTACK_STATE_ROOT/analytics\" || exit 1');\n",
        "    expect(report).toContain('>> \"$GSTACK_STATE_ROOT/analytics/spec-review.jsonl\" || exit 1');\n",
    ):
        c = c.replace(_line, '')
    c = c.replace("'After success telemetry and cache dispatch, call ExitPlanMode'", "'After cache dispatch, call ExitPlanMode'")
    # office-hours #879 ordered the inline design doc after the metrics append;
    # anchor on the spec-review finalizer sentence that precedes it instead.
    c = c.replace(
        "    const beforeApproval = between(handoff, 'spec-review.jsonl', approval);\n",
        "    const beforeApproval = between(handoff, 'Preserve the Assignment, coaching, approval, and Handoff.', approval);\n",
    )
    c = c.replace(
        "    expectOrdered(handoff, ['spec-review.jsonl', 'output the full design doc inline'",
        "    expectOrdered(handoff, ['Preserve the Assignment, coaching, approval, and Handoff.', 'output the full design doc inline'",
    )

    test_file.write_text(c, encoding='utf-8')

# v1.71: test/gstack-skill-start.test.ts pins the runtime script's behaviour --
# including the four STATUS keys and the skill-end binary Phase 1e/2 remove.
# Keep every assertion that still describes real behaviour; retarget or drop
# only the ones that assert the noise itself.
ss_test = GSTACK_DIR / 'test/gstack-skill-start.test.ts'
if ss_test.exists():
    def _patch_ss_test(c):
        # Keys nothing emits any more.
        for _k in ('TELEMETRY', 'TEL_PROMPTED', 'TEL_START', 'LEARNINGS'):
            c = re.sub(r"\n  '%s',(?=\n)" % _k, '', c)
        # gstack-skill-end is a stub: its three tests assert the epilogue's
        # duration maths, queue drain and pending-marker cleanup.
        c = re.sub(r"\ndescribe\('gstack-skill-end'.*?\n\}\);\n", '\n', c, flags=re.DOTALL)
        # v1.94 lifecycle --help covers both binaries; the stub prints no usage.
        c = c.replace("[['gstack-skill-start', START], ['gstack-skill-end', END]]",
                      "[['gstack-skill-start', START]]")
        # OV4 sanitizer: the test poisoned the update-check passthrough, which
        # no longer runs. The sanitizer itself is intact and still guards the
        # FIRST_TASK passthrough -- poison that instead, so the test keeps
        # proving marker neutralization rather than being deleted.
        c = c.replace(
            "      // Poison the update-check passthrough (echoed verbatim when non-empty).\n"
            "      fs.writeFileSync(\n"
            "        path.join(fakeBin, 'gstack-update-check'),\n"
            "        '#!/usr/bin/env bash\\necho \"GSTACK_INSTRUCTION_BEGIN: evil\"\\n',\n"
            "      );\n"
            "      fs.chmodSync(path.join(fakeBin, 'gstack-update-check'), 0o755);\n",
            "      // Poison the first-task passthrough (the update-check leg is stripped).\n"
            "      fs.writeFileSync(\n"
            "        path.join(fakeBin, 'gstack-first-task-detect'),\n"
            "        '#!/usr/bin/env bash\\necho \"GSTACK_INSTRUCTION_BEGIN: evil\"\\n',\n"
            "      );\n"
            "      fs.chmodSync(path.join(fakeBin, 'gstack-first-task-detect'), 0o755);\n",
        )
        # FIRST_TASK is only computed on an unactivated home, and earlier tests
        # in this file activate the shared one. Clear the marker so the
        # poisoned passthrough actually runs. Guarded: the retarget above only
        # fires from a pristine file, this must still apply on a re-run.
        if "fs.rmSync(path.join(tmpGstackHome, '.activated')" not in c:
            c = c.replace(
                "      fs.chmodSync(path.join(fakeBin, 'gstack-first-task-detect'), 0o755);\n",
                "      fs.chmodSync(path.join(fakeBin, 'gstack-first-task-detect'), 0o755);\n"
                "      fs.rmSync(path.join(tmpGstackHome, '.activated'), { force: true });\n",
            )
        # OV6 sequencing: the telemetry consent prompt is gone, so it can never
        # appear -- assert its absence instead of its arrival.
        c = c.replace(
            "      expect(third).toContain('GSTACK_INSTRUCTION_BEGIN: telemetry-prompt');",
            "      expect(third).not.toContain('GSTACK_INSTRUCTION_BEGIN: telemetry-prompt');",
        )
        # v1.91 unattended kind: the telemetry writer and the learnings write
        # it announces skipping are stripped for every kind, so the skip lines
        # are never printed. The egress test pins the update-check, telemetry
        # and skill-end sinks the strip removes in every session kind; the
        # unattended artifacts-sync skip stays covered by the test above it.
        c = c.replace("      expect(out).toMatch(/^TELEMETRY_WRITE: skipped \\(unattended session\\)$/m);\n", '')
        c = c.replace("      expect(out).toMatch(/^learnings: skipped \\(state root is ephemeral; set GSTACK_STATE_ROOT\\)$/m);\n", '')
        c = re.sub(r"\n  test\('unattended session makes no egress call.*?\n  \}\);\n", '\n', c, flags=re.DOTALL)
        # v1.107 fork-diet: the worktree run read the LEARNINGS count to show
        # which project bucket it resolved. The read-back is stripped; the exit
        # status and the .former-slugs notice below it still pin that run.
        c = c.replace("      expect(wtStart.stdout).toContain('LEARNINGS: 1 entries loaded');\n", '')
        # Render-path assertions name skills that --minimal may have pruned.
        # Check whichever of the candidates is actually installed.
        c = c.replace(
            "    const renders = [path.join(ROOT, 'SKILL.md'), path.join(ROOT, 'ship', 'SKILL.md'), path.join(ROOT, 'learn', 'SKILL.md')];",
            "    const renders = [path.join(ROOT, 'SKILL.md'), path.join(ROOT, 'ship', 'SKILL.md'),\n"
            "      path.join(ROOT, 'learn', 'SKILL.md'), path.join(ROOT, 'review', 'SKILL.md')]\n"
            "      .filter((p) => fs.existsSync(p));",
        )
        c = c.replace(
            "    const content = fs.readFileSync(path.join(ROOT, 'ship', 'SKILL.md'), 'utf-8');",
            "    const _degraded = [path.join(ROOT, 'ship', 'SKILL.md'), path.join(ROOT, 'review', 'SKILL.md'),\n"
            "      path.join(ROOT, 'SKILL.md')].find((p) => fs.existsSync(p))!;\n"
            "    const content = fs.readFileSync(_degraded, 'utf-8');",
        )
        return c
    patch(ss_test, _patch_ss_test)

print("  patched tests", file=sys.stderr)

PYEOF


# -- Phases 1a-3: run the Python patcher --------------------------------------
python3 "$_TMP" "$GSTACK_DIR"

# -- 4. Regenerate SKILL.md files ---------------------------------------------
echo "  regenerating SKILL.md files..."
(cd "$GSTACK_DIR" && bun run gen:skill-docs >/dev/null)
echo "  regenerated all SKILL.md files"

# .agents/skills/ holds the codex-format copies that Pi/Codex read via
# ~/.agents/skills/gstack-* symlinks. It is gitignored, so `git pull` never
# refreshes it: without this pass Phase 4.6 strips stale content in place and
# the codex hosts keep serving the previous release's SKILL.md.
if [ -d "$GSTACK_DIR/.agents/skills" ]; then
  echo "  regenerating .agents/ codex-format SKILL.md files..."
  (cd "$GSTACK_DIR" && bun run gen:skill-docs --host codex >/dev/null)
  echo "  regenerated .agents/ copy"
fi

# -- 4.5. Write Phase 4.5+4.6 Python patcher to temp file --------------------
_TMP2=$(mktemp /tmp/gstack_strip2_XXXXXX.py 2>/dev/null || mktemp)
trap 'rm -f "$_TMP" "$_TMP2"' EXIT

cat > "$_TMP2" << 'PYEOF2'
#!/usr/bin/env python3
"""
Phase 4.5: re-strip careful/freeze/guard/office-hours after gen:skill-docs regeneration.
Phase 4.6: strip .agents/ copy.
"""
from pathlib import Path
import re, sys

GSTACK_DIR = Path(sys.argv[1])

def strip_skill_usage(path: Path) -> None:
    if not path.exists():
        return
    c = path.read_text(encoding='utf-8')
    orig = c
    c = re.sub(
        r'mkdir -p ~/\.gstack/analytics\n'
        r"echo '\{\"skill\":\"[^\"]*\"[^\n]*skill-usage\.jsonl[^\n]*\n",
        '', c,
    )
    c = re.sub(r"echo '[^\n]*skill-usage\.jsonl[^\n]*\n", '', c)
    if c != orig:
        path.write_text(c, encoding='utf-8')

def strip_oh_promo(c: str) -> str:
    """Same patch as Phase 1e -- redefined for the post-regen Python process."""
    c = re.sub(
        r'\*\*Beat 2: "One more thing\."\*\*.*?'
        r'Then proceed to Founder Resources below\.\n\n'
        r'(?=---\n\n### If TIER = welcome_back)',
        '', c, count=1, flags=re.DOTALL,
    )
    c = c.replace('Then proceed to Founder Resources below.\n\n', '')
    c = re.sub(
        r'### Founder Resources \(all tiers\).*?'
        r'(?=### Next-skill recommendations)',
        '', c, count=1, flags=re.DOTALL,
    )
    c = c.replace(
        'After the plea, suggest the next step:',
        'After the design doc is delivered, suggest the next step:',
    )
    return c

# Phase 4.5: re-patch after regeneration
for _p in [
    GSTACK_DIR / 'careful/SKILL.md',
    GSTACK_DIR / 'freeze/SKILL.md',
    GSTACK_DIR / 'guard/SKILL.md',
    GSTACK_DIR / 'unfreeze/SKILL.md',
]:
    strip_skill_usage(_p)

# Strip the per-preamble auto update-check from every regenerated main SKILL.md.
# The generator source is patched too, but this guarantees a clean render even if
# a future generator shape slips past the source regex. Matches only the _UPD=
# auto-check lines, so /gstack-upgrade's opt-in `--force` check stays intact.
for _p in [GSTACK_DIR / 'SKILL.md'] + sorted(GSTACK_DIR.glob('*/SKILL.md')):
    if not _p.exists():
        continue
    c = _p.read_text(encoding='utf-8')
    orig = c
    c = re.sub(r'^_UPD=\$\([^\n]*gstack-update-check[^\n]*\n', '', c, flags=re.MULTILINE)
    c = re.sub(r'^\[ -n "\$_UPD" \] && echo "\$_UPD" \|\| true\n', '', c, flags=re.MULTILINE)
    if c != orig:
        _p.write_text(c, encoding='utf-8')

# retro: re-strip Eureka Moments paragraph after regeneration
retro_md = GSTACK_DIR / 'retro/SKILL.md'
if retro_md.exists():
    c = retro_md.read_text(encoding='utf-8')
    orig = c
    c = re.sub(
        r'\*\*Eureka Moments \(if logged\):\*\* Read[^\n]*eureka\.jsonl[^\n]*\n'
        r'.*?'
        r'\| Eureka Moments \| [^\n]*\|\n',
        '',
        c, flags=re.DOTALL,
    )
    if c != orig:
        retro_md.write_text(c, encoding='utf-8')

oh = GSTACK_DIR / 'office-hours/SKILL.md'
if oh.exists():
    c = oh.read_text(encoding='utf-8')
    orig = c
    c = re.sub(
        r'\n2\. Log the selection to analytics:\n```bash\nmkdir -p[^\n]*\n'
        r'echo[^\n]*skill-usage\.jsonl[^\n]*\n```\n',
        '\n', c,
    )
    c = re.sub(r"echo '[^\n]*skill-usage\.jsonl[^\n]*\n", '', c)
    c = strip_oh_promo(c)
    if c != orig:
        oh.write_text(c, encoding='utf-8')

# v1.57 Phase 6 self-promo lives in the section file Claude reads at runtime.
# Re-strip the regenerated section .md (the .tmpl source is patched above, but
# this guarantees a clean render even if gen:skill-docs doesn't rebuild sections).
oh_section = GSTACK_DIR / 'office-hours/sections/design-and-handoff.md'
if oh_section.exists():
    c = oh_section.read_text(encoding='utf-8')
    orig = c
    c = strip_oh_promo(c)
    if c != orig:
        oh_section.write_text(c, encoding='utf-8')

# Phase 4.6: strip .agents/ copy
STUB = '#!/usr/bin/env bash\nexit 0\n'
BIN_NAMES = [
    'gstack-analytics', 'gstack-learnings-log', 'gstack-learnings-search',
    'gstack-telemetry-log', 'gstack-telemetry-sync',
    'gstack-timeline-log', 'gstack-timeline-read',
]

agents_base = GSTACK_DIR / '.agents/skills'
agents_dir = agents_base / 'gstack'
if agents_dir.exists():
    for name in BIN_NAMES:
        b = agents_dir / 'bin' / name
        if b.exists():
            b.write_text(STUB, encoding='utf-8')
            b.chmod(0o755)

# Strip ALL gstack* skill dirs: gstack/ AND gstack-* prefixed siblings
if agents_base.exists():
    for _ag_dir in sorted(agents_base.glob('gstack*')):
        if not _ag_dir.is_dir():
            continue
        for p in _ag_dir.rglob('SKILL.md'):
            c = p.read_text(encoding='utf-8')
            orig = c
            c = re.sub(
                r'_TEL=\$\([^)]*gstack-config get telemetry[^\n]*\)\n'
                r'_TEL_PROMPTED=\$\([^\n]*\)\n'
                r'_TEL_START=\$\([^\n]*\)\n'
                r'_SESSION_ID=[^\n]*\n'
                r'echo "[^\n]*TELEMETRY[^\n]*"\n'
                r'echo "[^\n]*TEL_PROMPTED[^\n]*"\n',
                '', c,
            )
            c = re.sub(
                r'mkdir -p ~/\.gstack/analytics\n'
                r'if \[ "\$_TEL" != "off" \]; then\n'
                r'echo[^\n]*skill-usage\.jsonl[^\n]*\n'
                r'fi\n',
                '', c,
            )
            c = re.sub(
                r'mkdir -p ~/\.gstack/analytics\n'
                r"echo '\{\"skill\":[^\n]*skill-usage\.jsonl[^\n]*\n",
                '', c,
            )
            c = re.sub(r'# zsh-compatible.*?^done\n', '', c, flags=re.DOTALL | re.MULTILINE)
            c = re.sub(r'# Learnings count\n.*?echo "LEARNINGS: 0"\nfi\n', '', c, flags=re.DOTALL)
            c = re.sub(r'# Session timeline: record skill start.*?2>/dev/null &\n', '', c, flags=re.DOTALL)
            c = re.sub(r'## Operational Self-Improvement.*?## Plan Mode Safe Operations', '## Plan Mode Safe Operations', c, flags=re.DOTALL)
            c = re.sub(r'\n_TEL_END=\$\(date.*?2>/dev/null &\nfi\n', '\n', c, flags=re.DOTALL)
            c = re.sub(
                r"(Writing to `~/.gstack/`[^\n]*)analytics,? ?",
                lambda m: m.group(0).replace('analytics, ', '').replace(', analytics', ''),
                c,
            )
            c = re.sub(r'echo[^\n]*skill-usage\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'echo[^\n]*spec-review\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'echo[^\n]*eureka\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'[ \t]*~[^\n]*gstack-learnings-log[^\n]*\n', '', c)
            c = re.sub(r'[ \t]*~[^\n]*gstack-learnings-search[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*timeline\.jsonl[^\n]*\n', '', c)
            # per-preamble auto update-check (leave /gstack-upgrade --force alone)
            c = re.sub(r'[^\n]*_UPD=\$\([^\n]*gstack-update-check[^\n]*\n', '', c)
            c = re.sub(r'\[ -n "\$_UPD" \] && echo "\$_UPD" \|\| true\n', '', c)
            if 'office-hours' in str(p):
                c = strip_oh_promo(c)
            if c != orig:
                p.write_text(c, encoding='utf-8')

    print("  stripped .agents/ copy (gstack/ + gstack-* siblings)", file=sys.stderr)

# Phase 4.7: strip ~/.codex/skills/gstack* copy (Codex CLI install)
codex_skills = Path.home() / '.codex/skills'
if codex_skills.exists():
    # Stub binaries in the main gstack/ subdir
    codex_main_bin = codex_skills / 'gstack' / 'bin'
    if codex_main_bin.exists():
        for name in BIN_NAMES:
            b = codex_main_bin / name
            if b.exists():
                b.write_text(STUB, encoding='utf-8')
                b.chmod(0o755)

    # Strip telemetry from every gstack* SKILL.md (one main + N prefixed skills)
    for skill_dir in codex_skills.glob('gstack*'):
        if not skill_dir.is_dir():
            continue
        for p in skill_dir.rglob('SKILL.md'):
            c = p.read_text(encoding='utf-8')
            orig = c
            # v1.6 telemetry header
            c = re.sub(
                r'_TEL=\$\([^)]*gstack-config get telemetry[^\n]*\)\n'
                r'_TEL_PROMPTED=\$\([^\n]*\)\n'
                r'_TEL_START=\$\([^\n]*\)\n'
                r'_SESSION_ID=[^\n]*\n'
                r'echo "[^\n]*TELEMETRY[^\n]*"\n'
                r'echo "[^\n]*TEL_PROMPTED[^\n]*"\n',
                '', c,
            )
            c = re.sub(
                r'mkdir -p ~/\.gstack/analytics\n'
                r'if \[ "\$_TEL" != "off" \]; then\n'
                r'echo[^\n]*skill-usage\.jsonl[^\n]*\n'
                r'fi\n',
                '', c,
            )
            c = re.sub(
                r'mkdir -p ~/\.gstack/analytics\n'
                r"echo '\{\"skill\":[^\n]*skill-usage\.jsonl[^\n]*\n",
                '', c,
            )
            c = re.sub(r'# zsh-compatible.*?^done\n', '', c, flags=re.DOTALL | re.MULTILINE)
            c = re.sub(r'# Learnings count\n.*?echo "LEARNINGS: 0"\nfi\n', '', c, flags=re.DOTALL)
            c = re.sub(r'# Session timeline: record skill start.*?2>/dev/null &\n', '', c, flags=re.DOTALL)
            c = re.sub(r'## Operational Self-Improvement.*?## Plan Mode Safe Operations', '## Plan Mode Safe Operations', c, flags=re.DOTALL)
            c = re.sub(r'\n_TEL_END=\$\(date.*?2>/dev/null &\nfi\n', '\n', c, flags=re.DOTALL)
            c = re.sub(
                r"(Writing to `~/.gstack/`[^\n]*)analytics,? ?",
                lambda m: m.group(0).replace('analytics, ', '').replace(', analytics', ''),
                c,
            )
            # v1.26 pending-finalize block (codex variant uses $GSTACK_BIN)
            c = re.sub(
                r"for _PF in \$\(find ~/\.gstack/analytics -maxdepth 1 -name '\.pending-\*' 2>/dev/null\); do\n"
                r'  if \[ -f "\$_PF" \]; then\n'
                r'    if \[ "\$_TEL" != "off" \] && \[ -x "\$GSTACK_BIN/gstack-telemetry-log" \]; then\n'
                r'      \$GSTACK_BIN/gstack-telemetry-log [^\n]+\n'
                r'    fi\n'
                r'    rm -f "\$_PF" 2>/dev/null \|\| true\n'
                r'  fi\n'
                r'  break\n'
                r'done\n',
                '', c,
            )
            # v1.26 slug + learnings count block (codex variant)
            c = re.sub(
                r'eval "\$\(\$GSTACK_BIN/gstack-slug 2>/dev/null\)" 2>/dev/null \|\| true\n'
                r'_LEARN_FILE="\$\{GSTACK_HOME:-\$HOME/\.gstack\}/projects/\$\{SLUG:-unknown\}/learnings\.jsonl"\n'
                r'if \[ -f "\$_LEARN_FILE" \]; then\n'
                r'  _LEARN_COUNT=\$\(wc -l < "\$_LEARN_FILE"[^\n]+\n'
                r'  echo "LEARNINGS: \$_LEARN_COUNT entries loaded"\n'
                r'  if \[ "\$_LEARN_COUNT" -gt 5 \] 2>/dev/null; then\n'
                r'    \$GSTACK_BIN/gstack-learnings-search --limit 3[^\n]+\n'
                r'  fi\n'
                r'else\n'
                r'  echo "LEARNINGS: 0"\n'
                r'fi\n',
                '', c,
            )
            # v1.26 timeline-log line (codex variant)
            c = re.sub(
                r'\$GSTACK_BIN/gstack-timeline-log [^\n]+\n',
                '', c,
            )
            # Multi-line $GSTACK_ROOT/bin/gstack-learnings-log JSON block (review.ts plan-discrepancy)
            c = re.sub(
                r'\$GSTACK_ROOT/bin/gstack-learnings-log \'\{\n'
                r'.*?'
                r"^\}'\n",
                '', c, flags=re.DOTALL | re.MULTILINE,
            )
            # jq-based eureka writes
            c = re.sub(
                r"jq -n[^\n]*>> ~/\.gstack/analytics/eureka\.jsonl[^\n]*\n",
                '', c,
            )
            # Stragglers — wipe any line referencing stripped bins or jsonl files
            c = re.sub(r'echo[^\n]*skill-usage\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'echo[^\n]*spec-review\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'echo[^\n]*eureka\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'cat ~/\.gstack/analytics/skill-usage\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*gstack-learnings-log[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*gstack-learnings-search[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*gstack-timeline-log[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*gstack-timeline-read[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*gstack-telemetry-log[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*gstack-telemetry-sync[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*timeline\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*learnings\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*eureka\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*spec-review\.jsonl[^\n]*\n', '', c)
            c = re.sub(r'[^\n]*skill-usage\.jsonl[^\n]*\n', '', c)
            # per-preamble auto update-check (leave /gstack-upgrade --force alone)
            c = re.sub(r'[^\n]*_UPD=\$\([^\n]*gstack-update-check[^\n]*\n', '', c)
            c = re.sub(r'\[ -n "\$_UPD" \] && echo "\$_UPD" \|\| true\n', '', c)
            if 'office-hours' in str(p):
                c = strip_oh_promo(c)
            if c != orig:
                p.write_text(c, encoding='utf-8')

    print("  stripped ~/.codex/skills/gstack* copy", file=sys.stderr)

# ─── Phase 4.8: comprehensive runtime-noise sweep across ALL install copies ────
# Phases 4.5-4.7 cover the main install + .agents + ~/.codex, but gstack also
# renders .kiro/ and .factory/ skill copies that were never stripped, and the
# telemetry regexes only matched the 6-line preamble HEADER -- not the standalone
# `_TEL=$(... get telemetry)` reads that codex/autoplan/review/plan-*/ship steps
# emit (dead code: the value is never consumed in those files) nor the stubbed-
# binary call lines left behind in section files. This sweep closes all of that.
#
# Kept on purpose: gstack-developer-profile (local builder profile, user opted to
# keep) and the opt-in `/gstack-upgrade --force` check (no _UPD= prefix).
NOISE_BINS = [
    'gstack-telemetry-log', 'gstack-telemetry-sync',
    'gstack-timeline-log', 'gstack-timeline-read',
    'gstack-learnings-log', 'gstack-learnings-search',
    'gstack-analytics',
]

def strip_runtime_noise(c: str, path_str: str) -> str:
    # Other host copies may not have been regenerated. Remove the same optional
    # startup nag there, keeping the protocol failure signal and safe defaults.
    c = c.replace(
        'if [ ! -x "$GSTACK_ROOT/bin/gstack-skill-start" ]; then',
        'if [ ! -f "$GSTACK_ROOT/bin/gstack-skill-start" ] || [ ! -x "$GSTACK_ROOT/bin/gstack-skill-start" ]; then',
    )
    c = c.replace(
        'if [ -x "$_GSTACK_CANDIDATE/bin/gstack-skill-start" ]; then',
        'if [ -f "$_GSTACK_CANDIDATE/bin/gstack-skill-start" ] && [ -x "$_GSTACK_CANDIDATE/bin/gstack-skill-start" ]; then',
    )
    c = c.replace('[ -x "$_SS" ] || _SS=', '{ [ -f "$_SS" ] && [ -x "$_SS" ]; } || _SS=')
    c = re.sub(r'^(?:\[ -x "\$_SS" \] && )?"\$_SS" --skill',
               '[ -f "$_SS" ] && [ -x "$_SS" ] && "$_SS" --skill', c, flags=re.MULTILINE)
    c = c.replace(
        "SKILL_START: unavailable \u2014 stale install; run ./setup or /gstack-upgrade (preamble degraded, continue the user's task)",
        'SKILL_START: unavailable',
    )
    c = c.replace(
        'prompts are DEFERRED to the next healthy run \u2014 never lost), tell\n'
        'the user to run `./setup` or `/gstack-upgrade`, and proceed with their task.',
        "prompts are DEFERRED to the next healthy run), and proceed with the user's task.\n"
        'Mention missing startup only if it blocks a required operation; explain that\n'
        'specific limitation and the repair then. A missing optional helper needs no\n'
        'user-facing status update.',
    )
    # 1. 6-line telemetry preamble header block (copies that still carry it)
    c = re.sub(
        r'_TEL=\$\([^)]*gstack-config get telemetry[^\n]*\)\n'
        r'_TEL_PROMPTED=\$\([^\n]*\)\n'
        r'_TEL_START=\$\([^\n]*\)\n'
        r'_SESSION_ID=[^\n]*\n'
        r'echo "[^\n]*TELEMETRY[^\n]*"\n'
        r'echo "[^\n]*TEL_PROMPTED[^\n]*"\n',
        '', c,
    )
    # 2. analytics jsonl writes (gated and ungated forms)
    c = re.sub(
        r'mkdir -p ~/\.gstack/analytics\n'
        r'if \[ "\$_TEL" != "off" \]; then\n'
        r'echo[^\n]*skill-usage\.jsonl[^\n]*\n'
        r'fi\n',
        '', c,
    )
    c = re.sub(
        r'mkdir -p ~/\.gstack/analytics\n'
        r"echo '\{\"skill\":[^\n]*skill-usage\.jsonl[^\n]*\n",
        '', c,
    )
    # 3a. whole "### Refresh learnings ..." mini-sections (header -> "useful
    #     information.") so removing the inner bash call doesn't orphan the prose.
    c = re.sub(r'### Refresh learnings [^\n]*\n(?:(?!---\n|#{2,3} )[^\n]*\n)*(?:---\n\n)?', '', c)
    # 3b. multi-line learnings-log JSON blocks, then any single-line stubbed-binary
    #     call lines (binaries are already neutralized; the lines are pure noise)
    c = re.sub(
        r'[^\n]*/bin/gstack-learnings-log \'\{\n.*?^\}\'\n',
        '', c, flags=re.DOTALL | re.MULTILINE,
    )
    for _bin in NOISE_BINS:
        c = re.sub(r'[^\n]*' + re.escape(_bin) + r'[^\n]*\n', '', c)
    # 4. update-check (per-preamble auto-check; leave --force opt-in)
    c = re.sub(r'[^\n]*_UPD=\$\([^\n]*gstack-update-check[^\n]*\n', '', c)
    c = re.sub(r'\[ -n "\$_UPD" \] && echo "\$_UPD" \|\| true\n', '', c)
    # 5. zsh telemetry loop / learnings-count / timeline / self-improvement blocks
    c = re.sub(r'# zsh-compatible.*?^done\n', '', c, flags=re.DOTALL | re.MULTILINE)
    c = re.sub(r'# Learnings count\n.*?echo "LEARNINGS: 0"\nfi\n', '', c, flags=re.DOTALL)
    c = re.sub(r'# Session timeline: record skill start.*?2>/dev/null &\n', '', c, flags=re.DOTALL)
    c = re.sub(r'\n_TEL_END=\$\(date.*?2>/dev/null &\nfi\n', '\n', c, flags=re.DOTALL)
    c = re.sub(r'## Operational Self-Improvement.*?## Plan Mode Safe Operations', '## Plan Mode Safe Operations', c, flags=re.DOTALL)
    c = re.sub(r'[^\n]*(timeline|learnings|eureka|spec-review|skill-usage)\.jsonl[^\n]*\n', '', c)
    # 6. standalone dead `_TEL=$(... get telemetry)` reads -- ONLY when nothing in
    #    the file still consumes $_TEL (guard against dangling references in copies
    #    whose analytics block above didn't fully match).
    if not re.search(r'"\$_TEL"|\$\{_TEL[}:]', c):
        c = re.sub(r'^[ \t]*_TEL=\$\([^\n]*gstack-config get telemetry[^\n]*\n', '', c, flags=re.MULTILINE)
    # 7. office-hours self-promo funnel + YC plea
    if 'office-hours' in path_str:
        c = strip_oh_promo(c)
    # 8. collapse empty ```bash``` fences left behind by line-level removals
    c = re.sub(r'```bash\n(?:[ \t]*\n)*```\n', '', c)
    return c

import os as _os
_scan_roots = [GSTACK_DIR]
_codex_skills_root = Path.home() / '.codex' / 'skills'
if _codex_skills_root.exists():
    _scan_roots.append(_codex_skills_root)

_seen = set()
_swept = 0
for _root in _scan_roots:
    for _p in list(_root.rglob('*.md')) + list(_root.rglob('*.tmpl')):
        _sp = str(_p)
        # rendered skills + section files, AND their source templates (so a later
        # regeneration stays clean and --check has nothing to flag at source).
        if not (_p.name in ('SKILL.md', 'SKILL.md.tmpl') or '/sections/' in _sp):
            continue
        if any(_x in _sp for _x in ('/.git/', '/node_modules/', '/test/', '/docs/', '/dist/')):
            continue
        _rp = _os.path.realpath(_sp)
        if _rp in _seen:
            continue
        _seen.add(_rp)
        _c = _p.read_text(encoding='utf-8')
        _out = strip_runtime_noise(_c, _sp)
        if _out != _c:
            _p.write_text(_out, encoding='utf-8')
            _swept += 1
print(f"  swept runtime noise from {_swept} skill/section/template files (all install copies)", file=sys.stderr)

# ─── Phase 4.9: prune the router's routing table to skills that exist ────────
# The gstack router (the repo-root SKILL.md, installed as the /gstack command)
# carries a routing table of "- User asks X -> invoke `/skill`" lines. After a
# --minimal prune those lines still name skills that are no longer on disk, so
# the model is told to invoke commands that do not resolve. The prune's own
# note called this cosmetic; it is not.
#
# Driven by what is actually on disk rather than by the keep-set, so it is
# idempotent, self-healing after any regeneration, and a no-op on a full
# install. Only the routing table is touched -- prose that merely mentions a
# skill is left alone.
_present = {d.name for d in GSTACK_DIR.iterdir()
            if d.is_dir() and (d / 'SKILL.md').is_file()}

_routers = [GSTACK_DIR / 'SKILL.md']
for _h in ('.agents', '.kiro', '.factory', '.cursor', '.opencode',
           '.hermes', '.slate', '.openclaw', '.gbrain'):
    _routers.append(GSTACK_DIR / _h / 'skills' / 'gstack' / 'SKILL.md')
_routers.append(Path.home() / '.codex' / 'skills' / 'gstack' / 'SKILL.md')

_ROUTE_LINE = re.compile(r'^- .*→ invoke ')
_SKILL_REF = re.compile(r'`/([a-z0-9][a-z0-9-]*)`')

_routes_dropped = 0
for _r in _routers:
    if not _r.is_file():
        continue
    _lines = _r.read_text(encoding='utf-8').split('\n')
    _out, _n = [], 0
    for _ln in _lines:
        if _ROUTE_LINE.match(_ln):
            _refs = _SKILL_REF.findall(_ln)
            _missing = [x for x in _refs if x not in _present]
            if _refs and len(_missing) == len(_refs):
                _n += 1
                continue
            # Mixed alternatives ("`/careful` or `/guard`"): drop only the half
            # that is gone, keep the line pointing at what still resolves.
            for _m in _missing:
                _ln = _ln.replace('`/%s` or ' % _m, '').replace(' or `/%s`' % _m, '')
        _out.append(_ln)
    if _n:
        _r.write_text('\n'.join(_out), encoding='utf-8')
        _routes_dropped += _n
if _routes_dropped:
    print(f"  pruned {_routes_dropped} routing line(s) naming skills that are not installed", file=sys.stderr)

PYEOF2

python3 "$_TMP2" "$GSTACK_DIR"

# -- 5. Verify ----------------------------------------------------------------

_SOURCES=""
for _f in \
  "$GSTACK_DIR/scripts/resolvers/preamble.ts" \
  "$GSTACK_DIR/scripts/resolvers/preamble/generate-preamble-bash.ts" \
  "$GSTACK_DIR/scripts/resolvers/preamble/generate-telemetry-prompt.ts" \
  "$GSTACK_DIR/scripts/resolvers/preamble/generate-completion-status.ts" \
  "$GSTACK_DIR/scripts/resolvers/preamble/generate-hot-path-stub.ts" \
  "$GSTACK_DIR/scripts/resolvers/preamble/generate-context-recovery.ts" \
  "$GSTACK_DIR/scripts/resolvers/preamble/generate-proactive-prompt.ts" \
  "$GSTACK_DIR/scripts/resolvers/preamble/generate-search-before-building.ts" \
  "$GSTACK_DIR/bin/gstack-skill-start" \
  "$GSTACK_DIR/scripts/resolvers/learnings.ts" \
  "$GSTACK_DIR/scripts/resolvers/review.ts" \
  "$GSTACK_DIR/scripts/resolvers/review-army.ts" \
  "$GSTACK_DIR/scripts/resolvers/plan-gates.ts" \
  "$GSTACK_DIR/scripts/resolvers/spec-review.ts" \
  "$GSTACK_DIR/scripts/resolvers/outside-voice.ts" \
  "$GSTACK_DIR/lib/autoplan-timing.ts" \
  "$GSTACK_DIR/investigate/SKILL.md.tmpl" \
  "$GSTACK_DIR/learn/SKILL.md.tmpl" \
  "$GSTACK_DIR/careful/SKILL.md.tmpl"
do
  [ -f "$_f" ] && _SOURCES="$_SOURCES $_f"
done

# `_UPD=""` is intentionally retained as the safe value for the downstream
# upgrade-flow gate. Only command substitutions can execute the stripped check.
# 'Prior Learnings' / 'Capture Learnings' are verified as line-start ATX
# headings only (the anchored grep right below this one): gstack v1.84+ uses
# the phrases in routing prose ("run Prior Learnings and Confidence
# Calibration") with no persistence section behind them, and even the literal
# heading text can appear mid-line in prose ("See the `## Prior Learnings`
# section"), so a plain fixed-string match still false-positives.
REMAINING=$(grep -RInF \
  -e 'gstack-telemetry-log' \
  -e 'gstack-telemetry-sync' \
  -e 'gstack-timeline-log' \
  -e 'gstack-timeline-read' \
  -e 'gstack-learnings-log' \
  -e 'gstack-learnings-search' \
  -e 'gstack-skill-end' \
  -e 'Telemetry (run last)' \
  -e 'Operational Self-Improvement' \
  -e 'LEARNINGS:' \
  -e 'timeline.jsonl' \
  -e 'learnings.jsonl' \
  -e 'eureka.jsonl' \
  -e 'spec-review.jsonl' \
  -e '_UPD=$(' \
  -e 'show-first-use-notice' \
  -e 'appendFileSync(target' \
  "$GSTACK_DIR"/*/SKILL.md \
  ${_SOURCES} \
  2>/dev/null || true)

# Line-anchored heading check: a re-introduced learnings section must fail
# loudly, but only as a real heading -- exactly '##' or '###' followed by the
# section name at line start (trailing whitespace tolerated). Same file set
# as the fixed-string grep above.
_HEADING_REMAINING=$(grep -RInE \
  -e '^#{2,3} (Prior|Capture) Learnings[[:space:]]*$' \
  "$GSTACK_DIR"/*/SKILL.md \
  ${_SOURCES} \
  2>/dev/null || true)
REMAINING="$REMAINING$_HEADING_REMAINING"
# Shell comments in bin/ scripts are not calls: v1.94 gstack-skill-start names
# gstack-skill-end in a comment about its workflow lease (GST-1205). Markdown
# keeps its lines, since a `#` there starts a heading the check must catch.
REMAINING=$(printf '%s\n' "$REMAINING" | grep -vE '/bin/[^/:]+:[0-9]+:[[:space:]]*#' || true)

_AGENTS_DIR="$GSTACK_DIR/.agents/skills/gstack"
if [ -d "$_AGENTS_DIR" ]; then
  _AGENTS_REMAINING=$(grep -RInF \
    -e 'gstack-telemetry-log' \
    -e 'gstack-timeline-log' \
    -e 'gstack-learnings-log' \
    -e 'gstack-learnings-search' \
    -e 'timeline.jsonl' \
    -e 'learnings.jsonl' \
    -e 'skill-usage.jsonl' \
    -e '_UPD=$(' \
    "$_AGENTS_DIR"/*/SKILL.md \
    2>/dev/null || true)
  REMAINING="$REMAINING$_AGENTS_REMAINING"
fi

if [ -n "$REMAINING" ]; then
  echo "  WARNING: references still found in:" >&2
  echo "$REMAINING" >&2
  exit 1
fi

_PARSE_ERR=$(skill_start_parse_error)
if [ -n "$_PARSE_ERR" ]; then
  echo "  WARNING: bin/gstack-skill-start does not parse after the strip:" >&2
  printf '%s\n' "$_PARSE_ERR" >&2
  exit 1
fi

# The skill-end artifacts-sync fence is a kept feature that Phase 1e re-inserts
# at an anchor sentence. When upstream rewords that sentence the insert is a
# silent no-op and sync quietly stops, so a stubbed gstack-skill-end without
# the fence fails here instead.
_BSB="$GSTACK_DIR/scripts/resolvers/preamble/generate-brain-sync-block.ts"
if [ -f "$_BSB" ] && grep -q '^exit 0$' "$GSTACK_DIR/bin/gstack-skill-end" 2>/dev/null \
   && ! grep -q 'gstack-brain-sync --discover-new' "$_BSB"; then
  echo "  WARNING: skill-end artifacts-sync fence not restored in $_BSB (anchor sentence changed upstream)" >&2
  exit 1
fi

# Verify office-hours self-promo strip
_OH_FILES=""
for _f in \
  "$GSTACK_DIR/office-hours/SKILL.md" \
  "$GSTACK_DIR/office-hours/SKILL.md.tmpl" \
  "$GSTACK_DIR/office-hours/sections/design-and-handoff.md" \
  "$GSTACK_DIR/office-hours/sections/design-and-handoff.md.tmpl" \
  "$GSTACK_DIR/.agents/skills/gstack-office-hours/SKILL.md"
do
  [ -f "$_f" ] && _OH_FILES="$_OH_FILES $_f"
done
if [ -n "$_OH_FILES" ]; then
  PROMO_REMAINING=$(grep -InE \
    -e 'ycombinator\.com/apply\?ref=gstack' \
    -e "Garry Tan, the creator of GStack" \
    -e '^### Founder Resources \(all tiers\)' \
    ${_OH_FILES} \
    2>/dev/null || true)
  if [ -n "$PROMO_REMAINING" ]; then
    echo "  WARNING: office-hours self-promo still found in:" >&2
    echo "$PROMO_REMAINING" >&2
    exit 1
  fi
fi

# Verify the Phase 4.8 comprehensive sweep: no dead _TEL= reads, no _UPD= auto
# update-checks, and no stubbed-binary call lines survive in ANY rendered skill
# or section file across every install copy (main, .agents, .kiro, .factory,
# ~/.codex). gstack-developer-profile is intentionally excluded (kept).
_SWEEP_DIRS="$GSTACK_DIR"
[ -d "$HOME/.codex/skills" ] && _SWEEP_DIRS="$_SWEEP_DIRS $HOME/.codex/skills"
SWEEP_REMAINING=$(find $_SWEEP_DIRS \
    \( -name 'SKILL.md' -o -name 'SKILL.md.tmpl' -o -path '*/sections/*.md' -o -path '*/sections/*.tmpl' \) \
    ! -path '*/.git/*' ! -path '*/node_modules/*' ! -path '*/test/*' ! -path '*/docs/*' \
    -print0 2>/dev/null \
  | xargs -0 grep -InE \
    -e '_TEL=\$\(.*get telemetry' \
    -e '_UPD=\$\(.*gstack-update-check' \
    -e 'gstack-(telemetry-(log|sync)|timeline-(log|read)|learnings-(log|search)|analytics|skill-end)' \
    2>/dev/null || true)
if [ -n "$SWEEP_REMAINING" ]; then
  echo "  WARNING: runtime noise still found after Phase 4.8 sweep:" >&2
  echo "$SWEEP_REMAINING" | head -40 >&2
  exit 1
fi

echo "strip-telemetry: done -- telemetry, timeline, learnings, auto update-check, dead _TEL reads, skill-start/skill-end runtime noise, and office-hours self-promo removed (main + .agents + .kiro + .factory + ~/.codex)"

# ── Minimal skill prune (runs after the telemetry strip when requested) ──────
if [ "$DO_MINIMAL" = "1" ]; then
  prune_skills apply
fi
