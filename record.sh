#!/usr/bin/env bash
#
# record.sh — Record terminal output from benchmark apps
#
# Runs a variant's generated index.js and captures output as:
#   1. Plain text log (always)
#   2. asciinema recording (if asciinema is available and running in a TTY)
#   3. GIF via agg (if agg is available and asciinema recording exists)
#
# Usage:
#   ./record.sh runs/20260223-113633/claude-skill          # record one variant
#   ./record.sh runs/20260223-113633/claude-skill --duration 60  # custom duration
#   ./record.sh runs/20260223-113633/claude-skill --gif     # also generate GIF
#
set -euo pipefail

DURATION=30
GENERATE_GIF=false
VARIANT_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --duration)    DURATION="$2"; shift 2 ;;
        --gif)         GENERATE_GIF=true; shift ;;
        --help|-h)
            sed -n '2,/^$/p' "$0" | sed 's/^# \?//'
            exit 0
            ;;
        *)
            VARIANT_DIR="$1"; shift ;;
    esac
done

if [[ -z "$VARIANT_DIR" ]]; then
    echo "Usage: $0 <variant-dir> [--duration N] [--gif]" >&2
    echo "Example: $0 runs/20260223-113633/claude-skill" >&2
    exit 1
fi

if [[ ! -f "$VARIANT_DIR/index.js" ]]; then
    echo "Error: no index.js found in $VARIANT_DIR" >&2
    exit 1
fi

# Install dependencies if needed
if [[ -f "$VARIANT_DIR/package.json" ]] && [[ ! -d "$VARIANT_DIR/node_modules" ]]; then
    echo "Installing dependencies..."
    (cd "$VARIANT_DIR" && npm install --silent 2>/dev/null) || true
fi

VARIANT_NAME="$(basename "$VARIANT_DIR")"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RECORDINGS_DIR="$SCRIPT_DIR/recordings"
mkdir -p "$RECORDINGS_DIR"

echo "=== Recording $VARIANT_NAME ==="
echo "Duration: ${DURATION}s"
echo ""

# Always capture plain text output
TEXT_LOG="$RECORDINGS_DIR/${VARIANT_NAME}.log"
echo "Capturing text output to $TEXT_LOG..."
timeout "$DURATION" node "$VARIANT_DIR/index.js" > "$TEXT_LOG" 2>&1 || true
echo "  Captured $(wc -l < "$TEXT_LOG") lines"

# Try asciinema if available
CAST_FILE="$RECORDINGS_DIR/${VARIANT_NAME}.cast"
if command -v asciinema &>/dev/null; then
    if [[ -t 0 ]]; then
        echo ""
        echo "Recording asciinema session to $CAST_FILE..."
        asciinema rec \
            --title "$VARIANT_NAME — Hyperliquid Dashboard" \
            --command "timeout $DURATION node $VARIANT_DIR/index.js; echo '--- Recording complete ---'" \
            --overwrite \
            "$CAST_FILE"
        echo "  Recorded $(wc -l < "$CAST_FILE") events"

        # Generate GIF if requested and agg is available
        if $GENERATE_GIF && command -v agg &>/dev/null; then
            GIF_FILE="$RECORDINGS_DIR/${VARIANT_NAME}.gif"
            echo ""
            echo "Generating GIF to $GIF_FILE..."
            agg --font-size 14 --speed 2 "$CAST_FILE" "$GIF_FILE"
            echo "  GIF size: $(du -h "$GIF_FILE" | cut -f1)"
        elif $GENERATE_GIF; then
            echo ""
            echo "agg not found — install it to generate GIFs:"
            echo "  yay -S asciinema-agg"
        fi
    else
        echo ""
        echo "Not a TTY — skipping asciinema recording"
        echo "Run this script directly in a terminal for animated recordings"
    fi
else
    echo ""
    echo "asciinema not found — install it for animated recordings:"
    echo "  yay -S asciinema"
fi

echo ""
echo "=== Done ==="
echo "Text log:  $TEXT_LOG"
[[ -f "$CAST_FILE" ]] && echo "Cast file: $CAST_FILE"
[[ -f "$GIF_FILE" ]] 2>/dev/null && echo "GIF file:  $GIF_FILE"
