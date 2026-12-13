# Riai

Riai 是一款使用 SwiftUI、AppKit 和系统 WebKit 构建的 macOS 客户端。首次启动时打开 [Grok](https://grok.com/)，可切换到 [ChatGPT](https://chatgpt.com/)、[Gemini](https://gemini.google.com/app) 或 [Claude](https://claude.ai/new)，也能在同一窗口分屏使用最多四个站点。各站点使用网页账号，无需开发者 API 密钥。Riai 与各服务提供方无隶属关系。

## 下载与安装

[下载 Riai 1.0 通用安装包](https://github.com/KaguraMatsuri/Riai/releases/download/v1.0/Riai-1.0.dmg) · [发行说明与 SHA-256 校验值](https://github.com/KaguraMatsuri/Riai/releases/tag/v1.0)

支持 macOS 15 及以上版本，适用于 Apple Silicon 和 Intel Mac。打开 DMG，将 Riai 拖入「应用程序」。此版本使用本地临时签名，未经 Apple 公证，首次启动时 macOS 可能会阻止打开。

## 运行

运行需要 macOS 15 或更新系统。构建需要 Swift 6.2 或更新工具链及 macOS 26 或更新 SDK。打包默认使用本机架构。将 `RIAI_UNIVERSAL_SDK` 指向支持 Apple Silicon 和 Intel 的 macOS SDK（例如 macOS 26.5 SDK），即可生成通用版本。

```sh
Scripts/package.sh
open dist/Riai.app
```

也可以打开 `dist/Riai.dmg`，把 Riai 拖入应用程序文件夹。使用本地临时签名，未公证。首次使用请在对应官网登录。Grok 沿用旧版登录数据，另外三个站点各有独立的持久化 WebKit 存储。

「浏览」菜单和左侧 AI 切换区的右键菜单提供「登录」和「在浏览器中打开」。Google 登录支持从主登录页跳到不同地区的账号域名。Riai 按当前网页的登录过程、HTTPS 和完整域名结构判断跳转，无需逐国配置。[Google OAuth](https://developers.google.com/identity/protocols/oauth2/web-server#authorization-errors) 可能拒绝内嵌浏览器。遇到限制时，可以在网站提供的其他登录方式中选择原账号支持的方式，或者在系统浏览器中继续使用。浏览器登录状态不会自动同步到 Riai。

macOS 26 及更新系统使用分层图标，macOS 15 使用标准图标。具备 Xcode 26 或更新版本的 `actool` 时，打包脚本会编译 `Packaging/Riai.icon`。仅使用 Command Line Tools 时，脚本会打入仓库中的 `Packaging/Assets.car`。它沿用 MT-Aigis 的分层结构，角色图层及标准图标的各尺寸均已换成 Riai。

角色前景位于 `Packaging/Riai.icon/Assets/Character.png` 的 1024 像素透明画布内。macOS 26 起由系统渲染圆角底板和背景渐变，角色图层关闭玻璃高光和透光。macOS 15 的底板遮罩在 `Scripts/Icon.swift` 中绘制，角色位于底板之上。

更新角色后，可在 macOS 26 或更新系统上运行 `python3 Scripts/rebuild-icon-catalog.py --scar /path/to/scar --template /path/to/MT-Aigis/resources/Assets.car` 重新生成预编译资源。模板来自 MT-Aigis 提交 `dc829025`，已用 scar 0.5.4 验证。`Scripts/IconPreviews.swift` 通过临时应用获取系统渲染的各尺寸预览。

## 使用

- 在工具栏左侧点击 AI，或按 ⌘1 至 ⌘4，直接进入对应的单窗。工具栏在宽窗口显示图标和名称，窗口宽度小于 1000 点时只显示图标。悬停可查看名称和快捷键。选中图标跟随 macOS 强调色。按住后可左右拖动浮起的玻璃高亮，松手切换到指针下的站点。拖出选择区域后松手或按 Esc 取消。分屏时点左侧已选中的 AI 也会回到单窗。macOS 26 起，AI 切换器和导航按钮各有独立的系统 Liquid Glass 底板。拖动预览不启动中间站点，连续切换会从当前画面转向新目标。切换遵循系统的「减少动态效果」和「减少透明度」设置。
- 打开工具栏右侧的分屏菜单添加站点或显示全部。两个面板可以左右或上下排列，三个时第一块独占左列，四个时使用四宫格。每个站点最多显示一次。拖动分隔线调整大小，双击分隔线恢复等分。
- 点击网页或面板标题选中面板。工具栏、键盘快捷键和收藏操作跟随选中项。按住面板标题栏，拖到另一块上松手即可交换位置。点击面板右上角的放大按钮临时单独显示，从右侧分屏菜单中选择「恢复分屏」返回。放大和还原均从原来的面板位置平滑过渡。隐藏按钮保留当前网页，重新添加时复用。
- 自动保存所选站点、分屏顺序、排列方向、分隔线比例、放大状态和每站缩放。重新启动时恢复这些设置，各网站从各自首页打开。右上角分屏菜单底部和设置里的「重置布局和缩放」都能返回 Grok 单窗和默认缩放。「恢复默认设置」还会恢复系统语言和玻璃样式，关闭全局快捷键和菜单栏入口。两项操作都保留登录和收藏。
- 同一窗口内的输入、上传和发送由各网站独立处理。Riai 不会转发其他面板中的消息或自动代发。单窗切换在同一个原生容器里复用本次已打开的网页，最多四个。隐藏页面留在内存中，由 WebKit 限制后台调度，回到前台时再适应窗口尺寸。未访问的站点不会提前加载。
- 四个站点各自使用持久化 WebKit 存储。重启后，资源能否复用由网站的缓存策略和 WebKit 决定。Riai 不额外保存网页快照或输入内容。退出应用或网页进程被系统回收时，未保存草稿可能丢失。

| 操作 | 快捷键 |
| --- | --- |
| Grok、ChatGPT、Gemini、Claude | ⌘1、⌘2、⌘3、⌘4 |
| 在当前面板新建对话 | ⌘N |
| 收起或展开当前 AI 侧栏 | 工具栏或各面板标题左侧的侧栏按钮，也可用 ⌃⌘S |
| 打开 Grok 搜索 | ⇧⌘F 或聚焦网页后按 ⌘K |
| 收藏或移除当前对话、项目 | ⌘D |
| 后退、前进、重新载入 | ⌘[、⌘]、⌘R |
| 在默认浏览器打开当前对话或首页 | ⇧⌘O |
| 缩放、恢复 | ⌘=、⌘-、⌘0 |
| 偏好设置 | ⌘, |
| 全局唤起 | 在设置中开启 ⌥⌘G |

- 双击主窗口标题栏空白处可铺满当前屏幕的可用区域。再次双击可恢复此前的位置和大小。窗口缩放动画遵循 macOS 的「减少动态效果」设置。跨屏或可用区域改变后，恢复时会尽量让窗口保持在屏幕内。若系统直接以最大化尺寸启动且没有此前尺寸记录，首次还原使用居中窗口。
- Riai 使用 macOS 的浅色、深色和强调色。Grok 网页的主题设为「系统」时也会随系统切换，部分网页强调色使用 macOS 的颜色。
- Riai 默认用 CSS 为各网站原有侧栏、菜单和弹窗应用 Liquid Glass 风格，跟随网页明暗主题和 macOS 强调色。单窗用工具栏开关，分屏用各面板标题左侧的开关。四站网页内已识别的左侧栏开关自动隐藏，关闭玻璃样式后也会保持隐藏。客户端优先触发当前网页已有的侧栏按钮。遇到没有可用开关的固定宽屏侧栏时，也能通过临时样式折叠与还原。登录页面和没有侧栏的页面不提供侧栏功能。可在「浏览」菜单或设置中关闭「使用 Riai 的玻璃样式」，当前页面和输入草稿会保留。
- 样式根据 HTML 弹窗元素、ARIA 角色和浮层标记自动匹配菜单、搜索框、确认对话框和提示。玻璃效果避开弹窗的定位容器和嵌套导航栏。ChatGPT、Gemini、Claude 的侧栏快捷操作、模型选择器、常用按钮和菜单使用单独的样式规则。历史行和内嵌选项保留网站的选中状态。窄屏抽屉使用高遮盖底色，减少正文透出。网站改用自定义结构时，可能需要更新样式规则。
- 「本机收藏」菜单显示已收藏的对话和项目。收藏包含标题与网址，存入当前 macOS 用户的本机偏好，在更换站点账号后仍可见。最近访问记录只驻留内存。网页自身使用 Cookie 和缓存。设置中的清除操作会移除本机收藏和全部四个站点的客户端网站数据，保留云端对话。
- 语音及视频使用网页提供的功能，按需请求系统权限。文件由系统面板选择和保存。若站点验证或登录不兼容，可使用「浏览」菜单切换到系统浏览器。网址分享不会创建公开的会话副本。

## 验证

```sh
Scripts/test.sh
RIAI_LIVE_TEST=1 ASTER_LIVE_TEST=1 Scripts/test.sh -c release
Scripts/test.sh -c release --filter WorkspaceTests.warmSinglePageSwitches
ASTER_BENCH=split Scripts/test.sh -c release --filter Benchmarks.splitWorkspace
Scripts/benchmark.sh
```

测试脚本会为缺少自动插件发现的 Command Line Tools 指定其自带的 Swift Testing 插件。默认网页测试使用本地 HTML 和临时网站存储，另行检查持久存储标识。联网检查使用临时会话，验证公开首页和登录入口，并用 [Google 公布的域名](https://www.google.com/supported_domains) 测试地区路由，不填写任何账号信息。分屏基准记录加载 1 至 4 个模拟页面时的测试宿主占用，并确认放大和恢复后仍是原有四个网页。

单窗切换测试在四个本地页面间轮换 20 次，记录旧网页移出窗口的次数，以及从选择站点到原生视图可见性切换完成的耗时中位数。该时间不含网络加载、网页实际出帧或模型生成回复。测试还会检查草稿、焦点、后台页面尺寸和恢复分屏。

基准测试为纯 WKWebView、Riai 默认网页和 Riai 玻璃样式各启动一个 Release 测试进程。使用 1260 × 820 离屏窗口、500 个模拟内容块和 100 个导航条目，执行 100 次单页路由与标题变更，随后测量 5 秒空闲 CPU。输出的 layout 是首次离屏布局用时，hostMiB 是测试宿主物理内存占用，JSroundtripP95ms 包含网页脚本往返。结果不能推算实际冷启动、云端首字延迟或屏幕帧率。脚本还按 PID 列出运行期间新增的 WebKit 辅助进程 RSS，可能包含并发启动的其他网页，应单独核对归属，避免与宿主的物理内存占用相加。

真实账号验证应使用同一对话、窗口尺寸和网络条件，分别在 Safari、Brave 和 Riai 打开。核对重启后的登录、中文输入、流式长回复、图片和视频、麦克风、上传下载及项目分页。通过活动监视器检查各进程的内存和能耗，用 Instruments 的 Hitches 与 Time Profiler 检查交互性能。客户端通过 OSSignposter 标出跨文档开始与完成，需完整 Xcode 才能使用 Instruments。

## 实现与验证记录

主窗口按需创建最多四个 WKWebView。Riai 在网页加载时为原有侧栏加入样式。网页继续管理侧栏及其菜单，本机收藏由 Riai 单独保存。

| 文件 | 职责与取舍 |
| --- | --- |
| `Package.swift` | 用 SwiftPM 声明 macOS 15 可执行目标与测试目标，不需额外运行时依赖。 |
| `.gitignore` | 排除本机 SwiftPM 缓存、打包产物与 Finder 元数据，构建产物可从源码重新生成。 |
| `Sources/Aster/AsterApp.swift` | 使用 SwiftUI 场景、原生工具栏与菜单。通过 NSViewRepresentable 挂载已有浏览器，视图更新不会触发网页重载。 |
| `Sources/Aster/ServiceSwitcher.swift` | 通过 AppKit 的固定按钮切换站点。选中背景与高光在系统工具栏下单独移动，标签和点击区域留在原位。 |
| `Sources/Aster/Resources/Marks/` | 工具栏使用 [Lobe Icons](https://github.com/lobehub/lobe-icons) 提供的四个单色 SVG，来自 `@lobehub/icons-static-svg` 1.107.0。已为 AppKit 调整尺寸单位和路径参数分隔符。许可文件随应用分发。 |
| `Sources/Aster/AIService.swift` | 声明可保存的站点标识、站点入口、登录跳转规则及固定的 WebKit 存储标识。 |
| `Sources/Aster/WorkspaceModel.swift` | 管理单窗切换、分屏、面板位置和共享偏好。用 UserDefaults 保存布局，区分重置设置和清除网站数据。 |
| `Sources/Aster/PaneGrid.swift` | 布局面板、标题栏侧栏开关、拖动换位和分隔线。macOS 26 起面板按钮使用系统玻璃效果，macOS 15 使用原生材质。 |
| `Tests/AsterTests/WorkspaceTests.swift` | 检查地区跳转与登录隔离、面板拖动、切换、侧栏、布局回读、重置和草稿保留。 |
| `Sources/Aster/WindowZoom.swift` | 使用窗口本地事件检测标题栏双击，排除交互控件、全屏及附属面板。仅在当前窗口生命周期中记录还原尺寸和坐标。 |
| `Sources/Aster/BrowserSession.swift` | 用 WebKit 公开委托和 KVO 处理导航、网站存储、登录弹窗、媒体权限和页面状态。只为弹窗暂建额外浏览器。 |
| `Sources/Aster/Library.swift` | 在主线程合并受限网址与标题，清除查询参数，限定访问记录数量。小规模显式收藏使用 UserDefaults，省去数据库迁移。 |
| `Sources/Aster/Preferences.swift` | 管理应用偏好与网站数据清除。 |
| `Sources/Aster/WebAppearance.swift` | 按网页语义为原侧栏和弹窗应用玻璃样式。在各网站的可见控件中寻找相应的侧栏开关。 |
| `Sources/Aster/FileTransfers.swift` | 通过 WKDownloadDelegate、NSSavePanel 和同目录临时文件完成下载，下载中断时保留原文件。 |
| `Sources/Aster/HotKey.swift` | 用系统热键注册接口接收用户开启的组合键，无需读取全局键盘事件。 |
| `Packaging/Info.plist` | 为本机应用声明包标识、图标、系统版本与相机和麦克风用途说明。 |
| `Packaging/Riai.icon` | Icon Composer 源文件，角色为透明 PNG，背景可独立编辑。 |
| `Scripts/Icon.swift` | 用同一角色生成标准图标的各分辨率资源，打包时转为 ICNS。 |
| `Scripts/package.sh` | 组合 SwiftPM 的 Release 可执行文件与应用资源，临时签名、制盘并校验，供自用安装。 |
| `Scripts/test.sh` | 使用 Swift Testing 和选定工具链中的插件，兼容当前独立命令行工具。 |
| `Scripts/benchmark.sh` | 分进程启动三个 Release 对照组，并单列 WebKit 候选进程，便于排查内存归属。 |
| `Tests/AsterTests/LibraryTests.swift` | 使用隔离的偏好域测试地址分类、数据清除、去重与收藏，不依赖在线账号。 |
| `Tests/AsterTests/BrowserTests.swift` | 在临时 WKWebView 上测试导航、侧栏样式切换、延迟加载、原有控件、删除确认位置、草稿保留和委托注册，另设可选的公开站点检查。 |
| `Tests/AsterTests/WindowZoomTests.swift` | 通过 AppKit 窗口及模拟屏幕坐标检查双击、手动移动、跨屏和还原行为。 |
| `Tests/AsterTests/Benchmarks.swift` | 使用真实 WebKit 加载同一模拟长页面，记录主进程内存、脚本往返和首次布局，便于复现单页切换路径。 |
| `README.md` | 记录安装、快捷键、隐私边界、验证方法和测试结果。 |

### 0.1 版 Release 对照结果

M1 Pro、32 GB、macOS 27.2.1。以下结果来自开发期间同一组离屏测试，每种模式各跑一次，不能据此判断模式之间的稳定性能差距。

| 模式 | 首次布局 | 100 次切换后宿主内存 | 5 秒平均空闲 CPU | 脚本往返 P95 |
| --- | ---: | ---: | ---: | ---: |
| 纯 WKWebView | 127 ms | 22.6 MiB | 0.030% | 5.46 ms |
| 原生基础侧栏 | 362 ms | 61.4 MiB | 0.048% | 1.52 ms |
| 原生增强侧栏 | 410 ms | 52.9 MiB | 0.047% | 1.94 ms |

### 0.2.0 验证

已在登录状态下检查 Grok 首页的项目和聊天分组、分组折叠与展开、原生侧栏收起、切换至网页侧栏及恢复原生侧栏。1260 点宽的测试窗口中，原生侧栏占 224 点，网页内容区占 1036 点。收起后内容区占满 1260 点。通过 AppKit 事件验证双击最大化和原位还原。联网自动测试另行检查了公开首页的输入控件和邮箱登录入口。未发送真实聊天消息。媒体和文件操作、浏览器横向对比、整组进程总占用及长期耗电仍待验证。

原生侧栏的单次 Release 离屏测试中，100 次模拟路由切换始终使用同一个 WKWebView。首次布局 352 ms，切换后测试宿主内存 56.4 MiB，5 秒平均空闲 CPU 0.056%，脚本往返 P95 为 11.16 ms。测试页面使用 100 个模拟链接，未模拟登录后页面的全部行为。此轮只测了原生侧栏，跨版本比较需要在相同负载下重复测量。
