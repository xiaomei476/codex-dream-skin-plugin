# Codex Dream Skin 扩展

三个 Windows 组件共用 Dream Skin 引擎。

| 组件 | 源码 | 用途 |
| --- | --- | --- |
| Codex OpenAI | [桌面启动和自动思考档](source/local-install/README.md#codex-openai) | 以官方 Codex 账号启动并应用主题 |
| Codex Magpie | [备用桌面和本地目录](source/local-install/README.md#codex-magpie) | 通过单独的本机 Magpie 配置启动备用桌面 |
| Dream Skin 网页面板 | [面板源码](source/dreamskin-panel/) | 在 Codex 聊天侧栏或本机浏览器切换主题、背景和透明度 |

## 网页面板

1. 先按 [Dream Skin Windows 安装说明](https://github.com/Fei-Away/Codex-Dream-Skin/blob/main/docs/install-windows.md)安装兼容的引擎。将 DREAMSKIN_PRODUCT_ROOT 设为你的产品目录。目录下默认用 Data/engine/scripts。已有独立状态目录时，再设 DREAMSKIN_STATE_ROOT。
2. 安装 Node.js 24。在仓库根目录添加本地插件市场，然后安装换肤面板。
3. 打开 Codex 聊天右侧标签页，选择 Dream Skin 换肤。

~~~powershell
$env:DREAMSKIN_PRODUCT_ROOT = 'C:\Tools\CodexDreamSkin'
codex plugin marketplace add .
codex plugin add dreamskin-panel@dreamskin-panel-local
~~~

也可以从仓库根目录运行 node ./source/dreamskin-panel/panel-server.mjs，在浏览器打开 [本机面板](http://127.0.0.1:9339/)。关闭终端即可停止面板。进程可用 DREAMSKIN_PANEL_PORT 改用另一个回环端口。

## 验证

~~~powershell
node ./source/dreamskin-panel/verify.mjs
node --test ./source/local-install/tests/openai-effort.test.mjs
py -3 -B ./source/local-install/tests/test-sidebar-project-sync.py
~~~

这些检查覆盖面板入口、进程配置和侧栏同步逻辑。实际换肤和双桌面显示需要在装有 Codex 与 Dream Skin 的 Windows 会话里另行验证。

项目基于 [Codex Dream Skin](https://github.com/Fei-Away/Codex-Dream-Skin)，保留上游 MIT 许可。源代码之外的主题、凭据、会话、构建文件和机器专用配置由本地安装维护。
