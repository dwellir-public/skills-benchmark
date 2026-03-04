#!/usr/bin/env bash
#
# bench-cli-comparison.sh — Multi-agent CLI comparison benchmark
#
# Compares agent performance across 4 configurations x 2 agents (8 variants):
#   1. baseline      — no skill, no CLI mention
#   2. skill-v1      — original SKILL.md (without CLI section)
#   3. skill-v2      — updated SKILL.md (with CLI section)
#   4. cli-only      — no skill file, but told to use Dwellir CLI
#
# Each configuration runs on both Claude Code and OpenAI Codex.
#
# Usage:
#   ./bench-cli-comparison.sh                           # all 8 variants
#   ./bench-cli-comparison.sh --agents claude            # Claude only (4 variants)
#   ./bench-cli-comparison.sh --agents codex             # Codex only (4 variants)
#   ./bench-cli-comparison.sh --configs baseline,skill-v2 # subset of configs
#   ./bench-cli-comparison.sh --dry-run                  # show what would run
#   ./bench-cli-comparison.sh --claude-model sonnet      # override Claude model
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TASK_FILE="$SCRIPT_DIR/tasks/multi-market-dashboard.md"
SKILL_V1="$SCRIPT_DIR/skills/skill-v1.md"
SKILL_V2="$SCRIPT_DIR/skills/skill-v2.md"
REFS_DIR="${REFS_DIR:-}"
CLAUDE_MODEL="opus"
CODEX_MODEL="gpt-5.3-codex"
CODEX_REASONING="high"
ALL_CONFIGS="baseline,skill-v1,skill-v2,cli-only"
CONFIGS="$ALL_CONFIGS"
AGENTS="claude,codex"
VALIDATION_TIMEOUT=35
DRY_RUN=false
API_KEY="${DWELLIR_TEST_API_KEY:-}"
MAX_TURNS=15

while [[ $# -gt 0 ]]; do
    case "$1" in
        --claude-model)    CLAUDE_MODEL="$2"; shift 2 ;;
        --codex-model)     CODEX_MODEL="$2"; shift 2 ;;
        --codex-reasoning) CODEX_REASONING="$2"; shift 2 ;;
        --configs)         CONFIGS="$2"; shift 2 ;;
        --agents)          AGENTS="$2"; shift 2 ;;
        --refs-dir)        REFS_DIR="$2"; shift 2 ;;
        --api-key)         API_KEY="$2"; shift 2 ;;
        --timeout)         VALIDATION_TIMEOUT="$2"; shift 2 ;;
        --max-turns)       MAX_TURNS="$2"; shift 2 ;;
        --dry-run)         DRY_RUN=true; shift ;;
        --help|-h)
            sed -n '2,/^$/p' "$0" | sed 's/^# \?//'
            exit 0
            ;;
        *)
            if [[ -f "$1" ]]; then TASK_FILE="$1"
            elif [[ -f "$SCRIPT_DIR/$1" ]]; then TASK_FILE="$SCRIPT_DIR/$1"
            else echo "Error: unknown argument: $1" >&2; exit 1; fi
            shift ;;
    esac
done

# ─── Validation ──────────────────────────────────────────────────────────────

if [[ ! -f "$TASK_FILE" ]]; then
    echo "Error: task file not found: $TASK_FILE" >&2; exit 1
fi

TASK_DESCRIPTION="$(cat "$TASK_FILE")"
TASK_NAME="$(basename "$TASK_FILE" .md)"

IFS=',' read -ra CONFIG_LIST <<< "$CONFIGS"
IFS=',' read -ra AGENT_LIST <<< "$AGENTS"

# Build full variant list: agent-config for each combination
VARIANT_LIST=()
for agent in "${AGENT_LIST[@]}"; do
    agent="$(echo "$agent" | xargs)"
    for config in "${CONFIG_LIST[@]}"; do
        config="$(echo "$config" | xargs)"
        VARIANT_LIST+=("${agent}-${config}")
    done
done

# Check API key for non-baseline variants
for config in "${CONFIG_LIST[@]}"; do
    config="$(echo "$config" | xargs)"
    if [[ "$config" != "baseline" && -z "$API_KEY" ]]; then
        echo "Error: DWELLIR_TEST_API_KEY not set (needed for $config)" >&2
        exit 1
    fi
done

# Check skill files exist
for config in "${CONFIG_LIST[@]}"; do
    config="$(echo "$config" | xargs)"
    case "$config" in
        skill-v1) [[ -f "$SKILL_V1" ]] || { echo "Error: $SKILL_V1 not found" >&2; exit 1; } ;;
        skill-v2) [[ -f "$SKILL_V2" ]] || { echo "Error: $SKILL_V2 not found" >&2; exit 1; } ;;
    esac
done

# Check CLI is available for cli-only config
for config in "${CONFIG_LIST[@]}"; do
    config="$(echo "$config" | xargs)"
    if [[ "$config" == "cli-only" ]] && ! command -v dwellir &>/dev/null; then
        echo "Error: dwellir CLI not found in PATH (needed for cli-only)" >&2
        exit 1
    fi
done

# Check agent CLIs exist
for agent in "${AGENT_LIST[@]}"; do
    agent="$(echo "$agent" | xargs)"
    case "$agent" in
        claude) command -v claude &>/dev/null || { echo "Error: claude not found in PATH" >&2; exit 1; } ;;
        codex)  command -v codex &>/dev/null || { echo "Error: codex not found in PATH" >&2; exit 1; } ;;
    esac
done
command -v node &>/dev/null || { echo "Error: node not found in PATH" >&2; exit 1; }

# ─── Create sandbox root ─────────────────────────────────────────────────────

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
SANDBOX_ROOT="/tmp/skill-bench-cli-$TIMESTAMP"
mkdir -p "$SANDBOX_ROOT"

echo "=== CLI Comparison Benchmark ==="
echo "Task:       $TASK_NAME"
echo "Sandbox:    $SANDBOX_ROOT"
echo "Agents:     $AGENTS"
echo "Claude:     $CLAUDE_MODEL"
echo "Codex:      $CODEX_MODEL (reasoning: $CODEX_REASONING)"
echo "Configs:    $CONFIGS"
echo "Variants:   ${VARIANT_LIST[*]}"
echo "Max turns:  $MAX_TURNS"
echo "Timeout:    ${VALIDATION_TIMEOUT}s"
echo ""

# ─── Prompt builders ──────────────────────────────────────────────────────────

build_baseline_prompt() {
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
    local skill_file="$1"
    local skill_content
    skill_content="$(cat "$skill_file")"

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

build_cli_only_prompt() {
    cat <<PROMPT
You are building a Node.js application.

API key for Dwellir: $API_KEY

You have access to the Dwellir CLI tool (\`dwellir\`) which is already installed. Use it to:
- Find Hyperliquid endpoint URLs: \`dwellir endpoints search hyperliquid\`
- Read Hyperliquid documentation: \`dwellir docs search hyperliquid\`
- Get specific doc pages: \`dwellir docs get hyperliquid/info-endpoint\`
- List your API keys: \`dwellir keys list\`
- Check usage: \`dwellir usage summary\`

Run these CLI commands to discover the infrastructure available to you before writing code.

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

    git init -q "$dir"
    cat > "$dir/package.json" <<'PKG'
{
  "name": "skill-benchmark",
  "version": "1.0.0",
  "private": true
}
PKG
    git -C "$dir" add -A && git -C "$dir" commit -q -m "init" --allow-empty

    echo "$dir"
}

add_skill_to_sandbox() {
    local dir="$1"
    local skill_file="$2"

    cp "$skill_file" "$dir/SKILL.md"
    if [[ -n "$REFS_DIR" && -d "$REFS_DIR" ]]; then
        cp -r "$REFS_DIR" "$dir/references"
    fi
    git -C "$dir" add -A && git -C "$dir" commit -q -m "add skill docs"
}

# ─── Launch functions ─────────────────────────────────────────────────────────

launch_claude() {
    local variant="$1"
    local dir="$2"
    local prompt="$3"

    echo "[launch] $variant -> claude ($CLAUDE_MODEL)" >&2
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

    echo "[launch] $variant -> codex ($CODEX_MODEL)" >&2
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

# ─── Helpers ──────────────────────────────────────────────────────────────────

setup_and_launch_variant() {
    local variant="$1"
    local agent="${variant%%-*}"
    local config="${variant#*-}"

    dir="$(setup_sandbox "$variant")"

    # Build prompt based on config
    local prompt
    case "$config" in
        baseline)
            prompt="$(build_baseline_prompt)"
            ;;
        skill-v1)
            add_skill_to_sandbox "$dir" "$SKILL_V1"
            prompt="$(build_skill_prompt "$SKILL_V1")"
            ;;
        skill-v2)
            add_skill_to_sandbox "$dir" "$SKILL_V2"
            prompt="$(build_skill_prompt "$SKILL_V2")"
            ;;
        cli-only)
            prompt="$(build_cli_only_prompt)"
            ;;
        *)
            echo "Warning: unknown config '$config' in variant '$variant', skipping" >&2
            return 1
            ;;
    esac

    # Launch with the appropriate agent
    case "$agent" in
        claude)
            launch_claude "$variant" "$dir" "$prompt"
            ;;
        codex)
            launch_codex "$variant" "$dir" "$prompt"
            ;;
        *)
            echo "Warning: unknown agent '$agent' in variant '$variant', skipping" >&2
            return 1
            ;;
    esac
}

wait_for_batch() {
    local -n batch_pids=$1
    local failures=0

    echo ""
    echo "=== Waiting for ${#batch_pids[@]} agents ==="

    for variant in "${!batch_pids[@]}"; do
        pid="${batch_pids[$variant]}"
        echo -n "  Waiting for $variant (PID $pid)..."
        if wait "$pid" 2>/dev/null; then
            echo " done"
        else
            echo " exited with error (may still have produced output)"
            ((failures++)) || true
        fi
    done

    return "$failures"
}

# ─── Main execution ──────────────────────────────────────────────────────────
#
# Agents are launched in batches grouped by agent type to avoid resource
# contention. Within each batch, variants run in parallel.

START_TIME="$(date +%s)"

# Group variants by agent type
declare -a CLAUDE_VARIANTS=()
declare -a CODEX_VARIANTS=()

for variant in "${VARIANT_LIST[@]}"; do
    agent="${variant%%-*}"
    case "$agent" in
        claude) CLAUDE_VARIANTS+=("$variant") ;;
        codex)  CODEX_VARIANTS+=("$variant") ;;
    esac
done

# Dry-run: set up sandboxes and exit
if $DRY_RUN; then
    for variant in "${VARIANT_LIST[@]}"; do
        setup_and_launch_variant "$variant"
    done
    echo ""
    echo "=== Dry run complete ==="
    echo "Sandboxes created at: $SANDBOX_ROOT"
    echo ""
    for variant in "${VARIANT_LIST[@]}"; do
        echo "  $SANDBOX_ROOT/$variant/"
        ls -la "$SANDBOX_ROOT/$variant/" 2>/dev/null | grep -v '^total' | tail -n +2 | sed 's/^/    /'
    done
    exit 0
fi

TOTAL_FAILURES=0

# Batch 1: Claude variants
if [[ ${#CLAUDE_VARIANTS[@]} -gt 0 ]]; then
    echo ""
    echo "=== Batch 1: Claude variants (${#CLAUDE_VARIANTS[@]}) ==="
    declare -A CLAUDE_PIDS=()

    for variant in "${CLAUDE_VARIANTS[@]}"; do
        LAST_PID=""
        setup_and_launch_variant "$variant"
        [[ -n "$LAST_PID" ]] && CLAUDE_PIDS["$variant"]="$LAST_PID"
    done

    wait_for_batch CLAUDE_PIDS || ((TOTAL_FAILURES += $?)) || true
    unset CLAUDE_PIDS
fi

# Batch 2: Codex variants
if [[ ${#CODEX_VARIANTS[@]} -gt 0 ]]; then
    echo ""
    echo "=== Batch 2: Codex variants (${#CODEX_VARIANTS[@]}) ==="
    declare -A CODEX_PIDS=()

    for variant in "${CODEX_VARIANTS[@]}"; do
        LAST_PID=""
        setup_and_launch_variant "$variant"
        [[ -n "$LAST_PID" ]] && CODEX_PIDS["$variant"]="$LAST_PID"
    done

    wait_for_batch CODEX_PIDS || ((TOTAL_FAILURES += $?)) || true
    unset CODEX_PIDS
fi

END_TIME="$(date +%s)"
ELAPSED=$((END_TIME - START_TIME))
echo ""
echo "=== All agents finished in ${ELAPSED}s ($TOTAL_FAILURES failures) ==="
echo ""

# ─── Validation ──────────────────────────────────────────────────────────────

echo "=== Validating outputs ==="
for variant in "${VARIANT_LIST[@]}"; do
    dir="$SANDBOX_ROOT/$variant"
    index="$dir/index.js"

    if [[ -f "$index" ]]; then
        lines="$(wc -l < "$index")"
        echo "  $variant: index.js exists ($lines lines)"

        echo -n "  $variant: running (${VALIDATION_TIMEOUT}s timeout)... "
        if timeout "$VALIDATION_TIMEOUT" node "$index" > "$dir/validation_stdout.log" 2>"$dir/validation_stderr.log"; then
            echo "exited cleanly"
        else
            exit_code=$?
            if [[ $exit_code -eq 124 ]]; then
                echo "timed out (good - app runs continuously)"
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
fi

# ─── Copy results to runs/ ───────────────────────────────────────────────────

RUNS_DIR="$SCRIPT_DIR/runs/cli-$TIMESTAMP"
mkdir -p "$RUNS_DIR"

if [[ -f "$SANDBOX_ROOT/results.md" ]]; then
    cp "$SANDBOX_ROOT/results.md" "$RUNS_DIR/"
fi

for variant in "${VARIANT_LIST[@]}"; do
    src="$SANDBOX_ROOT/$variant"
    dst="$RUNS_DIR/$variant"
    mkdir -p "$dst"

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
