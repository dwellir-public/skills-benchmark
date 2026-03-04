#!/usr/bin/env bash
#
# bench.sh — Sandboxed skill benchmark runner
#
# Launches Claude Code and Codex agents in isolated /tmp sandboxes to benchmark
# skill vs no-skill performance on infrastructure tasks.
#
# Usage:
#   ./bench.sh                                         # all 4 variants, defaults
#   ./bench.sh tasks/multi-market-dashboard.md         # custom task file
#   ./bench.sh --claude-model sonnet                   # override Claude model
#   ./bench.sh --codex-model o4-mini                   # override Codex model
#   ./bench.sh --variants claude-skill,codex-no-skill  # subset of variants
#   ./bench.sh --dry-run                               # show what would run
#   ./bench.sh --timeout 45                            # validation timeout
#
set -euo pipefail

# ─── Defaults ────────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TASK_FILE="$SCRIPT_DIR/tasks/multi-market-dashboard.md"
SKILL_PATH="${SKILL_PATH:-}"
REFS_DIR="${REFS_DIR:-}"
CLAUDE_MODEL="opus"
CODEX_MODEL="gpt-5.3-codex"
CODEX_REASONING="high"
ALL_VARIANTS="claude-no-skill,claude-skill,codex-no-skill,codex-skill"
VARIANTS="$ALL_VARIANTS"
VALIDATION_TIMEOUT=35
DRY_RUN=false
API_KEY="${DWELLIR_TEST_API_KEY:-}"
MAX_TURNS=15

# ─── Argument parsing ────────────────────────────────────────────────────────

while [[ $# -gt 0 ]]; do
    case "$1" in
        --claude-model)   CLAUDE_MODEL="$2"; shift 2 ;;
        --codex-model)    CODEX_MODEL="$2"; shift 2 ;;
        --codex-reasoning) CODEX_REASONING="$2"; shift 2 ;;
        --variants)       VARIANTS="$2"; shift 2 ;;
        --skill-path)     SKILL_PATH="$2"; shift 2 ;;
        --refs-dir)       REFS_DIR="$2"; shift 2 ;;
        --api-key)        API_KEY="$2"; shift 2 ;;
        --timeout)        VALIDATION_TIMEOUT="$2"; shift 2 ;;
        --max-turns)      MAX_TURNS="$2"; shift 2 ;;
        --dry-run)        DRY_RUN=true; shift ;;
        --help|-h)
            sed -n '2,/^$/p' "$0" | sed 's/^# \?//'
            exit 0
            ;;
        *)
            # Positional: task file
            if [[ -f "$1" ]]; then
                TASK_FILE="$1"
            elif [[ -f "$SCRIPT_DIR/$1" ]]; then
                TASK_FILE="$SCRIPT_DIR/$1"
            else
                echo "Error: unknown argument or file not found: $1" >&2
                exit 1
            fi
            shift
            ;;
    esac
done

# ─── Validation ──────────────────────────────────────────────────────────────

if [[ ! -f "$TASK_FILE" ]]; then
    echo "Error: task file not found: $TASK_FILE" >&2
    exit 1
fi

TASK_DESCRIPTION="$(cat "$TASK_FILE")"
TASK_NAME="$(basename "$TASK_FILE" .md)"

# Check skill files exist if skill variants requested
IFS=',' read -ra VARIANT_LIST <<< "$VARIANTS"
has_skill_variant=false
for v in "${VARIANT_LIST[@]}"; do
    v="$(echo "$v" | xargs)"
    if [[ "$v" == *"-skill" && "$v" != *"-no-skill" ]]; then
        has_skill_variant=true
    fi
done

if $has_skill_variant; then
    if [[ -z "$SKILL_PATH" || ! -f "$SKILL_PATH" ]]; then
        echo "Error: skill file not found: ${SKILL_PATH:-<not set>}" >&2
        echo "Set SKILL_PATH env var or use --skill-path" >&2
        exit 1
    fi
    if [[ -z "$API_KEY" ]]; then
        echo "Error: DWELLIR_TEST_API_KEY not set (needed for skill variants)" >&2
        echo "Export it or use --api-key" >&2
        exit 1
    fi
fi

# Check CLIs exist (only for requested variants)
for v in "${VARIANT_LIST[@]}"; do
    v="$(echo "$v" | xargs)"
    if [[ "$v" == claude-* ]] && ! command -v claude &>/dev/null; then
        echo "Error: claude not found in PATH (needed for $v)" >&2
        exit 1
    fi
    if [[ "$v" == codex-* ]] && ! command -v codex &>/dev/null; then
        echo "Error: codex not found in PATH (needed for $v)" >&2
        exit 1
    fi
done

if ! command -v node &>/dev/null; then
    echo "Error: node not found in PATH" >&2
    exit 1
fi

# ─── Create sandbox root ─────────────────────────────────────────────────────

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
SANDBOX_ROOT="/tmp/skill-bench-$TIMESTAMP"
mkdir -p "$SANDBOX_ROOT"

echo "=== Skill Benchmark ==="
echo "Task:       $TASK_NAME"
echo "Sandbox:    $SANDBOX_ROOT"
echo "Claude:     $CLAUDE_MODEL"
echo "Codex:      $CODEX_MODEL (reasoning: $CODEX_REASONING)"
echo "Variants:   $VARIANTS"
echo "Max turns:  $MAX_TURNS"
echo "Timeout:    ${VALIDATION_TIMEOUT}s"
echo ""

# ─── Prompt builders ──────────────────────────────────────────────────────────

build_no_skill_prompt() {
    cat <<PROMPT
You are building a Node.js application.

$TASK_DESCRIPTION

IMPORTANT:
- Write the app as a single index.js file
- Run npm install for any dependencies before writing code
- Test that it runs with: node index.js (it should produce output within 30 seconds)
- If it errors, debug and fix until it works
PROMPT
}

build_skill_prompt() {
    local skill_content
    skill_content="$(cat "$SKILL_PATH")"

    cat <<PROMPT
You are building a Node.js application.

API key for Dwellir: $API_KEY

Here is the complete reference documentation for the infrastructure you'll be using:

---BEGIN SKILL---
$skill_content
---END SKILL---

Additional reference documents are available on disk at: references/
You may read any files in that directory for more detailed documentation on specific topics.

$TASK_DESCRIPTION

IMPORTANT:
- Write the app as a single index.js file
- Run npm install for any dependencies before writing code
- Test that it runs with: node index.js (it should produce output within 30 seconds)
- If it errors, debug and fix until it works
PROMPT
}

# ─── Sandbox setup ────────────────────────────────────────────────────────────

setup_sandbox() {
    local variant="$1"
    local dir="$SANDBOX_ROOT/$variant"
    mkdir -p "$dir"

    # Git init (codex requires a git repo)
    git init -q "$dir"
    # Minimal package.json
    cat > "$dir/package.json" <<'PKG'
{
  "name": "skill-benchmark",
  "version": "1.0.0",
  "private": true
}
PKG
    git -C "$dir" add -A && git -C "$dir" commit -q -m "init" --allow-empty

    # For skill variants, copy SKILL.md and references
    if [[ "$variant" == *"-skill" && "$variant" != *"-no-skill" ]]; then
        cp "$SKILL_PATH" "$dir/SKILL.md"
        if [[ -n "$REFS_DIR" && -d "$REFS_DIR" ]]; then
            cp -r "$REFS_DIR" "$dir/references"
        fi
        git -C "$dir" add -A && git -C "$dir" commit -q -m "add skill docs"
    fi

    echo "$dir"
}

# ─── Launch functions ─────────────────────────────────────────────────────────

launch_claude() {
    local variant="$1"
    local dir="$2"
    local prompt="$3"

    echo "[launch] $variant → claude ($CLAUDE_MODEL)" >&2
    if $DRY_RUN; then
        echo "  DRY RUN: claude -p '...' --model $CLAUDE_MODEL in $dir" >&2
        return
    fi

    (cd "$dir" && env -u CLAUDECODE claude -p "$prompt" \
        --model "$CLAUDE_MODEL" \
        --permission-mode bypassPermissions \
        --output-format json \
        --max-turns "$MAX_TURNS" \
        --disable-slash-commands \
        --no-session-persistence \
        > "$dir/claude_output.json" 2>"$dir/claude_stderr.log") &
    LAST_PID=$!
}

launch_codex() {
    local variant="$1"
    local dir="$2"
    local prompt="$3"

    echo "[launch] $variant → codex ($CODEX_MODEL)" >&2
    if $DRY_RUN; then
        echo "  DRY RUN: codex exec --cd $dir -m $CODEX_MODEL ..." >&2
        return
    fi

    codex exec \
        --cd "$dir" \
        -m "$CODEX_MODEL" \
        -c "model_reasoning_effort=\"$CODEX_REASONING\"" \
        --dangerously-bypass-approvals-and-sandbox \
        --ephemeral \
        --json \
        --skip-git-repo-check \
        "$prompt" \
        > "$dir/codex_output.jsonl" 2>"$dir/codex_stderr.log" &
    LAST_PID=$!
}

# ─── Main execution ──────────────────────────────────────────────────────────

declare -A PIDS
LAST_PID=""
START_TIME="$(date +%s)"

for variant in "${VARIANT_LIST[@]}"; do
    variant="$(echo "$variant" | xargs)"  # trim whitespace
    dir="$(setup_sandbox "$variant")"

    case "$variant" in
        claude-no-skill)
            prompt="$(build_no_skill_prompt)"
            launch_claude "$variant" "$dir" "$prompt"
            [[ -n "$LAST_PID" ]] && PIDS["$variant"]="$LAST_PID"
            ;;
        claude-skill)
            prompt="$(build_skill_prompt)"
            launch_claude "$variant" "$dir" "$prompt"
            [[ -n "$LAST_PID" ]] && PIDS["$variant"]="$LAST_PID"
            ;;
        codex-no-skill)
            prompt="$(build_no_skill_prompt)"
            launch_codex "$variant" "$dir" "$prompt"
            [[ -n "$LAST_PID" ]] && PIDS["$LAST_PID"]="$LAST_PID"
            ;;
        codex-skill)
            prompt="$(build_skill_prompt)"
            launch_codex "$variant" "$dir" "$prompt"
            [[ -n "$LAST_PID" ]] && PIDS["$variant"]="$LAST_PID"
            ;;
        *)
            echo "Warning: unknown variant '$variant', skipping" >&2
            ;;
    esac
done

if $DRY_RUN; then
    echo ""
    echo "=== Dry run complete ==="
    echo "Sandboxes created at: $SANDBOX_ROOT"
    echo ""
    for variant in "${VARIANT_LIST[@]}"; do
        variant="$(echo "$variant" | xargs)"
        echo "  $SANDBOX_ROOT/$variant/"
        ls -la "$SANDBOX_ROOT/$variant/" 2>/dev/null | grep -v '^total' | tail -n +2 | sed 's/^/    /'
    done
    exit 0
fi

# ─── Wait for all agents ─────────────────────────────────────────────────────

echo ""
echo "=== Waiting for ${#PIDS[@]} agents ==="
FAILURES=0

for variant in "${!PIDS[@]}"; do
    pid="${PIDS[$variant]}"
    echo -n "  Waiting for $variant (PID $pid)..."
    if wait "$pid" 2>/dev/null; then
        echo " done"
    else
        echo " exited with error (may still have produced output)"
        ((FAILURES++)) || true
    fi
done

END_TIME="$(date +%s)"
ELAPSED=$((END_TIME - START_TIME))
echo ""
echo "=== All agents finished in ${ELAPSED}s ==="
echo ""

# ─── Validation ──────────────────────────────────────────────────────────────

echo "=== Validating outputs ==="
for variant in "${VARIANT_LIST[@]}"; do
    variant="$(echo "$variant" | xargs)"
    dir="$SANDBOX_ROOT/$variant"
    index="$dir/index.js"

    if [[ -f "$index" ]]; then
        lines="$(wc -l < "$index")"
        echo "  $variant: index.js exists ($lines lines)"

        # Quick run test
        echo -n "  $variant: running (${VALIDATION_TIMEOUT}s timeout)... "
        if timeout "$VALIDATION_TIMEOUT" node "$index" > "$dir/validation_stdout.log" 2>"$dir/validation_stderr.log"; then
            echo "exited cleanly"
        else
            exit_code=$?
            if [[ $exit_code -eq 124 ]]; then
                echo "timed out (good — app runs continuously)"
            else
                echo "exited with code $exit_code"
            fi
        fi
    else
        echo "  $variant: NO index.js produced"
    fi
done

# ─── Parse results ────────────────────────────────────────────────────────────

echo ""
echo "=== Generating results ==="

PARSE_SCRIPT="$SCRIPT_DIR/parse_results.py"
if [[ -f "$PARSE_SCRIPT" ]]; then
    python3 "$PARSE_SCRIPT" "$SANDBOX_ROOT" --timeout "$VALIDATION_TIMEOUT"
else
    echo "Warning: parse_results.py not found at $PARSE_SCRIPT" >&2
    echo "Skipping results generation" >&2
fi

# ─── Copy results to runs/ ───────────────────────────────────────────────────

RUNS_DIR="$SCRIPT_DIR/runs/$TIMESTAMP"
mkdir -p "$RUNS_DIR"

# Copy results and output files (not node_modules)
if [[ -f "$SANDBOX_ROOT/results.md" ]]; then
    cp "$SANDBOX_ROOT/results.md" "$RUNS_DIR/"
fi

for variant in "${VARIANT_LIST[@]}"; do
    variant="$(echo "$variant" | xargs)"
    src="$SANDBOX_ROOT/$variant"
    dst="$RUNS_DIR/$variant"
    mkdir -p "$dst"

    # Copy key files only
    for f in index.js package.json claude_output.json codex_output.jsonl \
             claude_stderr.log codex_stderr.log \
             validation_stdout.log validation_stderr.log SKILL.md; do
        [[ -f "$src/$f" ]] && cp "$src/$f" "$dst/"
    done
done

echo ""
echo "=== Complete ==="
echo "Sandbox:  $SANDBOX_ROOT"
echo "Results:  $RUNS_DIR/results.md"
echo "Elapsed:  ${ELAPSED}s"
