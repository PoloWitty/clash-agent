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
  1) 安装 mihomo 核心和 yq
  2) 节点管理
  3) 测试 Google 连接
  4) rules 字段管理
  5) 启动 mihomo（nohup 后台）
  6) 停止 mihomo
  7) 重启 mihomo
  8) 查看状态和路径
  9) 启用代理环境变量
 10) 取消代理环境变量
 11) 修改基础端口设置
  0) 退出
===========================================
```
