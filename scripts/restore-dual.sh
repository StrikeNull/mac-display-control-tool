#!/bin/zsh
set -euo pipefail

DISPLAYPLACER="${DISPLAYPLACER:-/opt/homebrew/bin/displayplacer}"
: "${PRIMARY_DISPLAY_ID:?Set PRIMARY_DISPLAY_ID using displayplacer list}"
: "${SECONDARY_DISPLAY_ID:?Set SECONDARY_DISPLAY_ID using displayplacer list}"
PRIMARY_DISPLAY_MODE="${PRIMARY_DISPLAY_MODE:-res:1920x1080 hz:60 color_depth:8 enabled:true scaling:on origin:(0,0) degree:0}"
SECONDARY_DISPLAY_MODE="${SECONDARY_DISPLAY_MODE:-res:1920x1080 hz:60 color_depth:8 enabled:true scaling:on origin:(1920,0) degree:0}"

exec "$DISPLAYPLACER" \
  "id:$PRIMARY_DISPLAY_ID $PRIMARY_DISPLAY_MODE" \
  "id:$SECONDARY_DISPLAY_ID $SECONDARY_DISPLAY_MODE"
