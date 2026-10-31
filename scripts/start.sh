#!/usr/bin/env bash
set -euo pipefail
# Starts an idle Server or restarts the verified script-managed Server under one lock.
xon_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
xon_node="${XON_NODE_BIN:-}"
if [ -z "$xon_node" ]; then
  xon_node=$(command -v node || true)
fi
if [ -z "$xon_node" ] && [ -x "$HOME/.local/bin/node" ]; then
  xon_node="$HOME/.local/bin/node"
fi
if [ -z "$xon_node" ]; then
  echo '找不到 Node.js。请安装 Node 22.16+，或设置 XON_NODE_BIN。' >&2
  exit 1
fi
exec "$xon_node" "$xon_root/scripts/server-process.mjs" start "$@"
