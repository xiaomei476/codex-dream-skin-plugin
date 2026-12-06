# Codex Dream Skin 换肤插件

在 Codex 聊天右侧查看 Dream Skin 主题库和当前外观，切换背景、透明度和主题。适用于已安装 Dream Skin Windows 引擎的用户。

## 安装

1. 按 [Dream Skin Windows 安装说明](https://github.com/Fei-Away/Codex-Dream-Skin/blob/main/docs/install-windows.md)准备引擎。插件需要能访问安装目录内的 `Data/engine/scripts/theme-windows.ps1`。确认引擎支持当前 Codex 版本。
2. 安装 Node.js 24，确保 `node.exe` 在 PATH。Windows 默认产品目录为 `E:/setup/codex/Codex Dream Skin`。使用其他位置时，在启动 Codex 的环境设 `DREAMSKIN_PRODUCT_ROOT` 为实际目录。
3. 在 Codex 添加仓库根目录为本地插件市场，从市场安装「Dream Skin 换肤」。打开聊天右侧标签页，选择换肤面板。

```powershell
codex plugin marketplace add .
codex plugin add dreamskin-panel@dreamskin-panel-local
```

本仓库提供插件与本机操作桥接。安装状态、主题、壁纸和 Codex 账户数据由本机 Dream Skin 管理。

## 独立浏览器面板

```powershell
$env:DREAMSKIN_PRODUCT_ROOT = 'E:/setup/codex/Codex Dream Skin'
node ./source/dreamskin-panel/panel-server.mjs
```

用浏览器访问 `http://127.0.0.1:9339/`。端口可通过 `DREAMSKIN_PANEL_PORT` 指定。

## 验证

```powershell
node ./source/dreamskin-panel/verify.mjs
```

该命令验证 MCP 注册、面板资源和本机浏览器入口。主题实际应用还需引擎和受支持的 Codex 桌面窗口。项目基于 [Codex Dream Skin](https://github.com/Fei-Away/Codex-Dream-Skin)，保留上游 MIT 许可。
