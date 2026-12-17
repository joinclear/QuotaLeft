# QuotaLeft

[English](README.md) · [GitHub](https://github.com/joinclear/QuotaLeft)

原生 macOS 菜单栏工具，显示 Codex 和 Antigravity 中 Gemini 的 **5 小时剩余额度**和**一周剩余额度**。使用 Swift + AppKit，无第三方库，无 Dock 图标。

## 版本 1.1.4（构建号 6）

- 改用 `agy usage --json` 读取 Gemini 额度；Antigravity 桌面 App 可以关闭。

## 版本 1.1.3（构建号 5）

- 适配 Antigravity 2.41.1 的本机 HTTP 服务，保留旧版 HTTPS 证书固定校验。

## 版本 1.1.2（构建号 4）

- 修复 Antigravity 存在多个辅助进程时无法读取 Gemini 额度的问题。

## 版本 1.1.1（构建号 3）

- CodexLeft 更名为 QuotaLeft，同步更新应用包和构建脚本。
- 新增运行中的 Antigravity 的 Gemini 额度，支持仅 Codex、仅 Gemini 或同时显示。
- 两个服务合并为一个菜单栏项目，中间用一个空格分隔，菜单内分别展示额度和错误信息。
- 从 CodexLeft 升级时保留显示偏好；已有的 QuotaLeft 设置优先，不会被覆盖。

## 使用要求

- macOS 13 或更高版本。
- 使用 Codex：通过 ChatGPT 账号登录。
- 使用 Gemini：安装 Antigravity CLI 1.5.22 或更高版本并登录；无需运行桌面 App。
- 从源码构建需要 Xcode Command Line Tools。

## 构建与运行

```bash
./scripts/build.sh
open build/QuotaLeft.app
```

升级时，请先退出正在运行的 CodexLeft 或 QuotaLeft，再打开新构建的应用。

## 验证

```bash
./scripts/test.sh
```

测试使用模拟数据，不读取凭据或请求额度接口。菜单测试需要连接窗口服务，请在已登录的 macOS 桌面会话中运行。构建脚本还会校验应用的临时签名（ad hoc），不包含 Apple 公证。

## 使用

点击「显示方式」切换模式，选择会自动保存。

「显示服务」支持仅 Codex（默认）、仅 Gemini 或同时显示。两个服务合并为一个菜单栏项目，中间仅留一个空格，两项选择均自动保存。

```text
仅显示额度：     ⚡ 5h77% W80%
额度 + 重置时间：⚡ 5h77% 13:16 W80% 10/20
同时显示：       ⚡ 5h77% W80% ✦ 5h100% W100%
```

已启用的服务在启动时立即同步，此后每 60 秒刷新。点击「立即同步」刷新已启用的服务；新启用的服务立即同步，切换显示方式不发请求。

时间使用系统本地时区，悬停可查看完整重置时间。无法获取的额度显示 `--%`，错误原因在菜单中显示。

## 卸载

在项目目录执行：

```bash
pkill -x QuotaLeft || true
rm -rf build/QuotaLeft.app
defaults delete com.joinclear.quotaleft 2>/dev/null || true
```

如果已将应用移到其他位置，请删除对应位置的应用。

## 数据与隐私

Codex 只读 `~/.codex/auth.json`，向 `https://chatgpt.com/backend-api/wham/usage` 请求用量。

Gemini 通过 `agy usage --json` 读取 CLI 返回的结构化额度。需要安装 Antigravity CLI 1.5.22 或更高版本并登录；桌面 App 可以关闭。使用 Gemini API Key 登录时，此命令不可用。

不保存凭据或用量历史，不记录令牌或响应内容。同步失败只清空对应服务的额度。

## 许可证

[MIT](LICENSE)
