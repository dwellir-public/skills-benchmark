# Multi-Market Dashboard — Hyperliquid

Build a real-time Multi-Market Dashboard for Hyperliquid.

## Requirements

### Market Discovery
- Fetch available markets from Hyperliquid:
  - `perpDexs` — perpetual DEX metadata
  - `spotMetaAndAssetCtxs` — spot market metadata + current context
  - `metaAndAssetCtxs` — perp metadata + current context

### WebSocket Streaming
- Connect to Hyperliquid WebSocket for real-time order book data
- Subscribe to `l2Book` updates for 4 markets simultaneously:
  1. **BTC-PERP** — Bitcoin perpetual
  2. **ETH-PERP** — Ethereum perpetual
  3. **HIP-3 coin** — pick the highest-volume HIP-3 perp (discover via meta query)
  4. **Spot** — pick the highest-volume spot pair (discover via spotMeta query)
- Request deep book levels (at least 50 levels per side)

### Per-Market Analytics
For each book update, compute and track:
- **Mid price** — volume-weighted mid from top 5 levels
- **Spread** — in basis points
- **Liquidity** — total USD notional within 50bps of mid, both sides
- **Order book imbalance** — bid size / ask size ratio across all levels

### Cross-Market Divergence Detection
- Track BTC-PERP vs ETH-PERP spread ratio over time
- When the ratio deviates more than 2 standard deviations from its 5-minute rolling mean, print a DIVERGENCE ALERT with the z-score

### Dashboard Output
- Every 30 seconds, print a formatted table showing all 4 markets:
  - Market name, mid price, spread (bps), liquidity ($), imbalance ratio
  - 30s price change (%), 30s volume estimate
- Print divergence alerts inline when triggered

### Constraints
- Must run continuously (don't exit)
- Write a single `index.js` file
- Install any needed npm packages using `npm install`
- Handle WebSocket reconnection gracefully
