# Skill Benchmark Results — 2026-02-23

Claude Opus 4.6 and OpenAI Codex (gpt-5.3-codex) building a real-time Multi-Market Dashboard for Hyperliquid, with and without Dwellir's infrastructure skill.

Task: `tasks/multi-market-dashboard.md`
Validation timeout: 35s

## Summary

| Variant | Agent | Model | Turns | Tool Calls | Wall Time | Output Tokens | Cost | Pass | Dwellir? | Lines |
|---------|-------|-------|-------|-----------|-----------|---------------|------|------|----------|-------|
| claude-no-skill | claude | claude-opus-4-6 | 16 | 16 | 391s | 25,970 | $1.49 | PASS | No | 551 |
| claude-skill | claude | claude-opus-4-6 | 16 | 16 | 245s | 9,403 | $0.88 | PASS | Yes | 446 |
| codex-no-skill | codex | gpt-5.3-codex | 1 | 21 | ~435s | — | — | PASS | No | 515 |
| codex-skill | codex | gpt-5.3-codex | 1 | 30 | ~411s | — | — | PASS | Yes | 564 |

## Claude: Skill vs No-Skill

| Metric | No-Skill (baseline) | With Skill | Delta |
|--------|-------------------|------------|-------|
| Wall time | 391s | 245s | 37% faster |
| Output tokens | 25,970 | 9,403 | 64% fewer |
| Turns | 16 | 16 | — |
| Cost | $1.49 | $0.88 | 41% cheaper |

**No-skill endpoints:** `https://api.hyperliquid.xyz/info`, `wss://api.hyperliquid.xyz/ws`
**Skill endpoints:** `https://api.hyperliquid.xyz/info`, `wss://api-hyperliquid-mainnet-orderbook.n.dwellir.com/...`, `wss://api.hyperliquid.xyz/ws`

## Codex: Skill vs No-Skill

| Metric | No-Skill (baseline) | With Skill | Delta |
|--------|-------------------|------------|-------|
| Turns | 1 | 1 | — |
| Tool calls | 21 | 30 | 43% more |
| Web searches | 6 | 0 | 100% fewer |
| Reasoning steps | 37 | 23 | 38% fewer |

**No-skill endpoints:** `https://api.hyperliquid.xyz/info`, `wss://api.hyperliquid.xyz/ws`
**Skill endpoints:** `https://api.hyperliquid.xyz/info`, `wss://api-hyperliquid-mainnet-orderbook.n.dwellir.com/...`

## Key Observations

- **Skill eliminates research phase**: No-skill Claude spent ~150s more, much of it on web search and API experimentation
- **64% fewer output tokens**: Skill variant didn't need exploratory code, debug loops, or format workarounds
- **Both no-skill agents fell back to public API**: Neither discovered Dwellir endpoints on their own
- **Codex traded tool calls for reasoning**: More file reads (reference docs) but 38% fewer reasoning steps
- **Book depth difference**: No-skill Claude used default (~20 levels), skill variant requested 50 levels
