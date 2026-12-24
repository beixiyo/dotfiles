# Tern 配置与远程连接

## 配置路径与 Dotfiles

| 平台    | 配置文件                                           |
| ------- | -------------------------------------------------- |
| Mac     | `~/Library/Application Support/Tern/settings.json` |
| Linux   | `~/.config/tern/settings.json`                     |
| Windows | `%APPDATA%\Tern\settings.json`                     |

## Tailscale

跨公网建议走 Tailscale，避开 Tern 单一官方中继（`my.omp.sh`）

### Mac

> 与 GUI 版（`brew install --cask tailscale-app`）二选一

```sh
brew install tailscale
sudo brew services start tailscale
sudo tailscale up
```

### Arch Linux

```sh
sudo pacman -Syu tailscale
sudo systemctl enable --now tailscaled
sudo tailscale up
```

### Windows 管理员 PowerShell

```powershell
$meta = Invoke-RestMethod "https://pkgs.tailscale.com/stable/?mode=json"
$msi = "$env:TEMP\$($meta.MSIs.amd64)"
Invoke-WebRequest "https://pkgs.tailscale.com/stable/$($meta.MSIs.amd64)" -OutFile $msi
Start-Process msiexec.exe -Wait -ArgumentList '/q', '/i', $msi, 'UnattendedMode="always"'
Remove-Item $msi
& "C:\Program Files\Tailscale\tailscale.exe" up --unattended
```

若需作为 Tern 被控端，还需在可选功能中启用 **OpenSSH Server**

### Android

不走 Google Play 时，从 [tailscale/tailscale-android Releases](https://github.com/tailscale/tailscale-android/releases)

### 代理避坑

使用透明代理 / TUN（如 mihomo Fake-IP）时，将以下规则设为 `DIRECT`：

- 网段：`100.64.0.0/10`
- 域名：`+.ts.net`

## Tern 远程服务与自启动

被控端需先在 **Settings › Hosts › Sharing** 开启 **Share sessions**，并运行后台远程服务

| 协议 / 端口 | 用途 | 备注 |
| --- | --- | --- |
| `UDP 8376` | Tern 远程会话（QUIC） | 局域网 / WireGuard / 防火墙需放行此端口 |
| `TCP 8377` | `tern web serve` | 默认仅监听 `127.0.0.1` |

自定义端口

- **远程服务**：加 `--listen [::]:<端口>`
  - Mac `~/Library/LaunchAgents/so.stencil.tern.remote.plist` 的 `ProgramArguments` 后 `bootout` + `bootstrap`
  - Linux `~/.config/systemd/user/tern-remote.service` 的 `ExecStart` 后 `daemon-reload` + `restart`
- **客户端连接**：**Add remote host** 中填 `IP:<端口>`，改后 Tailnet 自动发现不会扫到
- **Web 服务**：`tern web serve --listen 127.0.0.1:<端口>`

| 平台                  | 启动 / 自启                            | 说明                                                                  |
| --------------------- | -------------------------------------- | --------------------------------------------------------------------- |
| Mac                   | `tern remote install --user --start`   | 开启共享或扫码配对手机时会自动安装 `LaunchAgents`；默认登录桌面后自启 |
| Mac（未登录开机自启） | `tern remote install --user --at-boot` | 写入用户 `crontab @reboot`（免 `sudo`）                               |
| Linux                 | `tern remote install --user --start`   | 配合 `sudo loginctl enable-linger "$USER"` 实现未登录开机自启         |

> mac `Tern.app` 无需加入登录项，后台 `so.stencil.tern.remote` 不依赖 GUI

查看状态：

```sh
# Mac
launchctl list | grep tern
tail -n 20 ~/Library/Logs/Tern/tern-remote.log

# Linux
systemctl --user status tern-remote.service
ss -lunp | grep 8376

# 通用：确认 Tailscale 连通与直连状态
tailscale status
tailscale ping <主机名>
```

## 远程连接

> 无需登录 Stencil 账号即可进行局域网、Tailscale、SSH 配对和手机扫码连接

- **电脑 ↔ 电脑**：在 **Add remote host**（`⌃⌘N`）中直接选 `On your tailnet` 里的机器，或填入对方的 Tailscale IP（`100.x.y.z`）与用户名。`On your tailnet` **只显示正在运行 Tern 远程服务的机器**
- **手机 App**：因系统沙盒无法读取 `tailscaled` socket / CLI，手机端不会自动列出 Tailscale 机器。保持电脑连着 Tailscale 后，用 **Connect from mobile…** 重新扫码配对（二维码会自动带上 Tailscale IP）；已配对设备也可在 **Add a host by address** 中直接填 Tailscale IP
- **Web**：`tern web serve`，打开输出中的 `http://127.0.0.1:8377/?token=...`

## 常用维护与密钥吊销

| 操作                  | 命令 / 位置                                                                           |
| --------------------- | ------------------------------------------------------------------------------------- |
| 诊断连接              | `tern remote doctor <user>@<host-or-endpoint-id>`                                     |
| 重启 Mac 远程服务     | `launchctl kickstart -k "user/$(id -u)/so.stencil.tern.remote"`                       |
| 查看端点 ID 与指纹    | `tern remote host-key --user`                                                         |
| 吊销已配对设备        | 从 `~/.ssh/authorized_keys` 删除对应行（如 `tern-paired`、`tern@arch`）并重启远程服务 |
| 作废主机密钥与端点 ID | 删除 Tern 配置目录下的 `host_key` / `host_key_v2` / `pair_offers` 并重启远程服务      |
| 吊销 Web token        | 停掉 `tern web serve`，删除 Tern 配置目录下的 `web-token`                             |

## 卸载 / 清理守护进程

### Mac

```sh
# 卸载 Tern 远程服务
launchctl bootout "user/$(id -u)/so.stencil.tern.remote" 2>/dev/null || true
launchctl bootout "user/$(id -u)/so.stencil.tern.remote-login" 2>/dev/null || true
rm -f ~/Library/LaunchAgents/so.stencil.tern.remote*.plist
# 若配过 --at-boot，执行 crontab -e 删除含 so.stencil.tern.remote 的 @reboot 行

# 可选：停用并卸载 Tailscale（CLI）
sudo brew services stop tailscale
brew uninstall tailscale
```

### Linux（Arch）

```sh
# 卸载 Tern 远程服务
systemctl --user disable --now tern-remote.service
rm -f ~/.config/systemd/user/tern-remote.service
systemctl --user daemon-reload

# 可选：停用并卸载 Tailscale
sudo systemctl disable --now tailscaled
sudo pacman -Rns tailscale
```
