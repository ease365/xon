#!/bin/sh
# Release builds replace the repository marker. No account is assumed in source.
main() {
set -eu
umask 077
fail() { printf '%s\n' "Xon 安装失败：$*" >&2; exit 1; }
repo=${XON_REPO:-__XON_REPOSITORY__}
printf '%s\n' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$' || fail '请设置 XON_REPO=GitHub账号/仓库名，或使用 Release 中的 install.sh。'
[ "$(uname -s)" = Linux ] || fail '第一版仅支持 Debian/Ubuntu Linux x64。'
case "$(uname -m)" in x86_64|amd64) ;; *) fail '第一版仅支持 x64。' ;; esac
for tool in curl tar gzip mktemp grep; do command -v "$tool" >/dev/null 2>&1 || fail "缺少 $tool"; done
if command -v sha256sum >/dev/null 2>&1; then checksum() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then checksum() { shasum -a 256 "$1" | cut -d' ' -f1; }
else fail '缺少 sha256sum 或 shasum。'; fi
version=${XON_VERSION:-latest}
transfer() { curl -fSL --write-out '\n下载统计：已接收 %{size_download} 字节，平均速度 %{speed_download} 字节/秒，耗时 %{time_total} 秒。\n' "$@"; }
download() { transfer --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 600 --retry 2 "$1" -o "$2"; }
if [ "$version" = latest ]; then
  location=$(curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 15 --max-time 60 -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || fail '尚无可下载的正式版本或网络不可达；安装测试版请显式设置 XON_VERSION，例如 XON_VERSION=0.0.1-alpha.1。'
  version=${location##*/}
else
  case "$version" in v*) ;; *) version="v$version" ;; esac
fi
printf '%s\n' "$version" | grep -Eq '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*)?$' || fail '版本号无效。'
base="https://github.com/$repo/releases/download/$version"
# Loopback-only fixture transport; real downloads always require HTTPS.
if [ "${XON_INSTALL_TESTING:-}" = 1 ] && [ -n "${XON_TEST_RELEASE_BASE:-}" ]; then
  case "$XON_TEST_RELEASE_BASE" in http://127.0.0.1:*) base=$XON_TEST_RELEASE_BASE; download() { transfer --max-time 30 "$1" -o "$2"; } ;; *) fail '测试下载仅允许 loopback。' ;; esac
fi
temp=$(mktemp -d)
trap 'rm -rf "$temp"' 0
trap 'exit 1' 1 2 15
asset=xon-server-linux-x64.tar.gz
printf '%s\n' "正在下载 Xon $version 安装包…" '下方显示完成百分比、已下载大小、平均/当前速度及预计剩余时间；连接和重试期间可能暂时没有数据。'
download "$base/$asset" "$temp/$asset" || fail '安装包下载失败。'
printf '%s\n' '安装包下载完成。' '正在下载 SHA-256 校验文件…'
download "$base/$asset.sha256" "$temp/checksum" || fail '缺少校验文件，未安装。'
printf '%s\n' '正在校验安装包…'
expected=$(cut -d' ' -f1 "$temp/checksum")
printf '%s\n' "$expected" | grep -Eq '^[0-9a-fA-F]{64}$' || fail '校验文件格式无效。'
[ "$(checksum "$temp/$asset")" = "$expected" ] || fail 'SHA-256 不匹配，保留原安装。'
printf '%s\n' 'SHA-256 校验通过，正在解压安装包…'
tar -tzf "$temp/$asset" > "$temp/entries" || fail '安装包无法读取。'
if grep -Eq '(^/|(^|/)\.\.(/|$))' "$temp/entries" || grep -Ev '^xon(/|$)' "$temp/entries" | grep -q .; then fail '安装包包含越界路径。'; fi
mkdir "$temp/unpack"
tar -xzf "$temp/$asset" --no-same-owner -C "$temp/unpack" || fail '解包失败。'
candidate="$temp/unpack/xon"
[ -x "$candidate/runtime/bin/node" ] && [ -f "$candidate/scripts/install-release.mjs" ] || fail '安装包不完整。'
printf '%s\n' '正在检查运行环境并安装 Xon…'
"$candidate/runtime/bin/node" --version >/dev/null 2>&1 || fail '自带运行时无法运行；需要兼容的 Debian/Ubuntu x64（glibc）系统，原安装未改动。'
"$candidate/runtime/bin/node" "$candidate/scripts/install-release.mjs" "$candidate" "$repo" "$version" "$expected"
}

# Wait for the complete script before doing any work when invoked as curl | sh.
main "$@"
