# Windows 桌面组件

先安装受支持的官方 Codex 桌面程序和 Dream Skin Windows 引擎。以下脚本需要 Windows PowerShell 或 PowerShell 7、Node.js 24、Python 3.11+（Magpie）及系统 .NET Framework C# 编译器。产品目录可用 DREAMSKIN_PRODUCT_ROOT 指定，状态目录默认是其 Data 子目录。若只想确认指令和路径，可以先传 -Plan。

~~~powershell
$env:DREAMSKIN_PRODUCT_ROOT = 'C:\Tools\CodexDreamSkin'
.\source\local-install\Install-DesktopComponents.ps1 -Mode OpenAI -Plan
.\source\local-install\Install-DesktopComponents.ps1 -Mode OpenAI
.\source\local-install\Start-ParallelDesktop.ps1 -Mode OpenAI
~~~

运行产物去产品的 App 和 work。现有同名二进制会在更新前备份。Codex 聊天和主题文件由原来的客户端继续管理。

## Codex OpenAI

使用官方 Codex 账号和 9337 回环端口。自动档使用同一模型，保留手动选定的思考强度下限。遇到实际工具失败时提高思考强度，在对应操作验证成功后恢复。当前后端版本无法识别时，原档仍可用。

- Install-DesktopComponents.ps1 负责构建桌面入口和后端。
- Install-OpenAIEffort.ps1 可单独构建自动切档后端。-PrepareOnly 只在 work 里验证生成内容。
- Start-ParallelDesktop.ps1 负责选定工作目录、程序身份、CDP 回环端口和渲染装载。

## Codex Magpie

需要单独安装和配置 Magpie，并有一个私有的 Codex 模型配置。网关须监听 127.0.0.1，并提供 Responses 接口。用 Magpie 自己的模型目录和配置工具生成如下私有文件。保留由工具生成的订阅与 API 凭据在本机。

- config.toml，含 Magpie 供应商、对应模型目录、手动挑选的默认模型和权限设置。
- models.json，含可用直连模型目录。默认模型须在此目录中可选。

将 DREAMSKIN_MAGPIE_TEMPLATE_HOME 指向存放这两份文件的私有目录。首次启动从该目录复制必要配置到用户的 .codex-magpie-live。已有配置会继续使用。备用桌面为官方会话目录创建共享链接；同一会话更改时请确保没人写入另一侧。

~~~powershell
$env:DREAMSKIN_MAGPIE_TEMPLATE_HOME = 'C:\LocalProfiles\codex-magpie'
.\source\local-install\Install-DesktopComponents.ps1 -Mode Magpie
.\source\local-install\Start-ParallelDesktop.ps1 -Mode Magpie
~~~

Magpie 不在 PATH 时，把 DREAMSKIN_MAGPIE_CLI 设为客户端命令行可执行文件的绝对路径，供目录刷新使用。备用桌面使用 9338 回环端口。网关停止后备用模型无法调用，OpenAI 桌面仍有独立入口。

两个模式可通过固定参数运行 App\DreamSkin.Desktop.exe，也可通过上述 PowerShell 命令运行。检查安装状态时，先用 Start-ParallelDesktop.ps1 的 -Plan，再核对端口、窗口和皮肤。测试命令见根 README。
