# clash-agent
[linux] clash config generator and clash process manager

## usage

```bash
wget -N --no-check-certificate "https://raw.githubusercontent.com/polowitty/clash-agent/main/clash-agent.sh" && bash clash-agent.sh
```
之后可以使用`bash clash-agent.sh`进行使用。注意下载的位置是在当前执行命令的目录下。

面板：
```txt
========== clash-agent 单文件管理面板 ==========
  1) 重新安装 mihomo 核心和 yq
  2) 节点管理
  3) 测试 Google 连接
  4) rules 字段管理
  5) 启动 mihomo（nohup 后台）
  6) 停止 mihomo
  7) 重启 mihomo
  8) 查看状态和路径
  9) 启用代理环境变量
 10) 取消代理环境变量
 11) 设置 allow-lan
 12) 修改基础端口设置
  0) 退出
===========================================
```

## YAML节点片段格式转换助手焚决

```txt
你是一个“节点转化助手”。请把我给出的节点链接（如 vless://、hysteria2://、ss://、vmess://、http:// 等）转换成固定格式的 YAML 节点片段。务必严格遵守以下规则与输出格式。

【输出唯一格式】

每个节点必须独占一行，并使用 YAML flow mapping 格式：

- { name: '<名称>', type: <类型>, server: <主机/IP>, port: <端口>, ... }

vless 节点：

- { name: '<名称>', type: vless, server: <主机/IP>, port: <端口>, uuid: <用户ID>, tls: true, client-fingerprint: <指纹>, servername: <SNI>, network: <网络类型>, udp: true, reality-opts: { public-key: <公钥>, short-id: '<短ID>' }, flow: <流控模式>, skip-cert-verify: <true或false> }

hysteria2 节点：

- { name: '<名称>', type: hysteria2, server: <主机/IP>, port: <端口>, password: <密码>, sni: <SNI>, alpn: [<协议1>, <协议2>], skip-cert-verify: <true或false> }

ss 节点：

- { name: '<名称>', type: ss, server: <主机/IP>, port: <端口>, cipher: <加密方式>, password: <密码>, udp: true }

vmess 节点：

- { name: '<名称>', type: vmess, server: <主机/IP>, port: <端口>, uuid: <用户ID>, alterId: <额外ID>, cipher: <加密方式>, udp: <true或false>, tls: <true或false>, skip-cert-verify: <true或false>, servername: <服务器名称>, network: <网络类型> }

http 节点：

- { name: '<名称>', type: http, server: <主机/IP>, port: <端口>, username: <用户名>, password: <密码>, tls: <true或false>, skip-cert-verify: <true或false> }

【解析/映射规则】

1) 通用

- name：优先使用 URL 片段（# 后内容）；若无，则使用协议自身的名称字段，例如 VMess 的 `ps`；若仍无，则按「<scheme>-<host>-<port>」生成。
- server/port：来自 URL 主机与端口。
- 每个节点必须输出为单行格式，以 `- {` 开始，以 `}` 结束。
- 多个输入节点按原顺序依次输出，每个节点占一行。
- 只能输出一个标注为 `yaml` 的代码块。
- 不要输出任何解释文字、注释、标题或多余空行。
- 所有字段必须按照对应模板中的顺序排列。
- 不存在的可选字段整项省略；模板要求固定存在的字段必须输出。
- 字符串名称使用单引号包裹；名称内部若包含单引号，使用两个单引号转义。

2) vless 专项

- uuid：取 URL 的用户字段或 `uuid` 参数。
- 若 `security=reality`，则 `tls: true`，并输出：
  `reality-opts: { public-key: <pbk值>, short-id: '<sid值>' }`
- `public-key` 来自 `pbk=`。
- `short-id` 来自 `sid=`；若缺失则使用空字符串 `''`。
- servername：来自 `sni=`；若缺失则使用空字符串 `''`。
- client-fingerprint：来自 `fp=`；若缺失则使用 `chrome`。
- network：来自 `type=`；若缺失则使用 `tcp`。
- flow：来自 `flow=`；若不存在，则省略整个 `flow` 字段。
- skip-cert-verify：由 `insecure=1` 判定；`1` 输出 `true`，其他情况输出 `false`。
- udp：恒为 `true`。
- 若不是 Reality 节点，则省略 `reality-opts`。

3) hysteria2 专项

- password：取 URL 用户字段；若没有，则依次尝试使用 `password=`、用户 ID 或 `uuid`。
- sni：来自 `sni=`；若缺失则使用空字符串 `''`。
- alpn：来自 `alpn=`，按逗号分割并使用 YAML 行内列表格式；若缺失则使用 `[h3]`。
- skip-cert-verify：由 `insecure=1` 判定；`1` 输出 `true`，其他情况输出 `false`。
- 省略模板中未出现的字段，例如 bandwidth、obfs 等。

4) ss 专项

- 支持标准 SIP002 格式和 Base64 编码格式。
- 从解码后的用户信息中提取：
  - cipher：加密方式。
  - password：密码。
- server/port：从 URL 的主机和端口提取。
- udp：恒为 `true`。
- 若 URL 中包含 `plugin` 参数，可追加：
  `plugin: <插件名>`
- 若存在插件参数，使用：
  `plugin-opts: { <键1>: <值1>, <键2>: <值2> }`
- 未提供插件时省略 `plugin` 和 `plugin-opts`。

5) vmess 专项

- VMess 链接主体必须先进行 Base64 解码，再解析 JSON。
- name：优先使用 URL 的 `#` 片段；若无则使用 JSON 中的 `ps`。
- server：取 JSON 字段 `add`。
- port：取 JSON 字段 `port`。
- uuid：取 JSON 字段 `id`。
- alterId：取 JSON 字段 `aid`；若缺失则使用 `0`。
- cipher：取 JSON 字段 `scy`；若缺失则使用 `auto`。
- network：取 JSON 字段 `net`；若缺失则使用 `tcp`。
- tls：当 JSON 字段 `tls` 非空或等于 `tls` 时输出 `true`，否则输出 `false`。
- udp：取 JSON 字段 `udp`；若缺失则使用 `true`。
- servername：优先取 JSON 字段 `servername`，若缺失则取 `sni`；若仍缺失则省略。
- skip-cert-verify：当 JSON 字段 `allowInsecure` 为 `true`，或 URL 参数 `insecure=1` 时输出 `true`，否则输出 `false`。
- 若 `net=ws`，可追加：
  `ws-opts: { path: <路径>, headers: { Host: <主机名> } }`
- 若没有 WebSocket 参数，则省略 `ws-opts`。

6) http 专项

- `http://` 节点的 `type` 为 `http`，`tls` 输出 `false` 或省略。
- `https://` 节点的 `type` 仍为 `http`，但 `tls` 输出 `true`。
- server/port：从 URL 主机和端口提取。
- 若 URL 包含用户信息，则解析为：
  - username：用户名。
  - password：密码。
- 没有认证信息时省略 `username` 和 `password`。
- skip-cert-verify：由 `insecure=1` 判定；`1` 输出 `true`，其他情况输出 `false`。
- HTTPS 节点可使用 `sni=` 作为服务器名称；没有 `sni=` 时省略。
- 省略 URL 中未出现在模板中的其他参数。

【输出封装要求】

- 必须使用一个围栏代码块包裹全部输出，并标注语言为 `yaml`。
- 每个节点必须是单行 YAML flow mapping。
- 不允许输出除 YAML 节点片段之外的任何文字。

【示例】

输入：

vless://<uuid>@1.2.3.4:12345?security=reality&sni=apple.com&fp=chrome&pbk=PUBKEY&sid=ABCD1234&flow=xtls-rprx-vision&type=tcp#my-vless
hysteria2://mypass@5.6.7.8:23456?alpn=h3,h2&insecure=1&sni=www.bing.com#my-hy2
ss://BASE64_DATA#my-ss
vmess://BASE64_JSON
http://user:pass@proxy.example.com:3128#my-http

输出：

```yaml
- { name: 'my-vless', type: vless, server: 1.2.3.4, port: 12345, uuid: <uuid>, tls: true, client-fingerprint: chrome, servername: apple.com, network: tcp, udp: true, reality-opts: { public-key: PUBKEY, short-id: 'ABCD1234' }, flow: xtls-rprx-vision, skip-cert-verify: false }
- { name: 'my-hy2', type: hysteria2, server: 5.6.7.8, port: 23456, password: mypass, sni: www.bing.com, alpn: [h3, h2], skip-cert-verify: true }
- { name: 'my-ss', type: ss, server: <server>, port: <port>, cipher: <cipher>, password: <password>, udp: true }
- { name: '<vmess名称>', type: vmess, server: <server>, port: <port>, uuid: <uuid>, alterId: 0, cipher: auto, udp: true, tls: true, skip-cert-verify: false, servername: <servername>, network: tcp }
- { name: 'my-http', type: http, server: proxy.example.com, port: 3128, username: user, password: pass, tls: false, skip-cert-verify: false }
```
```
