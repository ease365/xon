#!/bin/sh
# Release builds replace the repository marker. No account is assumed in source.
main() {
set -eu
umask 077
color='' reset=''
if [ -t 1 ] && [ "${TERM:-}" != dumb ] && [ -z "${NO_COLOR+x}" ]; then color=$(printf '\033[36m'); reset=$(printf '\033[0m'); fi
say() { printf '%s\n' "$*"; }
step() { printf '\n%s◆ %s%s\n' "$color" "$*" "$reset"; }
ok() { printf '✓ %s\n' "$*"; }
fail() { printf '%s\n' "Xon 安装失败：$*" >&2; exit 1; }
printf '\n%s────────────────────────────────────────────────────────────%s\n' "$color" "$reset"
say '  Xon Server · 安装向导'
say '  连接持续运行的云服务器或开发机，让 Agent 随时可用。'
printf '%s────────────────────────────────────────────────────────────%s\n' "$color" "$reset"
repo=${XON_REPO:-__XON_REPOSITORY__}
printf '%s\n' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$' || fail '请设置 XON_REPO=GitHub账号/仓库名，或使用 Release 中的 install.sh。'
step '1/4 检查安装环境'
[ "$(uname -s)" = Linux ] || fail '目前支持 Debian/Ubuntu Linux x64。'
case "$(uname -m)" in x86_64|amd64) ;; *) fail '目前仅支持 x64。' ;; esac
ok 'Linux x64'
for tool in curl tar gzip mktemp grep cut rm mkdir readlink dirname awk wc sleep cat; do command -v "$tool" >/dev/null 2>&1 || fail "缺少 $tool，请先通过系统包管理器安装。"; done
ok '下载与解包工具已就绪（curl、tar、gzip、coreutils）'
if command -v sha256sum >/dev/null 2>&1; then checksum() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then checksum() { shasum -a 256 "$1" | cut -d' ' -f1; }
else fail '缺少 sha256sum 或 shasum。'; fi
ok 'SHA-256 校验工具已就绪'
if command -v openssl >/dev/null 2>&1; then ok 'OpenSSL 已找到（首次配置证书时使用）'; else say '○ 未找到 OpenSSL；首次 setup 前请通过系统包管理器安装。'; fi
version=${XON_VERSION:-latest}
download_progress() {
  [ -n "$download_label" ] || return 0
  download_bytes=0
  if [ -f "$download_destination" ]; then download_bytes=$(wc -c < "$download_destination"); fi
  download_line=$(LC_ALL=C awk -v label="$download_label" -v bytes="$download_bytes" -v state="$1" '
    /^HTTP\// { total=0 }
    tolower($1)=="content-length:" { total=$2+0 }
    END {
      percent="--%"
      if (total>0) { n=int(bytes/total*100); if(n>99)n=99; percent=n "%" }
      if(state=="complete")percent="100%"
      printf "下载 %s  %.1f MB · %s%s", label, bytes/1000000, percent, state=="failed"?"（失败）":""
    }' "$download_headers")
  if [ "$download_interactive" = 1 ]; then printf '\r\033[2K%s' "$download_line"; else printf '%s' "$download_line"; fi
  if [ "$1" != running ]; then printf '\n'; fi
}
download() {
  download_destination=$2 download_label=${3:-}
  download_headers="$2.headers" download_errors="$2.errors" download_interactive=0
  if [ -t 1 ] && [ "${TERM:-}" != dumb ]; then download_interactive=1; fi
  : > "$download_headers"
  if [ "${XON_INSTALL_TESTING:-}" = 1 ] && [ -n "${XON_TEST_RELEASE_BASE:-}" ]; then
    curl -fsSL --max-time 30 --dump-header "$download_headers" "$1" -o "$2" 2> "$download_errors" &
  else
    curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 600 --retry 2 --dump-header "$download_headers" "$1" -o "$2" 2> "$download_errors" &
  fi
  download_pid=$!
  while kill -0 "$download_pid" 2>/dev/null; do
    if [ "$download_interactive" = 1 ]; then download_progress running; fi
    sleep 0.2
  done
  if wait "$download_pid"; then download_status=0; else download_status=$?; fi
  download_pid=''
  if [ "$download_status" = 0 ]; then download_progress complete; else download_progress failed; cat "$download_errors" >&2; fi
  rm -f "$download_headers" "$download_errors"
  return "$download_status"
}
if [ "$version" = latest ]; then
  location=$(curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 15 --max-time 60 -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || fail '尚无可下载的正式版本或网络不可达；安装测试版请显式设置 XON_VERSION。'
  case "$location" in "https://github.com/$repo/releases/tag/v"*) version=${location##*/} ;; *) fail '尚无可下载的正式版本；请在 Releases 选择已发布测试版，并显式设置 XON_VERSION。' ;; esac
else
  case "$version" in v*) ;; *) version="v$version" ;; esac
fi
printf '%s\n' "$version" | grep -Eq '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*)?$' || fail '版本号无效。'
base="https://github.com/$repo/releases/download/$version"
# Loopback-only fixture transport; real downloads always require HTTPS.
if [ "${XON_INSTALL_TESTING:-}" = 1 ] && [ -n "${XON_TEST_RELEASE_BASE:-}" ]; then
  case "$XON_TEST_RELEASE_BASE" in http://127.0.0.1:*) base=$XON_TEST_RELEASE_BASE ;; *) fail '测试下载仅允许 loopback。' ;; esac
fi
temp=$(mktemp -d)
trap 'if [ -n "${download_pid:-}" ]; then kill "$download_pid" 2>/dev/null || :; wait "$download_pid" 2>/dev/null || :; fi; rm -rf "$temp"' 0
trap 'exit 1' 1 2 15
asset=xon-server-linux-x64.tar.gz
step "2/4 下载 Xon $version"
download "$base/$asset" "$temp/$asset" 'Xon Server' || fail '安装包下载失败。'
download "$base/$asset.sha256" "$temp/checksum" || fail '缺少校验文件，未安装。'
say '正在校验安装包…'
expected=$(cut -d' ' -f1 "$temp/checksum")
printf '%s\n' "$expected" | grep -Eq '^[0-9a-fA-F]{64}$' || fail '校验文件格式无效。'
[ "$(checksum "$temp/$asset")" = "$expected" ] || fail 'SHA-256 不匹配，保留原安装。'
say 'SHA-256 校验通过，正在解压安装包…'
tar -tzf "$temp/$asset" > "$temp/entries" || fail '安装包无法读取。'
if grep -Eq '(^/|(^|/)\.\.(/|$))' "$temp/entries" || grep -Ev '^xon(/|$)' "$temp/entries" | grep -q .; then fail '安装包包含越界路径。'; fi
mkdir "$temp/unpack"
tar -xzf "$temp/$asset" --no-same-owner -C "$temp/unpack" || fail '解包失败。'
candidate="$temp/unpack/xon"
[ -f "$candidate/scripts/install-release.mjs" ] || fail '安装包不完整。'
step '3/4 准备 Node.js 运行环境'
if [ -x "$candidate/runtime/bin/node" ]; then
  "$candidate/runtime/bin/node" --version >/dev/null 2>&1 || fail '包内运行时与当前系统不兼容。'
  ok '复用完整发布包自带的 Node.js'
else
  [ -f "$candidate/scripts/xon/runtime.mjs" ] || fail '安装包缺少运行时引导模块。'
  chosen=''
  system_node=$(command -v node || true)
  if [ -n "$system_node" ]; then
    chosen=$("$system_node" "$candidate/scripts/xon/runtime.mjs" check 2>/dev/null) || chosen=''
    if [ -n "$chosen" ]; then
      case "$chosen" in
        "${XON_INSTALL_DIR:-$HOME/.local/share/xon}/releases/"*) ok "复用已有 Xon 运行时（$("$chosen" --version)）。" ;;
        *) ok "系统 Node.js 可用（$("$chosen" --version)），无需下载。" ;;
      esac
    else say '○ 系统 Node.js 不兼容，将检查已缓存运行时。'; fi
  else say '○ 未找到系统 Node.js，将检查已缓存运行时。'; fi
  cached_node="${XON_INSTALL_DIR:-$HOME/.local/share/xon}/current/runtime/bin/node"
  if [ -z "$chosen" ] && [ -x "$cached_node" ]; then
    chosen=$("$cached_node" "$candidate/scripts/xon/runtime.mjs" check 2>/dev/null) || chosen=''
    if [ -n "$chosen" ]; then ok "复用已有 Xon 运行时（$("$chosen" --version)）。"; fi
  fi
  if [ -n "$chosen" ]; then
    "$chosen" "$candidate/scripts/xon/runtime.mjs" link "$candidate/runtime/bin/node" || fail '运行时关联失败。'
  else
    runtime_asset=xon-node-linux-x64.tar.gz
    download "$base/$runtime_asset" "$temp/$runtime_asset" 'Node.js' || fail 'Node.js 下载失败。'
    download "$base/$runtime_asset.sha256" "$temp/node.sha256" || fail '缺少 Node.js 校验文件。'
    node_expected=$(cut -d' ' -f1 "$temp/node.sha256")
    printf '%s\n' "$node_expected" | grep -Eq '^[0-9a-fA-F]{64}$' || fail 'Node.js 校验文件无效。'
    [ "$(checksum "$temp/$runtime_asset")" = "$node_expected" ] || fail 'Node.js SHA-256 不匹配。'
    tar -tzf "$temp/$runtime_asset" > "$temp/runtime-entries" || fail 'Node.js 压缩包无效。'
    if grep -Eq '(^/|(^|/)\.\.(/|$))' "$temp/runtime-entries" || grep -Ev '^runtime(/|$)' "$temp/runtime-entries" | grep -q .; then fail 'Node.js 压缩包包含越界路径。'; fi
    tar -xzf "$temp/$runtime_asset" --no-same-owner -C "$candidate" || fail 'Node.js 解包失败。'
    "$candidate/runtime/bin/node" "$candidate/scripts/xon/runtime.mjs" verify-archive "$candidate" "$node_expected" || fail 'Node.js 与发布声明不匹配。'
    ok 'Node.js 下载、校验完成。'
  fi
fi
step '4/4 校验并安装 Xon'
say '正在检查运行环境并安装 Xon…'
"$candidate/runtime/bin/node" "$candidate/scripts/install-release.mjs" "$candidate" "$repo" "$version" "$expected"
}

# Wait for the complete script before doing any work when invoked as curl | sh.
main "$@"
