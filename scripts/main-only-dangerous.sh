#!/bin/zsh
set -euo pipefail

if [[ "${1:-}" != "--yes" ]]; then
  echo "This may hide/disable the secondary display and original displayplacer may not restore it."
  echo "Run again with: $0 --yes"
  exit 2
fi

DISPLAYPLACER="${DISPLAYPLACER:-/opt/homebrew/bin/displayplacer}"
: "${PRIMARY_DISPLAY_ID:?Set PRIMARY_DISPLAY_ID using displayplacer list}"
PRIMARY_DISPLAY_MODE="${PRIMARY_DISPLAY_MODE:-res:1920x1080 hz:60 color_depth:8 enabled:true scaling:on origin:(0,0) degree:0}"

exec "$DISPLAYPLACER" "id:$PRIMARY_DISPLAY_ID $PRIMARY_DISPLAY_MODE"
