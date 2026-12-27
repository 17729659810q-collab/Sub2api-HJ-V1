# HJ 托管版团队部署

本目录整理自科研团队的 HJ-V1 部署，基于 [HJ6688/Sub2api-HJ-V1 的托管分支 4201826](https://github.com/HJ6688/Sub2api-HJ-V1/tree/4201826974ae49c7bb5c65a1c8d1d7e6e846de24)。托管与结算功能沿用[原项目实现](../../docs/hj/SUPPLIER_V1.md)。本目录提供 Windows 构建、Debian 安装、管理隧道、成员站检查及可选的团队令牌和 Gemini 分组工具。

**仅适用于已有 IP 证书站点的 Debian 12 服务器。** 先核对下列条件。需要从空机开始时，可查阅仓库的[其他部署方式](../README.md)。已有 HJ 实例的日常操作见[使用说明](./使用说明.md)。

| 服务 | 入口 | 范围 |
| --- | --- | --- |
| 原站 | 80、443 | 原有服务继续负责证书续期 |
| HJ 成员站 | HTTPS 8443 | 独立 Caddy，管理和安装路径对外返回 404，请求体上限 32 MiB |
| 管理后台 | Windows `127.0.0.1:28082` | 经受限 SSH 隧道连接服务器 `127.0.0.1:18082` |
| PostgreSQL 15、Redis 7 | 15482、16382 | 仅监听服务器回环地址 |

## 部署前提

- Windows 上安装 PowerShell 7.4+、Git for Windows、Windows OpenSSH 客户端和系统自带的 `tar.exe`。构建使用 Node.js 24、pnpm 9（需有 `pnpm.cmd`）和 [backend/go.mod](../../backend/go.mod) 指定的 Go 工具链。原部署使用 pnpm 9.15.9、Go 1.27.5。
- 服务器运行 Debian 12 x86_64 和 systemd，已有可用的 `sub2link-ip.service`、`/opt/sub2link-ip/caddy`，并有与公网 IPv4 匹配的有效证书。脚本读取 `/var/lib/sub2link-ip/data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/<IPv4>/<IPv4>.crt` 和同名 `.key`，以 systemd 凭据交给新服务。旧站和证书服务需要单独维护。
- 首装会安装并配置系统 PostgreSQL 和 Redis，创建 `hjapp`、`hjaccess` 和 systemd 服务。仅用于没有现存 PostgreSQL、Redis 或 HJ 实例的主机。端口 8443、18082、15482、16382、5432、6379 需空闲。先备份原站与系统配置，核对防火墙。仅按需开放成员端口和受控的 SSH 入口。
- 安装脚本使用管理员已有的 root SSH 交互认证权限，默认启用严格的主机公钥校验。若环境不符合要求，请勿为运行脚本放宽现有 SSH 策略。

## 在 Windows 构建

从当前 Git 分支根目录启动 PowerShell 7。以下步骤可先在没有站点配置的情况下执行，不会连接服务器。首次构建需要获取前后端依赖。

```powershell
Set-Location .\deploy\research-team
.\Test-Offline.ps1
.\Build.ps1
```

离线检查涵盖本目录的 PowerShell 语法、模拟配置、模板渲染和 Bash 语法。构建会执行前端检查与打包，随后用 `-tags embed` 交叉编译 Linux amd64 程序。产物和记录当前 Git HEAD、SHA-256 的文本文件位于 `backend/bin/`。请使用干净的检出目录，修改源代码或切换提交后重新构建。

## 配置与打包

在同一目录运行以下命令一次，随后编辑生成的本地文件。

```powershell
Copy-Item -LiteralPath .\site.example.json -Destination .\site.local.json
```

| 配置项 | 填写方式 |
| --- | --- |
| `Server` | 站点与 SSH 共用的 IPv4。示例 `192.0.2.10` 仅用于文档 |
| `SshPort` | SSH 端口整数。默认 22 |
| `HostKey` | 通过可信的服务器控制台核对 `/etc/ssh/ssh_host_ed25519_key.pub`，仅复制前两个字段，即 `ssh-ed25519`、一个空格和完整 Base64 公钥。不要填指纹、私钥或密码 |
| `OpenAIGroupId` | 初始保留 0。使用 05、06 号工具前填入本站 `OpenAI-托管` 标准计费分组的实际 ID |

```powershell
.\Pack.ps1
```

打包会校验版本和二进制摘要，渲染本站的 Linux 配置并生成安装包。主机地址、安装包、会话日志、初始密码密文与 SSH 文件只在本机使用。默认状态目录为 `%LOCALAPPDATA%\Sub2HJ-Research\<IPv4>-<SSH端口>`，与原部署的本机凭据分开。不要把该目录、`site.local.json` 或填入实际地址的成员材料提交到仓库。

## 首装与核验

确认主机、备份和服务前提后运行下一条命令。**此步会连接服务器并修改系统服务。** 按 OpenSSH 的提示在本机交互窗口登录。程序生成独立的隧道密钥和随机初始密码，经 SSH 传输安装材料。

```powershell
.\Deploy.ps1
```

等待 `HJ_OK`，再按[使用说明](./使用说明.md)中的 02、01 号入口查看初始密码、登录和改密。管理员隧道开启后运行以下检查，结束时使用 03 号入口关闭隧道。

```powershell
.\Check.ps1 -IncludeAdmin
```

健康页面应返回 200，未登录访问受保护的成员 API 应返回 401，公网管理路径应返回 404。检查不调用模型。默认关闭自助注册和自动代付，成员使用前仍需配置已获授权的上游、分组与余额。

## 中断恢复

先核对本机 `session/install.log` 和服务器服务状态。保留首次安装的本机凭据、构建产物和提交版本。若安装软件包时中断且尚未写入应用程序，确认中断原因并修复后，可用原电脑和原安装包再次运行 `.\Deploy.ps1`。

若存在 `/etc/sub2api-hj/managed-v1`、尚无 `/etc/sub2api-hj/complete`、且原二进制已写入 `/opt/sub2api-hj/sub2api`，普通首装会停止。请按以下步骤恢复。

1. 在第一个 PowerShell 窗口运行 `.\Deploy.ps1 -Resume`，登录后等待打包提示。
2. 在相同目录的第二个窗口运行 `.\Pack.ps1 -Resume -SignalReady`。恢复包省略二进制，远端会核对已安装文件的 SHA-256。
3. 回到第一个窗口确认结果，完成后按上节核验。若已安装完成，不要删除完成标记或重跑首装脚本。升级前参阅[备份说明](./使用说明.md#私有文件备份与升级)。
