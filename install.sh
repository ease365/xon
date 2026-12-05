#!/bin/sh
# Release builds set the default to the repository that produced the release.
main() {
set -eu
umask 077
color='' success='' error='' reset=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  # Match the version of this palette used after Node.js is available.
  case "${COLORTERM:-}:${TERM:-}" in
    truecolor:*|24bit:*|*:*direct|*:*truecolor|*:*24bit)
      color=$(printf '\033[38;2;121;169;255m')
      success=$(printf '\033[38;2;126;231;135m')
      error=$(printf '\033[38;2;255;123;114m')
      ;;
    *:*256color*)
      color=$(printf '\033[38;5;75m'); success=$(printf '\033[38;5;114m'); error=$(printf '\033[38;5;209m')
      ;;
    *) color=$(printf '\033[34m'); success=$(printf '\033[32m'); error=$(printf '\033[31m') ;;
  esac
  reset=$(printf '\033[0m')
fi
columns=80
if [ -t 1 ]; then
  columns=${COLUMNS:-80}
  # Preserve the output terminal while command substitution captures stty's stdout.
  { terminal_size=$(stty size 2>/dev/null <&3 || stty size 2>/dev/null </dev/tty || :); } 3<&1
  case "${terminal_size##* }" in
    ''|0|*[!0-9]*) ;;
    *) columns=${terminal_size##* } ;;
  esac
fi
case "$columns" in [1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;; *) columns=80 ;; esac
divider_width=$((columns - 2))
if [ "$divider_width" -gt 72 ]; then divider_width=72; fi
if [ "$divider_width" -lt 1 ]; then divider_width=1; fi
divider=''
while [ "$divider_width" -gt 0 ]; do
  divider=${divider}─
  divider_width=$((divider_width - 1))
done
say() { printf '%s\n' "$*"; }
rule() { printf '%s%s%s\n' "$color" "$divider" "$reset"; }
step() { printf '\n%s[%s]%s %s\n' "$color" "${1%% *}" "$reset" "${1#* }"; }
ok() { printf '  %s✓%s %s\n' "$success" "$reset" "$*"; }
fail() { if [ "${item_active:-0}" = 1 ]; then item_finish '失败'; fi; printf '%s\n' "Xon 安装失败：$*" >&2; exit 1; }
printf '\n'
rule
printf '\n  %sXON%s  Server Installer\n' "$color" "$reset"
say '  手机访问云服务器上的Agent'
printf '\n'
rule
repo=${XON_REPO:-ease365/xon}
printf '%s\n' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$' || fail 'XON_REPO 格式无效，请使用 GitHub 账号/仓库名。'
step '1/4 检查安装环境'
[ "$(uname -s)" = Linux ] || fail '目前支持 Debian/Ubuntu Linux x64。'
case "$(uname -m)" in x86_64|amd64) ;; *) fail '目前仅支持 x64。' ;; esac
for tool in curl tar gzip mktemp grep cut rm mkdir readlink dirname awk wc sleep cat cp; do command -v "$tool" >/dev/null 2>&1 || fail "缺少 $tool，请先通过系统包管理器安装。"; done
if command -v sha256sum >/dev/null 2>&1; then checksum() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then checksum() { shasum -a 256 "$1" | cut -d' ' -f1; }
else fail '缺少 sha256sum 或 shasum。'; fi
ok 'Linux x64 · 安装工具已就绪'
if ! command -v openssl >/dev/null 2>&1; then say '  · 未找到 OpenSSL；首次 setup 前请通过系统包管理器安装。'; fi
version=${XON_VERSION:-latest}
item_begin() {
  item_label=$1 item_destination='' item_headers=/dev/null item_active=1 item_interactive=0
  if [ -t 1 ] && [ "${TERM:-}" != dumb ]; then item_interactive=1; fi
  item_update '检查中'
}
item_render() {
  item_bytes=0
  if [ -n "$item_destination" ] && [ -f "$item_destination" ]; then item_bytes=$(wc -c < "$item_destination"); fi
  item_line=$(LC_ALL=C awk -v label="$item_label" -v bytes="$item_bytes" -v state="$1" -v measured="$item_destination" '
    /^HTTP\// { total=0 }
    tolower($1)=="content-length:" { total=$2+0 }
    END {
      percent="--%"
      if (total>0) { n=int(bytes/total*100); if(n>99)n=99; percent=n "%" }
      if(state=="完成")percent="100%"
      printf "%s · %s", label, state
      if(measured!="")printf " · %.1f MB · %s", bytes/1000000, percent
    }' "$item_headers")
  item_symbol='→' item_color=$color
  case "$1" in
    完成*) item_symbol='✓' item_color=$success ;;
    失败|已取消) item_symbol='!' item_color=$error ;;
    待*) item_symbol='·' item_color='' ;;
  esac
  if [ "$item_interactive" = 1 ]; then printf '\r\033[2K'; fi
  printf '  %s%s%s %s' "$item_color" "$item_symbol" "$reset" "$item_line"
}
item_update() { if [ "$item_interactive" = 1 ]; then item_render "$1"; fi; }
item_finish() { item_render "$1"; printf '\n'; item_active=0; }
check_node() {
  # Match runtime.mjs: Linux x64, Node >=22.16, and a working in-memory SQLite.
  "$1" --input-type=module -e '
    try {
      const match = /^(\d+)\.(\d+)\.(\d+)$/.exec(process.versions.node);
      if (!match) process.exit(1);
      const [major, minor] = match.slice(1).map(Number);
      if (!(major > 22 || (major === 22 && minor >= 16)) || process.platform !== "linux" || process.arch !== "x64") process.exit(1);
      const { DatabaseSync } = await import("node:sqlite");
      const db = new DatabaseSync(":memory:"); db.exec("SELECT 1"); db.close();
      console.log(process.execPath);
    } catch { process.exit(1); }
  ' 2>/dev/null
}
download() {
  download_headers="$2.headers" download_errors="$2.errors" download_http="$2.http" download_track=${3:-0} download_optional=${4:-0}
  if [ "$download_track" = 1 ]; then item_destination=$2 item_headers=$download_headers; fi
  : > "$download_headers"
  if [ "${XON_INSTALL_TESTING:-}" = 1 ] && [ -n "${XON_TEST_RELEASE_BASE:-}" ]; then
    curl -fsSL --max-time 30 --dump-header "$download_headers" -w '%{http_code}' "$1" -o "$2" > "$download_http" 2> "$download_errors" &
  else
    curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 600 --retry 2 --dump-header "$download_headers" -w '%{http_code}' "$1" -o "$2" > "$download_http" 2> "$download_errors" &
  fi
  download_pid=$!
  while kill -0 "$download_pid" 2>/dev/null; do
    if [ "$download_track" = 1 ]; then item_update '下载中'; fi
    sleep 0.2
  done
  if wait "$download_pid"; then download_status=0; else download_status=$?; fi
  download_pid=''
  download_http_code=$(cat "$download_http")
  if [ "$download_status" != 0 ] && ! { [ "$download_optional" = 1 ] && [ "$download_http_code" = 404 ]; }; then
    if [ "${item_active:-0}" = 1 ]; then item_finish '失败'; fi
    cat "$download_errors" >&2
  fi
  # Keep progress headers until the item finishes; checksum downloads have their own files.
  rm -f "$download_errors" "$download_http"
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
trap 'if [ "${item_active:-0}" = 1 ]; then item_finish "已取消"; fi; exit 1' 1 2 15
upstream=0
bootstrap_expected=''
prepared_plan=''
prepared_digest=''
load_legacy_install_plan() {
  if download "$base/xon-install.json.sha256" "$temp/install.sha256" 0 1; then
    download "$base/xon-install.json" "$temp/install.json" || fail '旧版安装清单下载失败。'
    install_expected=$(cut -d' ' -f1 "$temp/install.sha256")
    [ "$(checksum "$temp/install.json")" = "$install_expected" ] || fail '安装清单 SHA-256 不匹配。'
    upstream=1
  elif [ "$download_http_code" != 404 ]; then fail '安装清单校验文件下载失败。'; fi
}
if download "$base/xon-installer.tar.gz.sha256" "$temp/bootstrap.sha256" 0 1; then
  bootstrap_expected=$(cut -d' ' -f1 "$temp/bootstrap.sha256")
  printf '%s\n' "$bootstrap_expected" | grep -Eq '^[a-f0-9]{64}$' || fail '安装引导校验文件无效。'
  upstream=1
elif [ "$download_http_code" = 404 ]; then load_legacy_install_plan
else fail '安装引导校验文件下载失败。'; fi
download_installer() {
  download "$base/xon-installer.tar.gz" "$temp/installer.tar.gz" || fail '安装引导下载失败。'
  [ "$(checksum "$temp/installer.tar.gz")" = "$1" ] || fail '安装引导 SHA-256 不匹配。'
  tar -tzf "$temp/installer.tar.gz" > "$temp/installer-entries" || fail '安装引导无法读取。'
  tar -tvzf "$temp/installer.tar.gz" > "$temp/installer-types" || fail '安装引导无法读取。'
  if grep -Eq '(^/|(^|/)\.\.(/|$))' "$temp/installer-entries" || grep -Ev '^installer(/|$)' "$temp/installer-entries" | grep -q . || grep -Ev '^[d-]' "$temp/installer-types" | grep -q .; then fail '安装引导包含不支持的路径或文件类型。'; fi
  tar -xzf "$temp/installer.tar.gz" --no-same-owner -C "$temp" || fail '安装引导解包失败。'
}
step '2/4 依赖下载'
item_begin 'Node.js'
chosen='' runtime_downloaded=0 official_node=''
system_node=$(command -v node || true)
if [ -n "$system_node" ]; then chosen=$(check_node "$system_node") || chosen=''; fi
if [ -n "$chosen" ]; then
  case "$chosen" in
    "${XON_INSTALL_DIR:-$HOME/.local/share/xon}/releases/"*) item_finish "完成（复用缓存 $("$chosen" --version)）" ;;
    *) item_finish "完成（复用系统 $("$chosen" --version)）" ;;
  esac
else
  cached_node="${XON_INSTALL_DIR:-$HOME/.local/share/xon}/current/runtime/bin/node"
  if [ -x "$cached_node" ]; then chosen=$(check_node "$cached_node") || chosen=''; fi
  if [ -n "$chosen" ]; then
    item_finish "完成（复用缓存 $("$chosen" --version)）"
  elif [ "$upstream" = 1 ]; then
    # Node.js publishes this Linux x64 runtime and SHA-256 in its official release.
    node_directory=node-v22.22.3-linux-x64
    node_path="/dist/v22.22.3/$node_directory.tar.gz"
    node_url="https://nodejs.org$node_path"
    if [ "${XON_INSTALL_TESTING:-}" = 1 ] && [ -n "${XON_TEST_UPSTREAM_BASE:-}" ]; then
      case "$XON_TEST_UPSTREAM_BASE" in
        http://127.0.0.1:*)
          case "${XON_TEST_UPSTREAM_BASE#http://127.0.0.1:}" in ''|*[!0-9]*) fail '上游测试下载地址无效。' ;; esac
          node_url="$XON_TEST_UPSTREAM_BASE/nodejs.org$node_path" ;;
        *) fail '上游测试下载仅允许 loopback。' ;;
      esac
    fi
    download "$node_url" "$temp/node.tar.gz" 1 || fail '从 Node.js 官网下载失败。'
    item_update '校验中'
    [ "$(checksum "$temp/node.tar.gz")" = c7a10d6816da8eaaa7534dd73c71c6e2b2c391dbbf845e364902d156615dd1b8 ] || fail 'Node.js 官方归档 SHA-256 不匹配。'
    tar -xzf "$temp/node.tar.gz" --no-same-owner -C "$temp" "$node_directory/bin/node" "$node_directory/LICENSE" || fail 'Node.js 解包失败。'
    official_node="$temp/$node_directory/bin/node"
    check_node "$official_node" >/dev/null || fail '下载的 Node.js 与当前系统不兼容。'
    item_finish '完成'
  else
    runtime_asset=xon-node-linux-x64.tar.gz
    item_update '下载中'
    if download "$base/$runtime_asset.sha256" "$temp/node.sha256" 0 1; then
      node_expected=$(cut -d' ' -f1 "$temp/node.sha256")
      printf '%s\n' "$node_expected" | grep -Eq '^[0-9a-fA-F]{64}$' || fail 'Node.js 校验文件无效。'
      download "$base/$runtime_asset" "$temp/$runtime_asset" 1 || fail 'Node.js 下载失败。'
      item_update '校验中'
      [ "$(checksum "$temp/$runtime_asset")" = "$node_expected" ] || fail 'Node.js SHA-256 不匹配。'
      tar -tzf "$temp/$runtime_asset" > "$temp/runtime-entries" || fail 'Node.js 压缩包无效。'
      if grep -Eq '(^/|(^|/)\.\.(/|$))' "$temp/runtime-entries" || grep -Ev '^runtime(/|$)' "$temp/runtime-entries" | grep -q .; then fail 'Node.js 压缩包包含越界路径。'; fi
      runtime_downloaded=1
      item_finish '完成'
    elif [ "$download_http_code" = 404 ]; then
      # Older format-1 releases have no detached runtime; inspect their bundled Node later.
      item_finish '待主包确认（旧版可能内置运行时）'
    else fail '缺少 Node.js 校验文件。'; fi
  fi
fi
bootstrap_node=$chosen
if [ "$runtime_downloaded" = 1 ]; then
  tar -xzf "$temp/$runtime_asset" --no-same-owner -C "$temp" || fail 'Node.js 解包失败。'
  bootstrap_node="$temp/runtime/bin/node"
  check_node "$bootstrap_node" >/dev/null || fail '下载的 Node.js 与当前系统不兼容。'
fi
mkdir "$temp/components"
if [ "$upstream" = 1 ]; then
  upstream_node=${chosen:-$official_node}
  if [ -n "$bootstrap_expected" ]; then
    download_installer "$bootstrap_expected"
    if [ -f "$temp/installer/plan.json" ]; then
      prepared_plan="$temp/installer/plan.json"
      prepared_digest=$bootstrap_expected
    else
      load_legacy_install_plan
      [ -f "$temp/install.json" ] || fail '安装引导缺少依赖清单。'
    fi
  fi
  if [ -z "$prepared_plan" ]; then
    "$upstream_node" --input-type=module - "$temp" "$repo" "$version" <<'XON_INSTALL_PLAN' || fail '旧版安装清单无效。'
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
const [directory, repository, tag] = process.argv.slice(2);
const release = JSON.parse(readFileSync(join(directory, 'install.json'), 'utf8'));
if (release.format !== 4 || release.repository !== repository || 'v' + release.version !== tag || release.platform !== 'linux-x64' ||
    release.server?.asset !== 'xon-server-linux-x64.tar.gz' || !/^[a-f0-9]{64}$/.test(release.server.sha256)) process.exit(1);
writeFileSync(join(directory, 'planned-core.sha256'), release.server.sha256);
if (release.installer) {
  if (release.installer.asset !== 'xon-installer.tar.gz' || !/^[a-f0-9]{64}$/.test(release.installer.sha256)) process.exit(1);
  writeFileSync(join(directory, 'installer.sha256'), release.installer.sha256);
}
XON_INSTALL_PLAN
    if [ -f "$temp/installer.sha256" ]; then
      legacy_bootstrap=$(cat "$temp/installer.sha256")
      if [ -z "$bootstrap_expected" ]; then download_installer "$legacy_bootstrap"
      elif [ "$bootstrap_expected" != "$legacy_bootstrap" ]; then fail '安装引导与旧版安装清单不一致。'; fi
      prepared_plan="$temp/install.json"
    elif [ -n "$bootstrap_expected" ]; then fail '旧版安装清单缺少安装引导声明。'; fi
  fi
  if [ -n "$prepared_plan" ]; then
    "$upstream_node" --disable-warning=ExperimentalWarning "$temp/installer/prepare-dependencies.mjs" "$prepared_plan" "$repo" "$version" || fail '依赖准备失败。'
  fi
# The previous release format still uses detached Xon components.
elif download "$base/xon-release.json.sha256" "$temp/release.sha256" 0 1; then
  download "$base/xon-release.json" "$temp/release.json" || fail '发布清单下载失败。'
  release_expected=$(cut -d' ' -f1 "$temp/release.sha256")
  printf '%s\n' "$release_expected" | grep -Eq '^[0-9a-fA-F]{64}$' || fail '发布清单校验文件无效。'
  [ "$(checksum "$temp/release.json")" = "$release_expected" ] || fail '发布清单 SHA-256 不匹配。'
  [ -n "$bootstrap_node" ] || fail '发布清单需要兼容的 Node.js。'
  "$bootstrap_node" --input-type=module - "$temp" "$repo" "$version" "${XON_COMPONENT_DIR:-${XON_INSTALL_DIR:-$HOME/.local/share/xon}/components}" <<'XON_COMPONENT_PLAN' || fail '发布清单无效。'
import {readFileSync,writeFileSync,readdirSync,lstatSync} from 'node:fs';
import {join} from 'node:path';
import {createHash} from 'node:crypto';
const [directory,repository,tag,cache]=process.argv.slice(2);
const release=JSON.parse(readFileSync(join(directory,'release.json')));
const hex=value=>typeof value==='string'&&/^[a-f0-9]{64}$/.test(value);
if(release.format!==3||release.repository!==repository||'v'+release.version!==tag||release.platform!=='linux-x64'||!Array.isArray(release.requiredComponents)||release.server?.asset!=='xon-server-linux-x64.tar.gz'||!hex(release.server.sha256))throw Error('release');
const plan=[],visited=new Set(),active=new Set();
function visit(key){
  if(visited.has(key))return;
  if(typeof key!=='string'||!/^(claude|livekit|onnx|opentelemetry|sharp|openai|ffmpeg)$/.test(key)||active.has(key))throw Error('component');
  const d=release.components?.[key];
  if(d?.asset!==`xon-${key}-linux-x64.tar.gz`||!hex(d.sha256)||!hex(d.manifestSha256)||!Array.isArray(d.requires))throw Error('descriptor');
  const label=d.label??key;
  if(typeof label!=='string'||label.length>64||/[\x00-\x1f\x7f]/.test(label))throw Error('label');
  active.add(key);d.requires.forEach(visit);active.delete(key);visited.add(key);
  let cached=false;
  for(const entry of (()=>{try{return readdirSync(cache)}catch{return []}})().filter(name=>name===`${key}-${d.sha256}`||name.startsWith(`${key}-${d.sha256}-`))){
    try{
      const path=join(cache,entry),text=readFileSync(join(path,'component.json'));
      if(createHash('sha256').update(text).digest('hex')!==d.manifestSha256)continue;
      const manifest=JSON.parse(text);
      cached=Object.entries(manifest.files).every(([file,digest])=>file.startsWith('node_modules/')&&!file.split('/').includes('..')&&lstatSync(join(path,file)).isFile()&&createHash('sha256').update(readFileSync(join(path,file))).digest('hex')===digest);
      if(cached)break;
    }catch{}
  }
  plan.push([key,d.asset,d.sha256,label,cached?'cache':'download'].join('\t'));
}
release.requiredComponents.forEach(visit);
writeFileSync(join(directory,'required-components.tsv'),plan.join('\n')+(plan.length?'\n':''));
writeFileSync(join(directory,'planned-core.sha256'),release.server.sha256);
XON_COMPONENT_PLAN
  component_tab=$(printf '\t')
  while IFS="$component_tab" read -r component_key component_asset component_digest component_label component_action; do
    item_begin "$component_label"
    if [ "$component_action" = cache ]; then item_finish '完成（复用缓存）'; continue; fi
    item_update '下载中'
    download "$base/$component_asset" "$temp/components/$component_asset" 1 || fail '依赖组件下载失败。'
    item_update '校验中'
    [ "$(checksum "$temp/components/$component_asset")" = "$component_digest" ] || fail '依赖组件 SHA-256 不匹配。'
    item_finish '完成'
  done < "$temp/required-components.tsv"
elif [ "$download_http_code" != 404 ]; then fail '发布清单校验文件下载失败。'; fi
asset=xon-server-linux-x64.tar.gz
step "3/4 Xon Server 下载（$version）"
item_begin 'Xon Server'
item_update '下载中'
download "$base/$asset" "$temp/$asset" 1 || fail '安装包下载失败。'
item_update '校验中'
download "$base/$asset.sha256" "$temp/checksum" || fail '缺少校验文件，未安装。'
expected=$(cut -d' ' -f1 "$temp/checksum")
printf '%s\n' "$expected" | grep -Eq '^[0-9a-fA-F]{64}$' || fail '校验文件格式无效。'
if [ -f "$temp/planned-core.sha256" ]; then [ "$expected" = "$(cat "$temp/planned-core.sha256")" ] || fail '安装包与发布清单不匹配。'; fi
[ "$(checksum "$temp/$asset")" = "$expected" ] || fail 'SHA-256 不匹配，保留原安装。'
item_update '解压中'
tar -tzf "$temp/$asset" > "$temp/entries" || fail '安装包无法读取。'
if grep -Eq '(^/|(^|/)\.\.(/|$))' "$temp/entries" || grep -Ev '^xon(/|$)' "$temp/entries" | grep -q .; then fail '安装包包含越界路径。'; fi
mkdir "$temp/unpack"
tar -xzf "$temp/$asset" --no-same-owner -C "$temp/unpack" || fail '解包失败。'
candidate="$temp/unpack/xon"
[ -f "$candidate/scripts/install-release.mjs" ] || fail '安装包不完整。'
item_finish '完成'
step '4/4 校验并安装'
if [ -x "$candidate/runtime/bin/node" ]; then
  "$candidate/runtime/bin/node" --version >/dev/null 2>&1 || fail '包内运行时与当前系统不兼容。'
elif [ -n "$official_node" ]; then
  mkdir -p "$candidate/runtime/bin"
  cp -p "$official_node" "$candidate/runtime/bin/node"
  cp "$temp/$node_directory/LICENSE" "$candidate/runtime/LICENSE"
else
  [ -f "$candidate/scripts/xon/runtime.mjs" ] || fail '安装包缺少运行时引导模块。'
  if [ -n "$chosen" ]; then
    "$chosen" "$candidate/scripts/xon/runtime.mjs" check >/dev/null 2>&1 || fail 'Node.js 与安装包运行要求不兼容。'
    "$chosen" "$candidate/scripts/xon/runtime.mjs" link "$candidate/runtime/bin/node" || fail '运行时关联失败。'
  else
    [ "$runtime_downloaded" = 1 ] || fail '缺少 Node.js 校验文件，且安装包未内置运行时。'
    tar -xzf "$temp/$runtime_asset" --no-same-owner -C "$candidate" || fail 'Node.js 解包失败。'
    "$candidate/runtime/bin/node" "$candidate/scripts/xon/runtime.mjs" verify-archive "$candidate" "$node_expected" || fail 'Node.js 与发布声明不匹配。'
  fi
fi
printf '  %s→%s 正在检查运行环境并安装 Xon…\n' "$color" "$reset"
"$candidate/runtime/bin/node" --disable-warning=ExperimentalWarning "$candidate/scripts/install-release.mjs" "$candidate" "$repo" "$version" "$expected" "$temp/components" "$prepared_plan" "$prepared_digest"
}

# Wait for the complete script before doing any work when invoked as curl | sh.
main "$@"
