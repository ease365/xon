#!/usr/bin/env bash
set -euo pipefail
xon_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$xon_root"
exec npm run build
