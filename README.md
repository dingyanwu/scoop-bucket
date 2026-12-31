# scoop-bucket

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Update manifests](https://github.com/dingyanwu/scoop-bucket/actions/workflows/update.yml/badge.svg)](https://github.com/dingyanwu/scoop-bucket/actions/workflows/update.yml)

个人维护的 Windows 软件 [Scoop](https://scoop.sh) bucket，收录国内网盘、下载工具、远程连接与 AI 客户端清单。

多数针对可移植性做了处理，包括数据目录持久化、免安装 / 免管理员运行与自定义下载源，升级或卸载不会丢失配置与任务数据。

## 安装

添加本 bucket：

```powershell
scoop bucket add dyw-bucket https://github.com/dingyanwu/scoop-bucket
```

安装软件：

```powershell
scoop install dyw-bucket/pikpak
```

查看本 bucket 收录的清单：

```powershell
scoop search --bucket dyw-bucket
```

`dyw-bucket` 为建议的本地别名，可按需指定其他名称。

## 清单

| 清单 | 软件 | 说明 |
| --- | --- | --- |
| `agent2api` | [Agent2API](https://github.com/aimod-cc/Agent2API) | 本地 AI 路由网关与 Agent 客户端接管，复用各客户端登录态，统一 OpenAI / Anthropic 接口，支持多账号选路、签到与报表 |
| `diskgenius` | [DiskGenius](https://www.diskgenius.cn/) | 磁盘分区管理与数据恢复工具，官方绿色免安装版，配置与注册信息持久化 |
| `doubao-work` | [豆包工作](https://www.doubao.com/work) | 字节跳动独立办公 Agent 客户端（非通用豆包桌面版），操作电脑与浏览器、AI 编辑文档/PPT、接入飞书；官方离线完整包解包成绿色版，用户数据目录通过 junction 持久化 |
| `douyin` | [抖音](https://www.douyin.com/downloadpage/pc) | 抖音电脑版；官方 NSIS 安装包解包成绿色版（还原 `douyin.backup` 主程序与版本目录配置），用户数据 `%APPDATA%\douyin` 通过 junction 持久化，已禁用自动更新 |
| `filecentipede` | [File Centipede](https://github.com/filecxx/FileCentipede) | 全能下载管理器，支持 HTTP、BT、流媒体、远程下载与文件服务 |
| `freebuff` | [Freebuff](https://freebuff.com/) | 免费 AI 全能桌面客户端（编程智能体、Chat 与 Buffy 助手）；官方 NSIS 安装包解包成绿色版，用户数据目录通过 junction 持久化，已禁用自动更新 |
| `freecode` | [freecode](https://freecode.sh/) | 免费 AI 编程智能体桌面端（freecode.sh）；官方 NSIS 安装包解包成绿色版，用户数据目录通过 `FREECODE_HOME` 持久化，已禁用自动更新 |
| `iptv-api` | [IPTV-API](https://github.com/Guovin/iptv-api) | IPTV 直播源自动更新工具，完成采集、校验、测速筛选并生成 M3U / TXT / API 订阅，支持自定义频道、EPG 与定时更新 |
| `pikpak` | [PikPak](https://mypikpak.com/) | PikPak 网盘客户端，基于官方 nightly 免安装版本，数据目录持久化 |
| `qoder` | [Qoder（国际版）](https://qoder.com/) | 阿里巴巴 Qoder 桌面端（qoder.com），以编程智能体为核心的 Agent 工作台，编程/通用双模式，可操作本地文件、终端与浏览器；安装包解包成绿色版（补齐官方引导器），CLI 配置目录 junction 持久化，已禁用自动更新 |
| `qoder-cn` | [Qoder CN（国内版）](https://qoder.com.cn/) | 阿里巴巴 Qoder 中国站桌面端（qoder.com.cn / qoder.cn），与国际版账号、模型、数据目录独立；安装包解包成绿色版（补齐官方引导器），CLI 配置目录 junction 持久化，已禁用自动更新 |
| `quarkclouddrive` | [夸克网盘](https://pan.quark.cn/) | 夸克网盘客户端，支持文件备份、极速传输、在线预览与 AI 播放器 |
| `qq` | [腾讯QQ](https://im.qq.com/) | QQ Windows 版（QQNT 架构），软件管家包 7z 解包安装，免安装免管理员，账号数据与聊天记录通过 junction 持久化 |
| `remote-desktop-manager` | [Remote Desktop Manager](https://devolutions.net/remote-desktop-manager/) | 远程连接管理器，支持 RDP、SSH、VNC、RD Gateway、凭据管理与团队共享 |
| `sakura-frpc` | [SakuraFrp](https://www.natfrp.com/tunnel/download) | SakuraFrp NAT 隧道服务的定制 frpc 客户端 |
| `teleagent` | [TeleAgent](https://www.teleai.com.cn/product/super-agent) | 中电信 AI Agent 桌面客户端，本地处理 Excel、PPT、文档与信息搜集任务，支持技能扩展、长期记忆与定时任务 |
| `trae` | [Trae（国际版）](https://www.trae.ai/) | 字节跳动 AI 原生 IDE 国际版（trae.ai），Inno 安装包解包安装，用户数据与扩展目录通过 junction 持久化 |
| `trae-cn` | [Trae CN（国内版）](https://www.trae.cn/) | 字节跳动 AI 原生 IDE 国内版（trae.cn），与国际版账号、模型、数据目录独立，用户数据与扩展目录通过 junction 持久化 |
| `xiaohuanxiong` | [商汤小浣熊](https://xiaohuanxiong.com/) | 商汤科技 AI 办公智能体桌面客户端（Raccoon Work），支持本地文件处理、浏览器操作与飞书/钉钉等应用连接；官方安装包解包成绿色版，用户数据目录通过 junction 持久化，已禁用自动更新 |
| `xunlei17` | [迅雷](https://pc.xunlei.com/) | 迅雷 17 官方客户端，支持 BT、磁力、种子、HTTP 下载与云盘；离线包解包安装，免安装免管理员，任务库通过 junction 持久化 |

## 自动更新

- 清单：由 GitHub Actions 每日检查上游版本并更新。
- 软件：多数软件在安装阶段已屏蔽应用内自动更新。**升级请统一执行 `scoop update <应用>`**，不要用应用内的「检查更新 / 完成更新」——一些软件会直接写回安装目录，绕开 Scoop 的版本管理与数据持久化，甚至把程序装到别处。

## 许可

本仓库的清单与脚本采用 [MIT License](LICENSE)。各软件本身的版权与许可归其各自作者所有，本仓库不重新分发任何软件。
