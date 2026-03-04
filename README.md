# Skills Benchmark

Sandboxed benchmark harness for measuring how infrastructure skills affect AI coding agent performance. Each agent runs in an isolated `/tmp/` directory with only a `package.json` scaffold — no source files, no `.env` files, no information leakage between variants.

Used to produce the results in [AI Coding Agents Build Better Apps with Infrastructure Skills](https://www.dwellir.com/blog/hyperliquid-skill-benchmark).

## Prerequisites

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) CLI (`claude`)
- [OpenAI Codex](https://openai.com/index/codex/) CLI (`codex`) — optional, only needed for Codex variants
- Node.js 18+
- Python 3.10+
- A [Dwellir API key](https://dashboard.dwellir.com) for skill variants

## Quick Start

```bash
# Clone the skill you want to benchmark
npx skills add https://github.com/dwellir-public/hyperliquid-skills

# Export your API key
export DWELLIR_TEST_API_KEY="your-api-key"

# Point to the skill file
export SKILL_PATH="./SKILL.md"
export REFS_DIR="./references"

# Run all 4 variants (Claude + Codex × skill/no-skill)
./bench.sh

# Run only Claude variants
./bench.sh --variants claude-no-skill,claude-skill

# Dry run to see what would execute
./bench.sh --dry-run
```

## How It Works

1. **Sandbox creation**: Each variant gets an isolated `/tmp/skill-bench-<timestamp>/<variant>/` directory containing only a `package.json`
2. **Agent launch**: Claude Code or Codex runs in the sandbox with the task prompt (and skill file for skill variants)
3. **Validation**: Generated `index.js` is run with a timeout to verify it produces output
4. **Results parsing**: `parse_results.py` extracts metrics from agent output files and generates `results.md`

## Options

```
--variants LIST        Comma-separated variant names (default: all 4)
--claude-model MODEL   Claude model to use (default: opus)
--codex-model MODEL    Codex model to use (default: gpt-5.3-codex)
--skill-path PATH      Path to SKILL.md (default: $SKILL_PATH)
--refs-dir PATH        Path to references/ directory (default: $REFS_DIR)
--api-key KEY          Dwellir API key (default: $DWELLIR_TEST_API_KEY)
--max-turns N          Max agent turns (default: 15)
--timeout N            Validation timeout in seconds (default: 35)
--dry-run              Show what would run without executing
```

## Adding Tasks

Tasks are markdown files in `tasks/`. Each describes what the agent should build. See `tasks/multi-market-dashboard.md` for the format.

## Results

Results are saved to `runs/<timestamp>/` with:
- `results.md` — summary metrics table
- `<variant>/index.js` — generated application code
- `<variant>/claude_output.json` or `codex_output.jsonl` — raw agent metrics
- `<variant>/validation_stdout.log` — captured application output

See `results/` for published benchmark results.

## Recording Demo Output

If you have `asciinema` and `agg` installed, use `record.sh` to capture animated terminal recordings of each variant's output:

```bash
# Record a single variant's app output (30 seconds)
./record.sh runs/<timestamp>/claude-skill

# Convert to GIF
agg recordings/claude-skill.cast recordings/claude-skill.gif
```

## License

MIT
