# CleanBar

轻量、零第三方依赖的原生 macOS 顶部菜单栏图标自由隐藏工具（纯 Swift / AppKit）。

## 快速开始（一键安装）

**方式一：一句话发给 AI**

> 按 https://github.com/vancats/van-cleanbar 里的说明帮我安装并启动 CleanBar

**方式二：终端一行命令**

```bash
curl -fsSL https://raw.githubusercontent.com/vancats/van-cleanbar/main/scripts/install.sh | bash
```

*(脚本会自动拉取 `latest.json`、校验 SHA256 与签名、安装至 `/Applications/CleanBar.app`、清除隔离属性并启动。)*

## 功能特点

- **自由隐藏顶部栏任意图标**：
  - 读取 macOS Control Center 顶部栏应用列表，支持按应用名 / Bundle ID 搜索并逐个开关显示或隐藏，随时可一键全部恢复显示。
  - 内置「自动隐藏系统保护覆盖图标（`AXVisualSupportAgent`）」开关，解决 macOS 27.3 强制常驻保护覆盖图标问题。
- **隐藏顶部栏保护覆盖实时活动（蓝色胶囊）**：
  - 支持「全部隐藏」「指定应用」「全部显示」三种模式，后台自动监听新应用启动与睡眠唤醒，防止反弹。
- **标配体验**：
  - 隐藏 Dock 图标，支持隐藏 CleanBar 自身顶部菜单栏图标（关闭后可在「应用程序」再次打开 `CleanBar.app` 唤出设置窗口）。
  - 用户级 LaunchAgent 开机自启。
  - 每小时自动检查更新（直连静态 `latest.json`，校验 SHA256、`codesign` 与 Bundle ID 后原子替换重启）。

## 权限说明

- **首次安装**需在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中勾选 **CleanBar**，用于读写受保护的 Control Center 菜单栏配置目录。

## 本地构建与发版

```bash
# 运行自测并打包 .app 与 .zip
./scripts/build.sh --self-test --zip

# 发布新版本到 GitHub Releases
./scripts/release.sh 0.1.0 "首个可用版本"
```

配置文件位置：`~/Library/Application Support/CleanBar/settings.json`
