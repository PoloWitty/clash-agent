#!/usr/bin/env bash
SCRIPT_PATH="${BASH_SOURCE[0]}"
CLASH_AGENT_SOURCED=0
if [ "$SCRIPT_PATH" != "$0" ]; then
  CLASH_AGENT_SOURCED=1
else
  set -euo pipefail
fi

APP_HOME="${CLASH_AGENT_HOME:-$HOME/.clash-agent}"
BIN_DIR="$APP_HOME/bin"
CONFIG_DIR="$APP_HOME"
PROVIDER_DIR="$APP_HOME/providers"
RULESET_DIR="$APP_HOME/ruleset"
LOG_DIR="$APP_HOME/logs"
RUN_DIR="$APP_HOME/run"
TMP_DIR="$APP_HOME/tmp"

CONFIG_FILE="$CONFIG_DIR/config.yaml"
PROVIDERS_FILE="$CONFIG_DIR/providers.yaml"
RULES_FILE="$CONFIG_DIR/rules.yaml"
SETTINGS_FILE="$CONFIG_DIR/settings.env"
ENV_FILE="$CONFIG_DIR/proxy.env"
PID_FILE="$RUN_DIR/mihomo.pid"
LOG_FILE="$LOG_DIR/mihomo.log"
CACHE_FILE="$APP_HOME/cache.db"
NODES_PROVIDER_NAME="${NODES_PROVIDER_NAME:-nodes}"
NODES_FILE="$PROVIDER_DIR/$NODES_PROVIDER_NAME.yaml"
RUNTIME_NODES_FILE="$PROVIDER_DIR/$NODES_PROVIDER_NAME.generated.yaml"

MIHOMO_BIN="$BIN_DIR/mihomo"
YQ_BIN="$BIN_DIR/yq"

GH_PROXY="${GH_PROXY:-https://ghfast.top/}"
MIHOMO_VERSION="${MIHOMO_VERSION:-latest}"
YQ_VERSION="${YQ_VERSION:-v4.52.4}"
MIHOMO_REPO="${MIHOMO_REPO:-MetaCubeX/mihomo}"
YQ_REPO="${YQ_REPO:-mikefarah/yq}"

DEFAULT_MIXED_PORT="${DEFAULT_MIXED_PORT:-7890}"
DEFAULT_ALLOW_LAN="${DEFAULT_ALLOW_LAN:-true}"
DEFAULT_IPV6="${DEFAULT_IPV6:-true}"
DEFAULT_RULE_INTERVAL="${DEFAULT_RULE_INTERVAL:-86400}"
DEFAULT_PROVIDER_INTERVAL="${DEFAULT_PROVIDER_INTERVAL:-3600}"
HEALTH_CHECK_URL="${HEALTH_CHECK_URL:-https://www.gstatic.com/generate_204}"
GOOGLE_TEST_URL="${GOOGLE_TEST_URL:-https://www.google.com/favicon.ico}"
GOOGLE_TEST_HTTP_URL="${GOOGLE_TEST_HTTP_URL:-http://www.google.com/}"
NO_PROXY_VALUE="${NO_PROXY_VALUE:-127.0.0.1,localhost,::1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16}"

MIXED_PORT="$DEFAULT_MIXED_PORT"
ALLOW_LAN="$DEFAULT_ALLOW_LAN"
IPV6="$DEFAULT_IPV6"
DIALER_PROXY=""
SELECTED_NODE=""

if [ "${NO_COLOR:-}" = "1" ] || [ ! -t 1 ]; then
  C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_CYAN='' C_MAGENTA=''
else
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_RED=$'\033[31m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'
  C_CYAN=$'\033[36m'
  C_MAGENTA=$'\033[35m'
fi

color() {
  local c="$1"
  shift
  printf '%s%s%s' "$c" "$*" "$C_RESET"
}

info() { printf '%s %s\n' "$(color "$C_CYAN" "[INFO]")" "$*"; }
ok() { printf '%s %s\n' "$(color "$C_GREEN" "[ OK ]")" "$*"; }
warn() { printf '%s %s\n' "$(color "$C_YELLOW" "[WARN]")" "$*" >&2; }

is_sourced() {
  [ "$CLASH_AGENT_SOURCED" = "1" ]
}

return_or_exit() {
  local code="${1:-0}"
  if is_sourced; then
    return "$code"
  fi
  exit "$code"
}

die() {
  printf '%s %s\n' "$(color "$C_RED" "[FAIL]")" "$*" >&2
  return_or_exit 1
}

init_dirs() {
  mkdir -p "$BIN_DIR" "$PROVIDER_DIR" "$RULESET_DIR" "$LOG_DIR" "$RUN_DIR" "$TMP_DIR"
  if [ ! -f "$PROVIDERS_FILE" ]; then
    printf 'providers: {}\n' > "$PROVIDERS_FILE"
  fi
  if [ ! -f "$NODES_FILE" ]; then
    printf 'proxies: []\n' > "$NODES_FILE"
  fi
  if [ ! -f "$RULES_FILE" ]; then
    write_default_rules_file "$RULES_FILE"
  fi
  if [ ! -f "$SETTINGS_FILE" ]; then
    {
      printf 'MIXED_PORT=%s\n' "$DEFAULT_MIXED_PORT"
      printf 'ALLOW_LAN=%s\n' "$DEFAULT_ALLOW_LAN"
      printf 'IPV6=%s\n' "$DEFAULT_IPV6"
    } > "$SETTINGS_FILE"
  fi
}

load_settings() {
  init_dirs
  # shellcheck disable=SC1090
  . "$SETTINGS_FILE"
  MIXED_PORT="${MIXED_PORT:-$DEFAULT_MIXED_PORT}"
  ALLOW_LAN="${ALLOW_LAN:-$DEFAULT_ALLOW_LAN}"
  IPV6="${IPV6:-$DEFAULT_IPV6}"
  DIALER_PROXY="${DIALER_PROXY:-}"
  SELECTED_NODE="${SELECTED_NODE:-}"
}

save_settings() {
  {
    printf 'MIXED_PORT=%s\n' "$MIXED_PORT"
    printf 'ALLOW_LAN=%s\n' "$ALLOW_LAN"
    printf 'IPV6=%s\n' "$IPV6"
    printf 'DIALER_PROXY=%q\n' "$DIALER_PROXY"
    printf 'SELECTED_NODE=%q\n' "$SELECTED_NODE"
  } > "$SETTINGS_FILE"
}

accelerate_url() {
  local url="$1"
  case "$url" in
    https://github.com/*|https://raw.githubusercontent.com/*|https://api.github.com/*)
      printf '%s/%s\n' "${GH_PROXY%/}" "$url"
      ;;
    *)
      printf '%s\n' "$url"
      ;;
  esac
}

download_to() {
  local url="$1"
  local dest="$2"
  local tmp="$dest.tmp"

  mkdir -p "$(dirname "$dest")"
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 --connect-timeout 15 -o "$tmp" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -O "$tmp" "$url"
  else
    die "缺少 curl 或 wget"
  fi
  mv -f "$tmp" "$dest"
}

download_stdout() {
  local url="$1"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --connect-timeout 15 "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO- "$url"
  else
    die "缺少 curl 或 wget"
  fi
}

detect_arch() {
  local machine
  machine="$(uname -m)"
  case "$machine" in
    x86_64|amd64) printf 'amd64\n' ;;
    aarch64|arm64) printf 'arm64\n' ;;
    armv7l|armv7*) printf 'armv7\n' ;;
    *) die "暂不支持的架构：$machine" ;;
  esac
}

yq_arch() {
  case "$(detect_arch)" in
    amd64) printf 'amd64\n' ;;
    arm64) printf 'arm64\n' ;;
    armv7) printf 'arm\n' ;;
  esac
}

yq_cmd() {
  if [ -x "$YQ_BIN" ]; then
    printf '%s\n' "$YQ_BIN"
  elif command -v yq >/dev/null 2>&1; then
    command -v yq
  else
    return 1
  fi
}

ensure_yq_or_die() {
  yq_cmd >/dev/null 2>&1 || die "缺少 yq。请先执行菜单里的“安装/更新 mihomo 核心和 yq”。"
}

latest_github_tag() {
  local repo="$1"
  local fallback="$2"
  local api tag
  api="$(accelerate_url "https://api.github.com/repos/$repo/releases/latest")"
  tag="$(download_stdout "$api" 2>/dev/null | tr -d '\r' | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 || true)"
  if [ -n "${tag:-}" ]; then
    printf '%s\n' "$tag"
  else
    printf '%s\n' "$fallback"
  fi
}

install_yq() {
  local arch url
  arch="$(yq_arch)"
  url="$(accelerate_url "https://github.com/$YQ_REPO/releases/download/$YQ_VERSION/yq_linux_$arch")"
  info "下载 yq $YQ_VERSION ($arch)"
  download_to "$url" "$YQ_BIN"
  chmod +x "$YQ_BIN"
  ok "yq 已安装：$("$YQ_BIN" --version 2>/dev/null | head -n 1)"
}

mihomo_asset() {
  local arch="$1"
  local version="$2"
  case "$arch" in
    amd64) printf 'mihomo-linux-amd64-compatible-%s.gz\n' "$version" ;;
    arm64) printf 'mihomo-linux-arm64-%s.gz\n' "$version" ;;
    armv7) printf 'mihomo-linux-armv7-%s.gz\n' "$version" ;;
    *) die "暂不支持的 mihomo 架构：$arch" ;;
  esac
}

install_mihomo() {
  local arch version asset url gz
  arch="$(detect_arch)"
  if [ "$MIHOMO_VERSION" = "latest" ]; then
    version="$(latest_github_tag "$MIHOMO_REPO" "v1.19.23")"
  else
    version="$MIHOMO_VERSION"
  fi
  asset="$(mihomo_asset "$arch" "$version")"
  url="$(accelerate_url "https://github.com/$MIHOMO_REPO/releases/download/$version/$asset")"
  gz="$TMP_DIR/$asset"

  info "下载 mihomo $version ($arch)"
  download_to "$url" "$gz"
  gzip -dc "$gz" > "$MIHOMO_BIN"
  chmod +x "$MIHOMO_BIN"
  ok "mihomo 已安装：$("$MIHOMO_BIN" -v 2>/dev/null | head -n 1)"
}

install_all() {
  init_dirs
  install_yq
  install_mihomo
  download_rules
  generate_config
}

sanitize_name() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | tr ' ' '_' | tr -cd 'A-Za-z0-9_.-')"
  [ -n "$raw" ] || die "名称不能为空；只建议使用字母、数字、点、下划线和短横线"
  printf '%s\n' "$raw"
}

read_multiline_to_file() {
  local dest="$1"
  printf '请输入内容，单独一行输入 END 结束：\n'
  : > "$dest"
  while IFS= read -r line; do
    [ "$line" = "END" ] && break
    printf '%s\n' "$line" >> "$dest"
  done
}

write_node_snippet_provider() {
  local dest="$1"
  local tmp yq has_proxies
  yq="$(yq_cmd)"
  tmp="$TMP_DIR/node-snippet.yaml"

  read_multiline_to_file "$tmp"
  [ -s "$tmp" ] || die "节点片段内容为空"

  has_proxies="$("$yq" eval '.proxies != null' "$tmp" 2>/dev/null || printf 'false')"
  if [ "$has_proxies" = "true" ]; then
    cp -f "$tmp" "$dest"
  else
    {
      printf 'proxies:\n'
      sed 's/^/  /' "$tmp"
    } > "$dest"
  fi

  "$yq" eval '.proxies | type == "!!seq"' "$dest" 2>/dev/null | grep -qx 'true' \
    || die "节点片段格式无效：需要是 '- { name: ..., type: ... }' 列表项，或包含 proxies: 的 YAML"
}

convert_uri_file_to_provider() {
  local source_file="$1"
  local dest="$2"
  local input_format="$3"

  command -v python3 >/dev/null 2>&1 || die "缺少 python3，无法把 URI/Base64 转为 YAML 节点"

  python3 - "$source_file" "$dest" "$input_format" <<'PY'
import base64
import json
import sys
from urllib.parse import parse_qs, unquote, urlsplit

src, dest, input_format = sys.argv[1], sys.argv[2], sys.argv[3]

def b64decode_text(value):
    value = ''.join(value.strip().split())
    value = value.replace('-', '+').replace('_', '/')
    value += '=' * (-len(value) % 4)
    return base64.b64decode(value).decode('utf-8', 'replace')

def scalar(value):
    if isinstance(value, bool):
        return 'true' if value else 'false'
    if isinstance(value, int):
        return str(value)
    return json.dumps(str(value), ensure_ascii=False)

def write_obj(out, key, value, indent):
    pad = ' ' * indent
    if isinstance(value, dict):
        out.append(f'{pad}{key}:')
        for k, v in value.items():
            write_obj(out, k, v, indent + 2)
    elif isinstance(value, list):
        out.append(f'{pad}{key}:')
        for item in value:
            out.append(f'{" " * (indent + 2)}- {scalar(item)}')
    else:
        out.append(f'{pad}{key}: {scalar(value)}')

def parse_port(port):
    try:
        return int(port)
    except Exception:
        raise ValueError(f'无效端口：{port}')

def first(params, *names):
    for name in names:
        if name in params and params[name]:
            return params[name][0]
    return ''

def bool_param(value):
    return str(value).lower() in ('1', 'true', 'yes', 'on')

def parse_vmess(uri):
    raw = uri[len('vmess://'):]
    data = json.loads(b64decode_text(raw))
    node = {
        'name': data.get('ps') or data.get('name') or data.get('add') or 'vmess',
        'type': 'vmess',
        'server': data.get('add') or data.get('server'),
        'port': parse_port(data.get('port')),
        'uuid': data.get('id') or data.get('uuid'),
        'alterId': int(data.get('aid') or data.get('alterId') or 0),
        'cipher': data.get('scy') or data.get('cipher') or 'auto',
        'udp': True,
    }
    net = data.get('net') or data.get('network')
    if net:
        node['network'] = net
    tls = data.get('tls')
    if tls and tls not in ('0', 'false', 'none'):
        node['tls'] = True
    if data.get('sni'):
        node['servername'] = data.get('sni')
    elif data.get('host') and tls:
        node['servername'] = data.get('host')
    if data.get('fp'):
        node['client-fingerprint'] = data.get('fp')
    if net == 'ws':
        ws = {}
        if data.get('path'):
            ws['path'] = data.get('path')
        if data.get('host'):
            ws['headers'] = {'Host': data.get('host')}
        if ws:
            node['ws-opts'] = ws
    return node

def parse_vless_or_trojan(uri, kind):
    parsed = urlsplit(uri)
    params = parse_qs(parsed.query, keep_blank_values=True)
    secret = unquote(parsed.username or '')
    name = unquote(parsed.fragment or parsed.hostname or kind)
    node = {
        'name': name,
        'type': kind,
        'server': parsed.hostname,
        'port': parse_port(parsed.port),
        'udp': True,
    }
    if kind == 'vless':
        node['uuid'] = secret
    else:
        node['password'] = secret
    security = first(params, 'security')
    if security in ('tls', 'reality'):
        node['tls'] = True
    if first(params, 'allowInsecure', 'skip-cert-verify'):
        node['skip-cert-verify'] = bool_param(first(params, 'allowInsecure', 'skip-cert-verify'))
    sni = first(params, 'sni', 'servername')
    if sni:
        node['servername'] = sni
    fp = first(params, 'fp', 'client-fingerprint')
    if fp:
        node['client-fingerprint'] = fp
    flow = first(params, 'flow')
    if flow:
        node['flow'] = flow
    network = first(params, 'type', 'network')
    if network:
        node['network'] = network
    if network == 'ws':
        ws = {}
        path = first(params, 'path')
        host = first(params, 'host')
        if path:
            ws['path'] = path
        if host:
            ws['headers'] = {'Host': host}
        if ws:
            node['ws-opts'] = ws
    if security == 'reality':
        reality = {}
        pbk = first(params, 'pbk', 'public-key')
        sid = first(params, 'sid', 'short-id')
        if pbk:
            reality['public-key'] = pbk
        if sid:
            reality['short-id'] = sid
        if reality:
            node['reality-opts'] = reality
    return node

def parse_ss(uri):
    parsed = urlsplit(uri)
    name = unquote(parsed.fragment or parsed.hostname or 'ss')
    if parsed.hostname and parsed.username:
        userinfo = unquote(parsed.username)
        if ':' in userinfo:
            method, password = userinfo.split(':', 1)
        else:
            method, password = b64decode_text(userinfo).split(':', 1)
        server = parsed.hostname
        port = parse_port(parsed.port)
    else:
        body = uri[len('ss://'):].split('#', 1)[0].split('?', 1)[0]
        decoded = b64decode_text(body)
        userinfo, endpoint = decoded.rsplit('@', 1)
        method, password = userinfo.split(':', 1)
        server, port_text = endpoint.rsplit(':', 1)
        port = parse_port(port_text)
    return {
        'name': name,
        'type': 'ss',
        'server': server,
        'port': port,
        'cipher': method,
        'password': password,
        'udp': True,
    }

def parse_uri(uri):
    uri = uri.strip()
    if not uri or uri.startswith('#'):
        return None
    if uri.startswith('vmess://'):
        return parse_vmess(uri)
    if uri.startswith('vless://'):
        return parse_vless_or_trojan(uri, 'vless')
    if uri.startswith('trojan://'):
        return parse_vless_or_trojan(uri, 'trojan')
    if uri.startswith('ss://'):
        return parse_ss(uri)
    raise ValueError(f'暂不支持的 URI：{uri[:32]}')

with open(src, 'r', encoding='utf-8') as f:
    text = f.read()

if input_format == 'base64':
    text = b64decode_text(text)

nodes = []
for line in text.replace('\r', '\n').split('\n'):
    line = line.strip()
    if not line:
        continue
    node = parse_uri(line)
    if node:
        nodes.append(node)

if not nodes:
    raise SystemExit('没有解析到可用节点')

out = ['proxies:']
for node in nodes:
    out.append('  - name: ' + scalar(node.pop('name')))
    for k, v in node.items():
        write_obj(out, k, v, 4)

with open(dest, 'w', encoding='utf-8') as f:
    f.write('\n'.join(out) + '\n')
PY
}

ensure_nodes_file() {
  init_dirs
  [ -f "$NODES_FILE" ] || printf 'proxies: []\n' > "$NODES_FILE"
}

node_count() {
  ensure_yq_or_die
  ensure_nodes_file
  "$(yq_cmd)" eval '.proxies // [] | length' "$NODES_FILE"
}

list_nodes() {
  ensure_yq_or_die
  ensure_nodes_file
  local yq count
  yq="$(yq_cmd)"
  count="$("$yq" eval '.proxies // [] | length' "$NODES_FILE")"
  if [ "$count" = "0" ]; then
    printf '暂无节点。\n'
    return
  fi
  "$yq" eval -r '.proxies // [] | to_entries[] | [.key + 1, (.value.name // "-"), (.value.type // "-"), (.value.server // "-"), (.value.port // "-")] | @tsv' "$NODES_FILE" |
    awk -F '\t' '{printf "  %2d) %-36s type=%-10s server=%s:%s\n",$1,$2,$3,$4,$5}'
}

node_name_by_index() {
  local index="$1"
  ensure_yq_or_die
  ensure_nodes_file
  IDX="$index" "$(yq_cmd)" eval -r '.proxies[(strenv(IDX) | tonumber)].name // ""' "$NODES_FILE"
}

node_exists_in_file_by_name() {
  local file="$1"
  local name="$2"
  [ -n "$name" ] || return 1
  NAME="$name" "$(yq_cmd)" eval '[.proxies[]? | select(.name == strenv(NAME))] | length' "$file" 2>/dev/null | grep -vq '^0$'
}

append_nodes_from_provider_file() {
  local source_file="$1"
  local yq add_count
  ensure_yq_or_die
  ensure_nodes_file
  yq="$(yq_cmd)"
  "$yq" eval '.proxies | type == "!!seq"' "$source_file" 2>/dev/null | grep -qx 'true' \
    || die "节点文件格式无效：需要包含 proxies: 列表"
  add_count="$("$yq" eval '.proxies | length' "$source_file")"
  [ "$add_count" != "0" ] || die "没有可添加的节点"
  "$yq" eval-all -i 'select(fileIndex == 0).proxies += (select(fileIndex == 1).proxies // []) | select(fileIndex == 0)' "$NODES_FILE" "$source_file"
  ok "已添加 $add_count 个节点"
  generate_config_and_reload
}

add_nodes_interactive() {
  ensure_yq_or_die
  ensure_nodes_file
  local choice input tmp
  tmp="$TMP_DIR/nodes-import.yaml"
  printf '\n选择节点输入类型：\n'
  printf '  1) YAML 节点片段（直接粘贴 - { name: ..., type: ... }）\n'
  printf '  2) 本地 YAML 文件（包含 proxies:）\n'
  printf '  3) URI 文本（ss://、vmess://、vless://、trojan:// 等，每行一个）\n'
  printf '  4) Base64 文本（常见 v2ray/xray 订阅内容）\n'
  printf '  0) 返回\n'
  printf '请选择 [0-4]：'
  IFS= read -r choice
  case "$choice" in
    1)
      write_node_snippet_provider "$tmp"
      append_nodes_from_provider_file "$tmp"
      ;;
    2)
      printf '请输入本地 YAML 文件路径：'
      IFS= read -r input
      input="${input/#\~/$HOME}"
      [ -f "$input" ] || die "文件不存在：$input"
      append_nodes_from_provider_file "$input"
      ;;
    3)
      read_multiline_to_file "$TMP_DIR/nodes-uri.txt"
      [ -s "$TMP_DIR/nodes-uri.txt" ] || die "URI 内容为空"
      convert_uri_file_to_provider "$TMP_DIR/nodes-uri.txt" "$tmp" "uri"
      append_nodes_from_provider_file "$tmp"
      ;;
    4)
      read_multiline_to_file "$TMP_DIR/nodes-base64.txt"
      [ -s "$TMP_DIR/nodes-base64.txt" ] || die "Base64 内容为空"
      convert_uri_file_to_provider "$TMP_DIR/nodes-base64.txt" "$tmp" "base64"
      append_nodes_from_provider_file "$tmp"
      ;;
    0|b|back|q|quit)
      return
      ;;
    *)
      die "无效选择：$choice"
      ;;
  esac
}

remove_node_interactive() {
  ensure_yq_or_die
  ensure_nodes_file
  local index zero count yq
  yq="$(yq_cmd)"
  list_nodes
  count="$("$yq" eval '.proxies // [] | length' "$NODES_FILE")"
  [ "$count" != "0" ] || return
  printf '请输入要删除的节点序号：'
  IFS= read -r index
  case "$index" in
    ''|*[!0-9]*) die "序号必须是数字" ;;
  esac
  zero="$((index - 1))"
  [ "$zero" -ge 0 ] && [ "$zero" -lt "$count" ] || die "序号超出范围"
  IDX="$zero" "$yq" eval -i 'del(.proxies[(strenv(IDX) | tonumber)])' "$NODES_FILE"
  ok "节点已删除"
  generate_config_and_reload
}

clear_nodes_interactive() {
  ensure_nodes_file
  printf '确认清空全部节点？输入 yes 继续：'
  local confirm
  IFS= read -r confirm
  [ "$confirm" = "yes" ] || {
    warn "已取消"
    return
  }
  printf 'proxies: []\n' > "$NODES_FILE"
  ok "节点已清空"
  generate_config_and_reload
}

set_nodes_dialer_proxy_interactive() {
  ensure_yq_or_die
  load_settings
  ensure_nodes_file
  local choice zero count selected
  printf '当前 dialer-proxy：%s\n' "${DIALER_PROXY:-未设置}"
  printf '说明：dialer-proxy 对应网络连接时第一跳使用的节点。\n'
  printf '请选择作为第一跳的节点；输入 0 清除设置。\n'
  list_nodes
  count="$("$(yq_cmd)" eval '.proxies // [] | length' "$NODES_FILE")"
  if [ "$count" = "0" ]; then
    warn "暂无节点，无法选择第一跳；已清除 dialer-proxy"
    DIALER_PROXY=""
    save_settings
    generate_config_and_reload
    return
  fi
  printf '请输入节点序号 [0-%s]：' "$count"
  IFS= read -r choice
  case "$choice" in
    ''|*[!0-9]*) die "序号必须是数字" ;;
  esac
  if [ "$choice" = "0" ]; then
    DIALER_PROXY=""
  else
    zero="$((choice - 1))"
    [ "$zero" -ge 0 ] && [ "$zero" -lt "$count" ] || die "序号超出范围"
    selected="$(node_name_by_index "$zero")"
    [ -n "$selected" ] || die "无法读取节点名称"
    DIALER_PROXY="$selected"
  fi
  save_settings
  ok "dialer-proxy 已更新"
  if [ -n "${DIALER_PROXY:-}" ]; then
    printf '第一跳节点：%s\n' "$DIALER_PROXY"
    printf '将生成到：proxy-providers.%s.override.dialer-proxy\n' "$NODES_PROVIDER_NAME"
  fi
  generate_config_and_reload
}

select_node_interactive() {
  ensure_yq_or_die
  load_settings
  ensure_nodes_file
  local choice zero count selected
  printf '当前选择节点：%s\n' "${SELECTED_NODE:-未设置}"
  printf '说明：这里设置主要 select 策略组默认优先使用的节点。\n'
  printf '请选择节点；输入 0 清除选择。\n'
  list_nodes
  count="$("$(yq_cmd)" eval '.proxies // [] | length' "$NODES_FILE")"
  if [ "$count" = "0" ]; then
    warn "暂无节点，无法选择；已清除选择节点"
    SELECTED_NODE=""
    save_settings
    generate_config_and_reload
    return
  fi
  printf '请输入节点序号 [0-%s]：' "$count"
  IFS= read -r choice
  case "$choice" in
    ''|*[!0-9]*) die "序号必须是数字" ;;
  esac
  if [ "$choice" = "0" ]; then
    SELECTED_NODE=""
  else
    zero="$((choice - 1))"
    [ "$zero" -ge 0 ] && [ "$zero" -lt "$count" ] || die "序号超出范围"
    selected="$(node_name_by_index "$zero")"
    [ -n "$selected" ] || die "无法读取节点名称"
    SELECTED_NODE="$selected"
  fi
  save_settings
  ok "选择节点已更新"
  if [ -n "${SELECTED_NODE:-}" ]; then
    printf '当前选择节点：%s\n' "$SELECTED_NODE"
  fi
  generate_config_and_reload
}

press_enter() {
  local _
  printf '\n按回车继续...'
  IFS= read -r _
}

node_menu_loop() {
  init_dirs
  local choice
  while true; do
    printf '\n%s\n' "$(color "$C_BOLD$C_CYAN" "========== 节点管理 ==========")"
    cat <<'EOF'
  1) 查看节点
  2) 添加节点
  3) 删除节点
  4) 设置节点池 dialer-proxy
  5) 选择默认节点
  6) 清空节点
  0) 返回主菜单
==============================
EOF
    printf '请选择操作：'
    IFS= read -r choice
    case "$choice" in
      1) list_nodes ;;
      2) add_nodes_interactive ;;
      3) remove_node_interactive ;;
      4) set_nodes_dialer_proxy_interactive ;;
      5) select_node_interactive ;;
      6) clear_nodes_interactive ;;
      0|b|back|q|quit) return ;;
      *) warn "无效选择：$choice" ;;
    esac
    press_enter
  done
}

rule_url() {
  printf '%s\n' "$(accelerate_url "https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/$1.txt")"
}

rule_behavior() {
  case "$1" in
    lancidr|cncidr|telegramcidr) printf 'ipcidr\n' ;;
    applications) printf 'classical\n' ;;
    *) printf 'domain\n' ;;
  esac
}

write_default_rules_file() {
  local file="$1"
  mkdir -p "$(dirname "$file")"
  cat > "$file" <<'EOF'
rules:
  - RULE-SET,applications,DIRECT
  - DOMAIN,clash.razord.top,DIRECT
  - DOMAIN,yacd.haishan.me,DIRECT
  - RULE-SET,private,DIRECT
  - RULE-SET,reject,REJECT
  - RULE-SET,tld-not-cn,全球代理
  - RULE-SET,gfw,全球代理
  - RULE-SET,telegramcidr,Telegram
  - MATCH,DIRECT
EOF
}

ensure_rules_file() {
  [ -f "$RULES_FILE" ] || write_default_rules_file "$RULES_FILE"
}

append_rule_provider() {
  local file="$1"
  local name="$2"
  local behavior
  behavior="$(rule_behavior "$name")"
  cat >> "$file" <<EOF
  $name:
    type: http
    behavior: $behavior
    format: yaml
    url: "$(rule_url "$name")"
    path: ./ruleset/$name.txt
    interval: $DEFAULT_RULE_INTERVAL
EOF
}

write_base_config() {
  local file="$1"
  cat > "$file" <<EOF
mixed-port: $MIXED_PORT
allow-lan: $ALLOW_LAN
bind-address: "*"
mode: rule
log-level: info
ipv6: $IPV6

profile:
  store-selected: false
  store-fake-ip: true

sniffer:
  enable: true
  override-destination: false
  sniff:
    TLS:
      ports: [443]
    HTTP:
      ports: [80]

dns:
  enable: true
  listen: 0.0.0.0:1053
  ipv6: $IPV6
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - "*.lan"
    - "*.local"
    - "*.svc"
    - "*.svc.*"
    - "*.cluster.local"
    - "localhost.ptlogin2.qq.com"
  use-hosts: true
  use-system-hosts: true
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver-policy:
    "localhost": system
    "+.local": system
    "+.svc": system
    "+.svc.*": system
    "+.cluster.local": system
  nameserver:
    - https://doh.pub/dns-query
    - https://dns.alidns.com/dns-query
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
  proxy-server-nameserver:
    - system
    - https://doh.pub/dns-query
    - https://dns.alidns.com/dns-query
  proxy-server-nameserver-policy:
    "localhost": system
    "+.local": system
    "+.svc": system
    "+.svc.*": system
    "+.cluster.local": system

proxies: []
proxy-providers: {}

proxy-groups:
  - name: 手动切换
    type: select
    proxies: [DIRECT]
    use: []
  - name: 自动选择
    type: url-test
    url: "$HEALTH_CHECK_URL"
    interval: 300
    tolerance: 50
    proxies: [DIRECT]
    use: []
  - name: 全球代理
    type: select
    proxies: [手动切换, 自动选择, DIRECT]
    use: []
  - name: Google
    type: select
    proxies: [全球代理, 手动切换, 自动选择, DIRECT]
    use: []
  - name: Telegram
    type: select
    proxies: [全球代理, 手动切换, 自动选择, DIRECT]
    use: []
  - name: 流媒体
    type: select
    proxies: [全球代理, 手动切换, 自动选择, DIRECT]
    use: []
  - name: DNS_Proxy
    type: select
    proxies: [全球代理, 手动切换, 自动选择, DIRECT]
    use: []
  - name: OpenAI
    type: select
    proxies: [全球代理, 手动切换, 自动选择, DIRECT]
    use: []

rule-providers:
EOF

  for rule in applications private reject icloud apple google proxy direct gfw tld-not-cn lancidr cncidr telegramcidr; do
    append_rule_provider "$file" "$rule"
  done

}

add_nodes_provider_to_config() {
  local config="$1"
  local nodes_file="$2"
  local yq
  yq="$(yq_cmd)"

  NAME="$NODES_PROVIDER_NAME" PPATH="./providers/$(basename "$nodes_file")" \
    "$yq" eval -i '
      .["proxy-providers"][strenv(NAME)].type = "file" |
      .["proxy-providers"][strenv(NAME)].format = "yaml" |
      .["proxy-providers"][strenv(NAME)].path = strenv(PPATH) |
      .["proxy-providers"][strenv(NAME)]."health-check".enable = true |
      .["proxy-providers"][strenv(NAME)]."health-check".url = "https://www.gstatic.com/generate_204" |
      .["proxy-providers"][strenv(NAME)]."health-check".interval = 300
    ' "$config"

  NAME="$NODES_PROVIDER_NAME" "$yq" eval -i '
    (.["proxy-groups"][] | select(.name == "自动选择").use) += [strenv(NAME)]
  ' "$config"
}

add_nodes_as_inline_proxies() {
  local config="$1"
  local nodes_file="$2"
  local yq tmp
  yq="$(yq_cmd)"
  tmp="$TMP_DIR/config.with-inline-nodes.yaml"
  "$yq" eval-all 'select(fileIndex == 0) as $cfg | select(fileIndex == 1) as $nodes | $cfg | .proxies = ($nodes.proxies // [])' "$config" "$nodes_file" > "$tmp"
  mv -f "$tmp" "$config"
}

add_nodes_to_select_groups() {
  local config="$1"
  local nodes_file="$2"
  local yq tmp
  yq="$(yq_cmd)"
  tmp="$TMP_DIR/config.with-select-nodes.yaml"
  "$yq" eval-all '
    select(fileIndex == 0) as $cfg |
    select(fileIndex == 1) as $nodes |
    ($nodes.proxies // [] | map(.name)) as $names |
    $cfg |
    (.["proxy-groups"][] | select(.type == "select").proxies) |=
      ($names + ((. // []) | map(select(. as $p | ($names | contains([$p]) | not))))) |
    (.["proxy-groups"][] | select(.type == "select").use) = []
  ' "$config" "$nodes_file" > "$tmp"
  mv -f "$tmp" "$config"
}

prepare_nodes_file_for_config() {
  local yq
  yq="$(yq_cmd)"

  if [ -z "${DIALER_PROXY:-}" ]; then
    printf '%s\n' "$NODES_FILE"
    return 0
  fi

  if ! node_exists_in_file_by_name "$NODES_FILE" "$DIALER_PROXY"; then
    warn "dialer-proxy 节点不存在，已跳过：$DIALER_PROXY"
    printf '%s\n' "$NODES_FILE"
    return 0
  fi

  DIALER="$DIALER_PROXY" "$yq" eval '
    .proxies |= ((. // []) | map(.["dialer-proxy"] = strenv(DIALER))) |
    del(.proxies[] | select(.name == strenv(DIALER))."dialer-proxy")
  ' "$NODES_FILE" > "$RUNTIME_NODES_FILE"
  printf '%s\n' "$RUNTIME_NODES_FILE"
}

is_ip_literal() {
  case "$1" in
    *[!0-9.]*)
      case "$1" in *:*) return 0 ;; *) return 1 ;; esac
      ;;
    *.*) return 0 ;;
    *) return 1 ;;
  esac
}

should_add_hosts_mapping() {
  local host="$1"
  case "$host" in
    *.local|*.local.*|*.svc.*|*.cluster.local) return 0 ;;
    *) return 1 ;;
  esac
}

add_resolved_hosts_to_config() {
  local config="$1"
  local nodes_file="$2"
  local yq host ips csv
  yq="$(yq_cmd)"

  "$yq" eval -i '.hosts = (.hosts // {})' "$config"
  while IFS= read -r host; do
    [ -n "$host" ] || continue
    is_ip_literal "$host" && continue
    should_add_hosts_mapping "$host" || continue
    ips="$({ getent ahosts "$host" 2>/dev/null || true; } | awk '{print $1}' | awk '!seen[$0]++' | paste -sd, -)"
    if [ -z "$ips" ]; then
      warn "无法解析本地域名，mihomo 可能也无法连接该节点：$host"
      continue
    fi
    csv="$ips"
    HOST="$host" IPS="$csv" "$yq" eval -i '.hosts[strenv(HOST)] = (strenv(IPS) | split(","))' "$config"
  done < <("$yq" eval -r '.proxies[]?.server // ""' "$nodes_file" | awk '!seen[$0]++')
}

apply_selected_node_to_config() {
  local config="$1"
  local yq exists group node_names
  [ -n "${SELECTED_NODE:-}" ] || return 0
  yq="$(yq_cmd)"
  exists="$(SELECTED="$SELECTED_NODE" "$yq" eval '[.proxies[]? | select(.name == strenv(SELECTED))] | length' "$NODES_FILE" 2>/dev/null || printf '0')"
  if [ "$exists" = "0" ]; then
    warn "选择节点不存在，已跳过：$SELECTED_NODE"
    return 0
  fi

  node_names="$("$yq" eval -o=json '[.proxies[]?.name]' "$NODES_FILE")"

  for group in 手动切换 全球代理 Google Telegram 流媒体 DNS_Proxy OpenAI; do
    GROUP="$group" SELECTED="$SELECTED_NODE" NODE_NAMES="$node_names" "$yq" eval -i '
      (.["proxy-groups"][] | select(.type == "select" and .name == strenv(GROUP)).proxies) |=
        ([strenv(SELECTED)] + ((. // []) | map(select(. as $p | ((strenv(NODE_NAMES) | fromjson) | contains([$p]) | not)))))
    ' "$config"
  done
}

generate_config() {
  ensure_yq_or_die
  load_settings
  ensure_rules_file
  ensure_nodes_file
  local yq tmp tmp_rules nodes_for_config
  yq="$(yq_cmd)"
  tmp="$TMP_DIR/config.yaml"
  tmp_rules="$TMP_DIR/config.with-rules.yaml"

  write_base_config "$tmp"
  if [ "$("$yq" eval '.proxies // [] | length' "$NODES_FILE")" != "0" ]; then
    nodes_for_config="$(prepare_nodes_file_for_config)"
    add_nodes_as_inline_proxies "$tmp" "$nodes_for_config"
    add_nodes_provider_to_config "$tmp" "$nodes_for_config"
    add_nodes_to_select_groups "$tmp" "$nodes_for_config"
    add_resolved_hosts_to_config "$tmp" "$nodes_for_config"
    apply_selected_node_to_config "$tmp"
  fi

  "$yq" eval '.rules // []' "$RULES_FILE" >/dev/null
  "$yq" eval-all 'select(fileIndex == 0) as $cfg | select(fileIndex == 1) as $rules | $cfg | .rules = ($rules.rules // [])' "$tmp" "$RULES_FILE" > "$tmp_rules"
  mv -f "$tmp_rules" "$tmp"
  "$yq" eval '.' "$tmp" >/dev/null
  mv -f "$tmp" "$CONFIG_FILE"
  ok "已生成配置：$CONFIG_FILE"
}

generate_config_and_reload() {
  generate_config
  if is_running; then
    info "检测到 mihomo 正在运行，自动重启以应用新配置"
    restart_service
  else
    info "mihomo 当前未运行；配置将在下次启动时生效"
  fi
}

download_rules() {
  init_dirs
  local rule url dest
  for rule in applications private reject icloud apple google proxy direct gfw tld-not-cn lancidr cncidr telegramcidr; do
    url="$(rule_url "$rule")"
    dest="$RULESET_DIR/$rule.txt"
    info "下载规则：$rule"
    download_to "$url" "$dest"
  done
  ok "规则集合已更新：$RULESET_DIR"
}

list_rules() {
  ensure_yq_or_die
  ensure_rules_file
  local yq
  yq="$(yq_cmd)"
  if [ "$("$yq" eval '.rules // [] | length' "$RULES_FILE")" = "0" ]; then
    printf 'rules 字段当前为空。\n'
    return
  fi
  "$yq" eval -r '.rules // [] | to_entries | .[] | "\(.key + 1)\t\(.value)"' "$RULES_FILE" |
    awk -F '\t' '{printf "  %2d) %s\n",$1,$2}'
}

add_rule_interactive() {
  ensure_yq_or_die
  ensure_rules_file
  local rule yq match_index
  yq="$(yq_cmd)"
  printf '请输入完整 rule 行（例如 RULE-SET,proxy,全球代理 或 DOMAIN,example.com,DIRECT）：'
  IFS= read -r rule
  [ -n "$rule" ] || die "rule 不能为空"
  match_index="$("$yq" eval -r '(.rules // []) | to_entries | map(select(.value | test("^MATCH,"))) | .[0].key // ""' "$RULES_FILE")"
  if [ -n "$match_index" ]; then
    IDX="$match_index" RULE="$rule" "$yq" eval -i '.rules |= (. as $rules | $rules[0:(strenv(IDX) | tonumber)] + [strenv(RULE)] + $rules[(strenv(IDX) | tonumber):])' "$RULES_FILE"
    ok "rule 已添加到 MATCH 之前"
  else
    RULE="$rule" "$yq" eval -i '.rules = ((.rules // []) + [strenv(RULE)])' "$RULES_FILE"
    ok "rule 已添加到末尾"
  fi
  generate_config_and_reload
}

remove_rule_interactive() {
  ensure_yq_or_die
  ensure_rules_file
  local index zero yq
  yq="$(yq_cmd)"
  list_rules
  printf '请输入要删除的序号：'
  IFS= read -r index
  case "$index" in
    ''|*[!0-9]*) die "序号必须是数字" ;;
  esac
  zero="$((index - 1))"
  [ "$zero" -ge 0 ] || die "序号必须大于 0"
  IDX="$zero" "$yq" eval -i 'del(.rules[(strenv(IDX) | tonumber)])' "$RULES_FILE"
  ok "rule 已删除"
  generate_config_and_reload
}

reset_rules_interactive() {
  write_default_rules_file "$RULES_FILE"
  ok "rules 字段已恢复默认"
  generate_config_and_reload
}

rules_menu_loop() {
  init_dirs
  local choice
  while true; do
    printf '\n%s\n' "$(color "$C_BOLD$C_CYAN" "========== rules 字段管理 ==========")"
    cat <<'EOF'
  1) 查看当前 rules
  2) 添加 rule
  3) 删除 rule
  4) 恢复默认 rules
  0) 返回主菜单
====================================
EOF
    printf '请选择操作：'
    IFS= read -r choice
    case "$choice" in
      1) list_rules ;;
      2) add_rule_interactive ;;
      3) remove_rule_interactive ;;
      4) reset_rules_interactive ;;
      0|b|back|q|quit) return ;;
      *) warn "无效选择：$choice" ;;
    esac
    press_enter
  done
}

is_running() {
  local pid
  [ -f "$PID_FILE" ] || return 1
  pid="$(cat "$PID_FILE" 2>/dev/null || true)"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null
}

mixed_port_open() {
  timeout 2 bash -c ': >"/dev/tcp/127.0.0.1/$1"' _ "$MIXED_PORT" >/dev/null 2>&1
}

clear_runtime_cache() {
  local backup
  [ -f "$CACHE_FILE" ] || return 0
  backup="$CACHE_FILE.$(date +%Y%m%d%H%M%S).bak"
  mv -f "$CACHE_FILE" "$backup"
  info "已移走 mihomo 缓存，避免旧策略组选择覆盖当前配置：$backup"
}

start_service() {
  load_settings
  [ -x "$MIHOMO_BIN" ] || die "缺少 mihomo：请先安装"
  generate_config
  if is_running; then
    ok "mihomo 已在运行，PID=$(cat "$PID_FILE")"
    warn "配置已重新生成，但运行中的进程不会自动重载；请执行 restart 生效。"
    return
  fi
  clear_runtime_cache
  : > "$LOG_FILE"
  info "使用 nohup 后台启动 mihomo"
  nohup "$MIHOMO_BIN" -d "$APP_HOME" -f "$CONFIG_FILE" >> "$LOG_FILE" 2>&1 &
  printf '%s\n' "$!" > "$PID_FILE"
  sleep 2
  if tail -n 120 "$LOG_FILE" 2>/dev/null | grep -Eq 'Start Mixed\(http\+socks\) server error|Start DNS server.* error'; then
    warn "mihomo 启动时监听端口失败，请查看日志：$LOG_FILE"
    tail -n 80 "$LOG_FILE" 2>/dev/null || true
    return_or_exit 1
  fi
  if is_running; then
    ok "mihomo 已启动，PID=$(cat "$PID_FILE")"
  else
    warn "mihomo 启动后未保持运行，请查看日志：$LOG_FILE"
    tail -n 80 "$LOG_FILE" 2>/dev/null || true
    return_or_exit 1
  fi
}

stop_service() {
  if ! is_running; then
    rm -f "$PID_FILE"
    ok "mihomo 未运行"
    return
  fi
  local pid i
  pid="$(cat "$PID_FILE")"
  kill "$pid" 2>/dev/null || true
  for i in 1 2 3 4 5; do
    if ! kill -0 "$pid" 2>/dev/null; then
      rm -f "$PID_FILE"
      ok "mihomo 已停止"
      return
    fi
    sleep 1
  done
  kill -9 "$pid" 2>/dev/null || true
  rm -f "$PID_FILE"
  ok "mihomo 已强制停止"
}

restart_service() {
  stop_service
  start_service
}

node_exists_by_name() {
  local name="$1"
  [ -n "$name" ] || return 1
  NAME="$name" "$(yq_cmd)" eval '[.proxies[]? | select(.name == strenv(NAME))] | length' "$NODES_FILE" 2>/dev/null | grep -vq '^0$'
}

group_first_proxy() {
  local group="$1"
  GROUP="$group" "$(yq_cmd)" eval -r '.["proxy-groups"][]? | select(.name == strenv(GROUP)) | .proxies[0] // ""' "$CONFIG_FILE" 2>/dev/null | head -n 1
}

resolve_proxy_to_node() {
  local name="$1"
  local depth="${2:-0}"
  local next

  [ -n "$name" ] || return 1
  [ "$depth" -lt 8 ] || {
    printf '%s\n' "$name"
    return 0
  }

  case "$name" in
    DIRECT|REJECT|REJECT-DROP|PASS)
      printf '%s\n' "$name"
      return 0
      ;;
  esac

  if node_exists_by_name "$name"; then
    printf '%s\n' "$name"
    return 0
  fi

  next="$(group_first_proxy "$name")"
  if [ -n "$next" ]; then
    resolve_proxy_to_node "$next" "$((depth + 1))"
    return 0
  fi

  printf '%s\n' "$name"
}

google_test_node() {
  local first
  first="$(group_first_proxy "Google")"
  [ -n "$first" ] || first="$(group_first_proxy "全球代理")"
  [ -n "$first" ] || first="${SELECTED_NODE:-DIRECT}"
  resolve_proxy_to_node "$first"
}

curl_field() {
  local field="$1"
  awk -F= -v key="$field" '$1 == key {print $2; exit}'
}

http_code_ok() {
  case "$1" in
    2??|3??) return 0 ;;
    *) return 1 ;;
  esac
}

test_google_connection() {
  ensure_yq_or_die
  load_settings
  [ -s "$CONFIG_FILE" ] || generate_config
  command -v curl >/dev/null 2>&1 || die "缺少 curl，无法测试连接"

  local node proxy_url target http_target output http_output rc http_rc code http_code total_ms
  node="$(google_test_node)"
  proxy_url="http://127.0.0.1:$MIXED_PORT"
  target="$GOOGLE_TEST_URL"
  http_target="$GOOGLE_TEST_HTTP_URL"

  printf '\n%s\n' "$(color "$C_BOLD$C_CYAN" "Google 连接测试")"
  printf '目标：google.com（%s）\n' "$target"
  printf '本地 mixed-port：%s（curl 当前使用 HTTP 代理协议；同端口也支持 socks5://127.0.0.1:%s）\n' "$proxy_url" "$MIXED_PORT"
  printf '使用节点：%s\n' "$(color "$C_MAGENTA" "${node:-未知}")"
  if [ -n "${DIALER_PROXY:-}" ] && [ "${node:-}" != "DIRECT" ]; then
    printf 'dialer-proxy：%s，网络连接第一跳节点=%s\n' "$(color "$C_YELLOW" "是")" "$(color "$C_MAGENTA" "$DIALER_PROXY")"
  else
    printf 'dialer-proxy：%s\n' "$(color "$C_DIM" "否")"
  fi

  if ! is_running; then
    if mixed_port_open; then
      warn "PID 文件未指向运行中的 mihomo，但 mixed-port 正在监听，继续测试。"
    else
      warn "mihomo 当前未运行；请先启动后再测试：$SCRIPT_PATH start"
      return 1
    fi
  fi

  set +e
  output="$(curl -x "$proxy_url" -sS -o /dev/null \
    --connect-timeout 8 --max-time 20 \
    -w 'http_code=%{http_code}\ntime_connect=%{time_connect}\ntime_starttransfer=%{time_starttransfer}\ntime_total=%{time_total}\n' \
    "$target" 2>&1)"
  rc=$?
  set -e
  code="$(printf '%s\n' "$output" | curl_field http_code)"

  if [ "$rc" -ne 0 ] || ! http_code_ok "${code:-000}"; then
    printf '结果：%s（curl rc=%s, http_code=%s）\n' "$(color "$C_RED" "失败")" "$rc" "${code:-000}"
    printf '%s\n' "$output"
    if [ "$rc" -ne 0 ]; then
      case "$rc" in
        35)
          printf '诊断：本地代理已被调用，但 HTTPS/TLS 握手被提前断开。\n'
          printf '可能原因：所选节点不可用、dialer-proxy 第一跳不可用、节点 TLS/SNI 配置不匹配，或链路被中间网络重置。\n'
          ;;
        7)
          printf '诊断：无法连接本地 mixed-port，请确认 mihomo 正在监听 127.0.0.1:%s。\n' "$MIXED_PORT"
          ;;
        28)
          printf '诊断：连接超时，通常是节点链路不可达或第一跳连接过慢。\n'
          ;;
      esac
    else
      printf '诊断：本地代理返回 HTTP %s，不是有效的 2xx/3xx 响应。\n' "${code:-000}"
    fi

    printf '\nHTTP 辅助测试（不经过 TLS，仅用于区分是否只有 HTTPS 握手失败）\n'
    set +e
    http_output="$(curl -x "$proxy_url" -sS -o /dev/null \
      --connect-timeout 8 --max-time 20 \
      -w 'http_code=%{http_code}\ntime_connect=%{time_connect}\ntime_starttransfer=%{time_starttransfer}\ntime_total=%{time_total}\n' \
      "$http_target" 2>&1)"
    http_rc=$?
    set -e
    http_code="$(printf '%s\n' "$http_output" | curl_field http_code)"
    printf 'HTTP 目标：%s\n' "$http_target"
    if [ "$http_rc" -eq 0 ] && http_code_ok "${http_code:-000}"; then
      printf 'HTTP 结果：%s（curl rc=%s, http_code=%s）\n' "$(color "$C_GREEN" "成功")" "$http_rc" "${http_code:-000}"
    else
      printf 'HTTP 结果：%s（curl rc=%s, http_code=%s）\n' "$(color "$C_RED" "失败")" "$http_rc" "${http_code:-000}"
    fi
    printf '%s\n' "$http_output"
    [ "$rc" -ne 0 ] && return "$rc"
    return 1
  fi

  total_ms="$(printf '%s\n' "$output" | awk -F= '$1=="time_total" {printf "%.0f", $2 * 1000}')"
  printf '结果：%s（http_code=%s）\n' "$(color "$C_GREEN" "成功")" "${code:-000}"
  printf '%s\n' "$output"
  [ -n "$total_ms" ] && printf '总时延：%s\n' "$(color "$C_CYAN" "${total_ms}ms")"
}

status_service() {
  load_settings
  printf '\n%s\n' "$(color "$C_BOLD$C_CYAN" "运行状态")"
  printf '运行目录：%s\n' "$(color "$C_DIM" "$APP_HOME")"
  printf '脚本：%s\n' "$(color "$C_DIM" "$SCRIPT_PATH")"
  printf '配置文件：%s\n' "$(color "$C_DIM" "$CONFIG_FILE")"
  printf '日志文件：%s\n' "$(color "$C_DIM" "$LOG_FILE")"
  printf '核心路径：%s\n' "$(color "$C_DIM" "$MIHOMO_BIN")"
  printf 'yq 路径：%s\n' "$(color "$C_DIM" "$YQ_BIN")"
  printf '节点池：%s\n' "$(color "$C_DIM" "$NODES_FILE")"
  printf 'rules 状态：%s\n' "$(color "$C_DIM" "$RULES_FILE")"
  printf '规则缓存：%s\n' "$(color "$C_DIM" "$RULESET_DIR")"
  printf 'PID 文件：%s\n' "$(color "$C_DIM" "$PID_FILE")"
  printf '缓存文件：%s\n' "$(color "$C_DIM" "$CACHE_FILE")"
  printf '代理环境文件：%s\n' "$(color "$C_DIM" "$ENV_FILE")"
  printf 'mixed-port：%s\n' "$(color "$C_CYAN" "$MIXED_PORT")"
  printf '选择节点：%s\n' "$(color "$C_MAGENTA" "${SELECTED_NODE:-未设置}")"
  printf 'dialer-proxy 第一跳：%s\n' "$(color "$C_MAGENTA" "${DIALER_PROXY:-未设置}")"
  if [ -x "$MIHOMO_BIN" ]; then
    printf 'mihomo：%s\n' "$("$MIHOMO_BIN" -v 2>/dev/null | head -n 1)"
  else
    printf 'mihomo：未安装\n'
  fi
  if yq_cmd >/dev/null 2>&1; then
    printf 'yq：%s\n' "$("$(yq_cmd)" --version 2>/dev/null | head -n 1)"
  else
    printf 'yq：未安装\n'
  fi
  if is_running; then
    printf '服务状态：%s, PID=%s\n' "$(color "$C_GREEN" "running")" "$(color "$C_CYAN" "$(cat "$PID_FILE")")"
  else
    printf '服务状态：%s\n' "$(color "$C_RED" "stopped")"
  fi
  if yq_cmd >/dev/null 2>&1; then
    printf '\n节点：\n'
    list_nodes || true
    printf '\nrules 字段：\n'
    list_rules || true
  else
    printf '\n节点：缺少 yq，无法解析\n'
    printf 'rules 字段：缺少 yq，无法解析\n'
  fi
}

print_exports() {
  load_settings
  cat <<EOF
export CLASH_AGENT_MIXED_PORT="$MIXED_PORT"
export CLASH_AGENT_HTTP_PROXY="http://127.0.0.1:$MIXED_PORT"
export CLASH_AGENT_SOCKS_PROXY="socks5://127.0.0.1:$MIXED_PORT"
export http_proxy="http://127.0.0.1:$MIXED_PORT"
export https_proxy="http://127.0.0.1:$MIXED_PORT"
export HTTP_PROXY="http://127.0.0.1:$MIXED_PORT"
export HTTPS_PROXY="http://127.0.0.1:$MIXED_PORT"
export all_proxy="socks5://127.0.0.1:$MIXED_PORT"
export ALL_PROXY="socks5://127.0.0.1:$MIXED_PORT"
export no_proxy="$NO_PROXY_VALUE"
export NO_PROXY="$NO_PROXY_VALUE"
EOF
}

write_env_file() {
  print_exports > "$ENV_FILE"
  ok "已写入：$ENV_FILE"
  printf '当前 shell 生效：source %s\n' "$ENV_FILE"
  printf '或直接执行：source %s env-on\n' "$SCRIPT_PATH"
}

print_unset_exports() {
  cat <<'EOF'
unset CLASH_AGENT_MIXED_PORT CLASH_AGENT_HTTP_PROXY CLASH_AGENT_SOCKS_PROXY
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
EOF
}

enable_proxy_env() {
  load_settings
  export CLASH_AGENT_MIXED_PORT="$MIXED_PORT"
  export CLASH_AGENT_HTTP_PROXY="http://127.0.0.1:$MIXED_PORT"
  export CLASH_AGENT_SOCKS_PROXY="socks5://127.0.0.1:$MIXED_PORT"
  export http_proxy="$CLASH_AGENT_HTTP_PROXY"
  export https_proxy="$CLASH_AGENT_HTTP_PROXY"
  export HTTP_PROXY="$CLASH_AGENT_HTTP_PROXY"
  export HTTPS_PROXY="$CLASH_AGENT_HTTP_PROXY"
  export all_proxy="$CLASH_AGENT_SOCKS_PROXY"
  export ALL_PROXY="$CLASH_AGENT_SOCKS_PROXY"
  export no_proxy="$NO_PROXY_VALUE"
  export NO_PROXY="$NO_PROXY_VALUE"
  print_exports > "$ENV_FILE"
  ok "已启用代理环境变量：mixed-port=$MIXED_PORT"
  ok "已写入：$ENV_FILE"
  if ! is_sourced; then
    warn "当前是子进程执行，环境变量不会留在你的交互 shell。请使用：source $SCRIPT_PATH env-on"
  fi
}

disable_proxy_env() {
  unset CLASH_AGENT_MIXED_PORT CLASH_AGENT_HTTP_PROXY CLASH_AGENT_SOCKS_PROXY
  unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
  ok "已取消代理环境变量"
  if ! is_sourced; then
    warn "当前是子进程执行，父 shell 中已有的代理变量不会被取消。请使用：source $SCRIPT_PATH env-off"
  fi
}

settings_interactive() {
  load_settings
  local input
  printf 'mixed-port [%s]：' "$MIXED_PORT"
  IFS= read -r input
  [ -n "$input" ] && MIXED_PORT="$input"
  printf 'allow-lan true/false [%s]：' "$ALLOW_LAN"
  IFS= read -r input
  [ -n "$input" ] && ALLOW_LAN="$input"
  printf 'ipv6 true/false [%s]：' "$IPV6"
  IFS= read -r input
  [ -n "$input" ] && IPV6="$input"
  save_settings
  ok "设置已保存"
  generate_config_and_reload
}

set_allow_lan() {
  load_settings
  case "${1:-}" in
    true|false) ALLOW_LAN="$1" ;;
    *) die "allow-lan 只能设置为 true 或 false" ;;
  esac
  save_settings
  ok "allow-lan 已设置为 $ALLOW_LAN"
  generate_config_and_reload
}

allow_lan_interactive() {
  load_settings
  local choice
  printf '当前 allow-lan：%s\n' "$(color "$C_CYAN" "$ALLOW_LAN")"
  printf '  1) 设置为 true（允许局域网访问 mixed-port）\n'
  printf '  2) 设置为 false（仅本机访问）\n'
  printf '  0) 返回\n'
  printf '请选择操作：'
  IFS= read -r choice
  case "$choice" in
    1|true|on|yes) set_allow_lan true ;;
    2|false|off|no) set_allow_lan false ;;
    0|b|back|q|quit) return 0 ;;
    *) warn "无效选择：$choice" ;;
  esac
}

show_paths() {
  status_service
}

install_menu_label() {
  if [ -x "$MIHOMO_BIN" ] && yq_cmd >/dev/null 2>&1; then
    printf '重新安装'
  else
    printf '安装'
  fi
}

show_menu() {
  printf '\n'
  printf '%s\n' "$(color "$C_BOLD$C_CYAN" "========== clash-agent 单文件管理面板 ==========")"
  printf '  %s) %s mihomo 核心和 yq\n' "$(color "$C_CYAN" "1")" "$(install_menu_label)"
  printf '  %s) 节点管理\n' "$(color "$C_CYAN" "2")"
  printf '  %s) 测试 Google 连接\n' "$(color "$C_CYAN" "3")"
  printf '  %s) rules 字段管理\n' "$(color "$C_CYAN" "4")"
  printf '  %s) 启动 mihomo（nohup 后台）\n' "$(color "$C_CYAN" "5")"
  printf '  %s) 停止 mihomo\n' "$(color "$C_CYAN" "6")"
  printf '  %s) 重启 mihomo\n' "$(color "$C_CYAN" "7")"
  printf '  %s) 查看状态和路径\n' "$(color "$C_CYAN" "8")"
  printf '  %s) 启用代理环境变量\n' "$(color "$C_CYAN" "9")"
  printf ' %s) 取消代理环境变量\n' "$(color "$C_CYAN" "10")"
  printf ' %s) 设置 allow-lan\n' "$(color "$C_CYAN" "11")"
  printf ' %s) 修改基础端口设置\n' "$(color "$C_CYAN" "12")"
  cat <<'EOF'
  0) 退出
===========================================
EOF
}


menu_loop() {
  init_dirs
  local choice
  while true; do
    show_menu
    printf '请选择操作：'
    IFS= read -r choice
    case "$choice" in
      1) install_all ;;
      2) node_menu_loop ;;
      3) test_google_connection ;;
      4) rules_menu_loop ;;
      5) start_service ;;
      6) stop_service ;;
      7) restart_service ;;
      8) status_service ;;
      9) enable_proxy_env ;;
      10) disable_proxy_env ;;
      11) allow_lan_interactive ;;
      12) settings_interactive ;;
      0|q|quit|exit) return 0 ;;
      *) warn "无效选择：$choice" ;;
    esac
    press_enter
  done
}

usage() {
  cat <<EOF
用法：
  $SCRIPT_PATH                 打开交互式面板
  $SCRIPT_PATH install         安装或重新安装 mihomo 和 yq，并下载默认规则集
  $SCRIPT_PATH nodes           打开节点管理二级面板
  $SCRIPT_PATH add-node        交互式添加节点到固定节点池
  $SCRIPT_PATH del-node        交互式删除节点
  $SCRIPT_PATH select-node     选择默认节点
  $SCRIPT_PATH dialer          设置固定节点池的 dialer-proxy
  $SCRIPT_PATH test            测试连接 google.com 并显示节点和时延
  $SCRIPT_PATH rules           打开 rules 字段管理二级面板
  $SCRIPT_PATH gen             手动生成 config.yaml
  $SCRIPT_PATH update-rules    下载/更新 Loyalsoldier 规则缓存
  $SCRIPT_PATH start           nohup 后台启动
  $SCRIPT_PATH stop            停止
  $SCRIPT_PATH restart         重启
  $SCRIPT_PATH status          查看状态
  $SCRIPT_PATH allow-lan       交互式设置 allow-lan
  $SCRIPT_PATH allow-lan-on    设置 allow-lan=true
  $SCRIPT_PATH allow-lan-off   设置 allow-lan=false
  $SCRIPT_PATH env             打印 export 命令
  source $SCRIPT_PATH env-on   启用当前 shell 代理环境变量
  source $SCRIPT_PATH env-off  取消当前 shell 代理环境变量
  $SCRIPT_PATH write-env       写入 $ENV_FILE
  $SCRIPT_PATH unset-env       打印 unset 命令
  $SCRIPT_PATH paths           查看状态和路径

常用：
  bash $SCRIPT_PATH
  source $SCRIPT_PATH env-on
  source $SCRIPT_PATH env-off
  source $ENV_FILE
  eval "\$($SCRIPT_PATH env)"
EOF
}

main() {
  case "${1:-menu}" in
    menu) menu_loop ;;
    install) install_all ;;
    nodes|node) node_menu_loop ;;
    add-node|add-provider) add_nodes_interactive ;;
    del-node|remove-node|del-provider|remove-provider) remove_node_interactive ;;
    select-node|select) select_node_interactive ;;
    dialer|dialer-proxy) set_nodes_dialer_proxy_interactive ;;
    test|test-google) test_google_connection ;;
    gen|generate|config) generate_config ;;
    rules) rules_menu_loop ;;
    update-rules|download-rules) download_rules ;;
    start) start_service ;;
    stop) stop_service ;;
    restart) restart_service ;;
    status) status_service ;;
    allow-lan) allow_lan_interactive ;;
    allow-lan-on|lan-on) set_allow_lan true ;;
    allow-lan-off|lan-off) set_allow_lan false ;;
    env) print_exports ;;
    env-on|proxy-on|on) enable_proxy_env ;;
    env-off|proxy-off|off) disable_proxy_env ;;
    write-env) write_env_file ;;
    unset-env) print_unset_exports ;;
    settings) settings_interactive ;;
    paths) show_paths ;;
    help|-h|--help) usage ;;
    *) usage; return_or_exit 1 ;;
  esac
}

main "$@"
