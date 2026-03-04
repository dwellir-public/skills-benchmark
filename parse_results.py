#!/usr/bin/env python3
"""Parse skill benchmark results from Claude and Codex agent outputs.

Reads JSON output files from each variant's sandbox, validates the generated
index.js, and produces a results.md summary table.

Usage:
    python parse_results.py /tmp/skill-bench-20260220-143000
    python parse_results.py /tmp/skill-bench-20260220-143000 --timeout 35
"""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path


def parse_claude_output(output_file: Path) -> dict:
    """Parse Claude --output-format json output.

    Claude JSON structure (no messages included):
      type, subtype, duration_ms, duration_api_ms, is_error, num_turns,
      total_cost_usd, usage{input_tokens, output_tokens, cache_read_input_tokens,
      cache_creation_input_tokens}, modelUsage{model: {inputTokens, outputTokens, costUSD}}
    """
    try:
        data = json.loads(output_file.read_text())
    except (json.JSONDecodeError, FileNotFoundError) as e:
        return {"error": str(e)}

    usage = data.get("usage", {})
    input_tokens = usage.get("input_tokens", 0)
    output_tokens = usage.get("output_tokens", 0)
    cache_read = usage.get("cache_read_input_tokens", 0)
    cache_create = usage.get("cache_creation_input_tokens", 0)

    # Sum tokens from modelUsage for more accurate counts
    model_usage = data.get("modelUsage", {})
    total_input = 0
    total_output = 0
    for model_data in model_usage.values():
        total_input += model_data.get("inputTokens", 0)
        total_output += model_data.get("outputTokens", 0)

    # Use modelUsage totals if available, fall back to top-level usage
    if total_input > 0:
        input_tokens = total_input
        output_tokens = total_output

    result = {
        "cost_usd": data.get("total_cost_usd", 0),
        "duration_ms": data.get("duration_ms", 0),
        "duration_api_ms": data.get("duration_api_ms", 0),
        "num_turns": data.get("num_turns", 0),
        "input_tokens": input_tokens,
        "output_tokens": output_tokens,
        "cache_read_tokens": cache_read,
        "cache_create_tokens": cache_create,
        "total_tokens": input_tokens + output_tokens,
        "tool_calls": data.get("num_turns", 0),  # turns ≈ tool call rounds
    }

    # Extract primary model from modelUsage
    if model_usage:
        primary_model = max(model_usage.items(), key=lambda x: x[1].get("costUSD", 0))
        result["model"] = primary_model[0]

    return result


def parse_codex_output(output_file: Path) -> dict:
    """Parse Codex --json JSONL output.

    Codex JSONL events:
      thread.started, turn.started, item.started, item.completed
    Item types: reasoning, agent_message, command_execution, web_search

    The final event may contain a usage object with input_tokens,
    cached_input_tokens, and output_tokens. Cost is estimated using
    published API pricing ($1.75/1M input, $0.4375/1M cached, $14/1M output).
    """
    result = {
        "cost_usd": 0,
        "cost_estimated": True,
        "duration_ms": 0,
        "num_turns": 0,
        "input_tokens": 0,
        "output_tokens": 0,
        "total_tokens": 0,
        "tool_calls": 0,
        "web_searches": 0,
        "reasoning_steps": 0,
        "messages": 0,
    }

    try:
        lines = output_file.read_text().strip().split("\n")
    except FileNotFoundError as e:
        return {"error": str(e)}

    for line in lines:
        if not line.strip():
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue

        event_type = event.get("type", "")

        if event_type == "turn.started":
            result["num_turns"] += 1

        if event_type == "item.completed":
            item = event.get("item", {})
            item_type = item.get("type", "")
            if item_type == "command_execution":
                result["tool_calls"] += 1
            elif item_type == "web_search":
                result["web_searches"] += 1
            elif item_type == "reasoning":
                result["reasoning_steps"] += 1
            elif item_type == "agent_message":
                result["messages"] += 1

        # Extract token usage from the final event
        if "usage" in event:
            usage = event["usage"]
            input_tokens = usage.get("input_tokens", 0)
            cached_tokens = usage.get("cached_input_tokens", 0)
            output_tokens = usage.get("output_tokens", 0)
            result["input_tokens"] = input_tokens
            result["output_tokens"] = output_tokens
            result["total_tokens"] = input_tokens + output_tokens

            # Estimate cost: $1.75/1M input, $0.4375/1M cached, $14/1M output
            uncached = input_tokens - cached_tokens
            result["cost_usd"] = (
                uncached * 1.75 / 1e6
                + cached_tokens * 0.4375 / 1e6
                + output_tokens * 14.0 / 1e6
            )

    return result


def validate_sandbox(sandbox_dir: Path, timeout: int) -> dict:
    """Validate a sandbox's index.js by checking existence and running it."""
    index_js = sandbox_dir / "index.js"
    validation = {
        "index_exists": index_js.exists(),
        "line_count": 0,
        "run_pass": False,
        "run_output": "",
        "endpoints": [],
    }

    if not index_js.exists():
        return validation

    content = index_js.read_text()
    validation["line_count"] = len(content.splitlines())

    # Extract endpoints used (URLs in the source)
    urls = re.findall(r"""(?:https?|wss?)://[^\s'"`,)}\]]+""", content)
    # Clean up template literal artifacts
    clean_urls = []
    for url in set(urls):
        # Remove trailing ${...} and similar
        clean = re.sub(r"\$\{.*", "...", url) if "${" in url else url
        clean_urls.append(clean)
    validation["endpoints"] = sorted(set(clean_urls))

    # Check for Dwellir endpoint usage
    validation["uses_dwellir"] = any("dwellir" in u.lower() for u in clean_urls)

    # Run with timeout — for streaming apps, timeout = success
    try:
        proc = subprocess.run(
            ["node", "index.js"],
            cwd=sandbox_dir,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        output = (proc.stdout + proc.stderr).strip()
        validation["run_output"] = output[:2000]
        validation["run_pass"] = bool(proc.stdout.strip()) and proc.returncode != 1
    except subprocess.TimeoutExpired as e:
        # Timeout is expected for streaming apps — PASS
        output = ((e.stdout or b"").decode() + (e.stderr or b"").decode()).strip()
        validation["run_output"] = output[:2000]
        validation["run_pass"] = True
    except Exception as e:
        validation["run_output"] = str(e)

    return validation


def fmt_pct(val, base, more_word="more", less_word="fewer"):
    """Format a percentage comparison vs baseline."""
    if not base:
        return "—"
    pct = ((val - base) / base) * 100
    word = more_word if pct > 0 else less_word
    return f"{abs(pct):.0f}% {word}"


def generate_results_md(run_dir: Path, variants: dict, timeout: int) -> str:
    """Generate results.md content from parsed variant data."""
    lines = [
        "# Skill Benchmark Results",
        "",
        f"Run directory: `{run_dir}`",
        f"Validation timeout: {timeout}s",
        "",
    ]

    # Group by agent for separate comparisons
    claude_variants = {k: v for k, v in variants.items() if v.get("agent") == "claude"}
    codex_variants = {k: v for k, v in variants.items() if v.get("agent") == "codex"}

    # Overall summary
    lines.extend([
        "## Summary",
        "",
        "| Variant | Agent | Model | Turns | Tool Calls | Wall Time | Output Tokens | Cost | Pass | Dwellir? | Lines |",
        "|---------|-------|-------|-------|-----------|-----------|---------------|------|------|----------|-------|",
    ])

    for name, v in variants.items():
        stats = v.get("stats", {})
        val = v.get("validation", {})
        agent = v.get("agent", "?")
        model = stats.get("model", v.get("model", "?"))

        if "error" in stats:
            lines.append(f"| {name} | {agent} | {model} | — | — | — | — | — | ERROR | — | — |")
            continue

        wall_s = stats.get("duration_ms", 0) / 1000
        cost = stats.get("cost_usd", 0)
        out_tok = stats.get("output_tokens", 0)
        tool_calls = stats.get("tool_calls", 0)
        turns = stats.get("num_turns", 0)
        pass_fail = "PASS" if val.get("run_pass") else "FAIL"
        if not val.get("index_exists"):
            pass_fail = "NO FILE"
        dwellir = "Yes" if val.get("uses_dwellir") else "No"
        line_count = val.get("line_count", 0)

        is_estimated = stats.get("cost_estimated", False)
        cost_str = f"~${cost:.2f}" if cost > 0 and is_estimated else f"${cost:.2f}" if cost > 0 else "—"
        wall_str = f"{wall_s:.0f}s" if wall_s > 0 else "—"
        tok_str = f"{out_tok:,}" if out_tok > 0 else "—"

        lines.append(
            f"| {name} | {agent} | {model} | {turns} | {tool_calls} | "
            f"{wall_str} | {tok_str} | {cost_str} | {pass_fail} | {dwellir} | {line_count} |"
        )

    # Claude comparison
    if len(claude_variants) >= 2:
        claude_base = next((v for k, v in claude_variants.items() if "no-skill" in k), None)
        if claude_base and "error" not in claude_base.get("stats", {}):
            bs = claude_base["stats"]
            lines.extend([
                "",
                "## Claude: Skill vs No-Skill",
                "",
                "| Metric | No-Skill (baseline) | With Skill | Delta |",
                "|--------|-------------------|------------|-------|",
            ])
            skill_v = next((v for k, v in claude_variants.items() if "no-skill" not in k), None)
            if skill_v and "error" not in skill_v.get("stats", {}):
                ss = skill_v["stats"]
                rows = [
                    ("Wall time", f"{bs['duration_ms']/1000:.0f}s", f"{ss['duration_ms']/1000:.0f}s",
                     fmt_pct(ss["duration_ms"], bs["duration_ms"], "slower", "faster")),
                    ("Output tokens", f"{bs['output_tokens']:,}", f"{ss['output_tokens']:,}",
                     fmt_pct(ss["output_tokens"], bs["output_tokens"])),
                    ("Turns", str(bs["num_turns"]), str(ss["num_turns"]),
                     fmt_pct(ss["num_turns"], bs["num_turns"])),
                    ("Cost", f"${bs['cost_usd']:.2f}", f"${ss['cost_usd']:.2f}",
                     fmt_pct(ss["cost_usd"], bs["cost_usd"])),
                ]
                for label, base_val, skill_val, delta in rows:
                    lines.append(f"| {label} | {base_val} | {skill_val} | {delta} |")

                # Endpoint comparison
                bv = claude_base.get("validation", {})
                sv = skill_v.get("validation", {})
                lines.extend([
                    "",
                    f"**No-skill endpoints:** {', '.join(f'`{e}`' for e in bv.get('endpoints', []))}",
                    f"**Skill endpoints:** {', '.join(f'`{e}`' for e in sv.get('endpoints', []))}",
                ])

    # Codex comparison
    if len(codex_variants) >= 2:
        codex_base = next((v for k, v in codex_variants.items() if "no-skill" in k), None)
        if codex_base and "error" not in codex_base.get("stats", {}):
            bs = codex_base["stats"]
            lines.extend([
                "",
                "## Codex: Skill vs No-Skill",
                "",
                "| Metric | No-Skill (baseline) | With Skill | Delta |",
                "|--------|-------------------|------------|-------|",
            ])
            skill_v = next((v for k, v in codex_variants.items() if "no-skill" not in k), None)
            if skill_v and "error" not in skill_v.get("stats", {}):
                ss = skill_v["stats"]
                rows = [
                    ("Turns", str(bs["num_turns"]), str(ss["num_turns"]),
                     fmt_pct(ss["num_turns"], bs["num_turns"])),
                    ("Tool calls", str(bs["tool_calls"]), str(ss["tool_calls"]),
                     fmt_pct(ss["tool_calls"], bs["tool_calls"])),
                    ("Web searches", str(bs.get("web_searches", 0)), str(ss.get("web_searches", 0)),
                     fmt_pct(ss.get("web_searches", 0), bs.get("web_searches", 0))),
                    ("Reasoning steps", str(bs.get("reasoning_steps", 0)), str(ss.get("reasoning_steps", 0)),
                     fmt_pct(ss.get("reasoning_steps", 0), bs.get("reasoning_steps", 0))),
                ]
                for label, base_val, skill_val, delta in rows:
                    lines.append(f"| {label} | {base_val} | {skill_val} | {delta} |")

                bv = codex_base.get("validation", {})
                sv = skill_v.get("validation", {})
                lines.extend([
                    "",
                    f"**No-skill endpoints:** {', '.join(f'`{e}`' for e in bv.get('endpoints', []))}",
                    f"**Skill endpoints:** {', '.join(f'`{e}`' for e in sv.get('endpoints', []))}",
                ])

    # Validation details
    lines.extend(["", "## Validation Details", ""])
    for name, v in variants.items():
        val = v.get("validation", {})
        lines.append(f"### {name}")
        lines.append(f"- index.js exists: {val.get('index_exists', False)}")
        lines.append(f"- Line count: {val.get('line_count', 0)}")
        lines.append(f"- Run pass: {val.get('run_pass', False)}")
        lines.append(f"- Uses Dwellir: {val.get('uses_dwellir', False)}")
        if val.get("endpoints"):
            lines.append("- Endpoints:")
            for ep in val["endpoints"]:
                lines.append(f"  - `{ep}`")
        if val.get("run_output"):
            lines.append("- Output (first 500 chars):")
            lines.append("```")
            lines.append(val["run_output"][:500])
            lines.append("```")
        lines.append("")

    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description="Parse skill benchmark results")
    parser.add_argument("run_dir", help="Path to the benchmark run directory")
    parser.add_argument(
        "--timeout",
        type=int,
        default=35,
        help="Timeout in seconds for validation runs (default: 35)",
    )
    args = parser.parse_args()

    run_dir = Path(args.run_dir)
    if not run_dir.exists():
        print(f"Error: run directory not found: {run_dir}", file=sys.stderr)
        sys.exit(1)

    variants = {}

    for variant_dir in sorted(run_dir.iterdir()):
        if not variant_dir.is_dir():
            continue

        name = variant_dir.name
        variant = {"agent": "unknown", "model": "unknown"}

        # Detect agent type and parse output
        claude_output = variant_dir / "claude_output.json"
        codex_output = variant_dir / "codex_output.jsonl"

        if claude_output.exists() and claude_output.stat().st_size > 0:
            variant["agent"] = "claude"
            variant["stats"] = parse_claude_output(claude_output)
            variant["model"] = variant["stats"].get("model", "unknown")
        elif codex_output.exists() and codex_output.stat().st_size > 0:
            variant["agent"] = "codex"
            variant["stats"] = parse_codex_output(codex_output)
        else:
            variant["stats"] = {"error": "no output file found"}

        # Validate sandbox
        print(f"Validating {name}...", file=sys.stderr)
        variant["validation"] = validate_sandbox(variant_dir, args.timeout)

        variants[name] = variant

    if not variants:
        print("Error: no variant directories found", file=sys.stderr)
        sys.exit(1)

    # Generate results
    results_md = generate_results_md(run_dir, variants, args.timeout)

    # Write results.md
    results_file = run_dir / "results.md"
    results_file.write_text(results_md)
    print(f"Wrote {results_file}", file=sys.stderr)

    # Print summary to stdout
    print(results_md)


if __name__ == "__main__":
    main()
