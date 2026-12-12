# Aster

个人自用的 macOS 客户端。使用 SwiftUI、AppKit 和系统 WebKit 打开 [grok.com](https://grok.com/)，无需开发者 API 密钥。Aster 与 Grok 官方无隶属关系。

## 运行

需要 macOS 26 或更新系统、Swift 6.2 或更新工具链及 macOS 26 以上 SDK。已在 Apple Silicon 上构建。使用本机架构生成应用和磁盘映像。

```sh
Scripts/package.sh
open dist/Aster.app
```

也可以打开 `dist/Aster.dmg`，把 Aster 拖入应用程序文件夹。使用本地临时签名，未公证。首次使用请在网页中选择邮箱登录。WebKit 使用独立的持久化网站数据，无法直接继承 Safari 的登录状态。

## 使用

| 操作 | 快捷键 |
| --- | --- |
| 新对话 | ⌘N |
| 网页与原生侧栏切换 | ⌃⌘S |
| 筛选侧栏 | ⇧⌘F |
| 搜索完整历史与媒体 | 聚焦网页后按 ⌘K，由官网处理 |
| 收藏或移除当前对话、项目 | ⌘D |
| 后退、前进、重新载入 | ⌘[、⌘]、⌘R |
| 在默认浏览器打开当前对话或首页 | ⇧⌘O |
| 缩放、恢复 | ⌘=、⌘-、⌘0 |
| 偏好设置 | ⌘, |
| 全局唤起 | 在设置中开启 ⌥⌘G |

- 默认原生侧栏展示本机收藏和本次访问的最近 100 个对话、项目。网页侧栏仍可手动收起。点击「完整历史与项目」展开完整网页，使用官网的分页、搜索、重命名、删除等操作。
- 仅在有权适配网页时启用「同步当前网页侧栏」。该功能默认关闭，受 [Grok 使用规则](https://spacexsi.com/legal/acceptable-use-policy) 及网页版本影响。只同步当前已载入的导航标题、项目与链接，最多 200 条。无完整性保证。若检测失败、布局变化或窗口太窄，恢复网站布局。可随时按 ⌃⌘S 退出适配。
- 原生侧栏不保存聊天正文。收藏包含标题与网址，存入当前 macOS 用户的本机偏好，在更换 Grok 账号后仍可见。最近访问和同步列表只驻留内存。网页自身仍会使用 Cookie 和缓存。设置中的清除操作同时移除本机收藏和客户端网站数据，保留云端对话。
- 语音及视频使用网页提供的功能，按需请求系统权限。文件由系统面板选择和保存。若站点验证或登录不兼容，可使用「浏览」菜单切换到系统浏览器。网址分享不会创建公开的会话副本。

## 验证

```sh
Scripts/test.sh
ASTER_LIVE_TEST=1 Scripts/test.sh -c release
Scripts/benchmark.sh
```

测试脚本会为缺少自动插件发现的 Command Line Tools 指定其自带的 Swift Testing 插件。默认测试使用本地 HTML 和临时网站存储。联网检查只验证未登录首页的可见输入控件和邮箱登录入口，不填写任何信息。

基准测试为纯 WKWebView、基础侧栏和增强侧栏各启动一个 Release 测试进程。使用 1260 × 820 离屏窗口、500 个模拟内容块和 100 个导航条目，执行 100 次单页路由与标题变更，随后测量 5 秒空闲 CPU。输出的 layout 是首次离屏布局用时，hostMiB 是测试宿主物理内存占用，JSroundtripP95ms 包含网页脚本往返。结果不能推算实际冷启动、云端首字延迟或屏幕帧率。脚本还按 PID 列出运行期间新增的 WebKit 辅助进程 RSS，可能包含并发启动的其他网页，应单独核对归属，避免与宿主的物理内存占用相加。

真实账号验证应使用同一对话、窗口尺寸和网络条件，分别在 Safari、Brave 和 Aster 打开。核对重启后的登录、中文输入、流式长回复、图片和视频、麦克风、上传下载及项目分页。通过活动监视器检查各进程的内存和能耗，用 Instruments 的 Hitches 与 Time Profiler 检查交互性能。原生导航通过 OSSignposter 标出跨文档开始与完成，需完整 Xcode 才能使用 Instruments。

## 实现与验证记录

本分支从空仓库建立。所有源码、测试、打包脚本均为新增，未改动已有用户配置或远端仓库。数据流如下。

```text
窗口、快捷键、侧栏 → BrowserSession → 主 WKWebView ⇄ grok.com
                         ↑                │
   原生侧栏 ← Library ← 页面网址与标题 ────┤
                 ↑                        │
                 └ 可选 WebAdapter ← 已载入的导航链接
                 │
                 └ 手动收藏 ⇄ 本机 UserDefaults
```

| 新增文件 | 职责与取舍 |
| --- | --- |
| `Package.swift` | 用 SwiftPM 声明 macOS 26 可执行目标与测试目标，不需额外运行时依赖。 |
| `.gitignore` | 排除本机 SwiftPM 缓存、打包产物与 Finder 元数据，构建产物可从源码重新生成。 |
| `Sources/Aster/AsterApp.swift` | 使用 SwiftUI 场景、菜单和可调整宽度的分栏。通过 NSViewRepresentable 挂载已有浏览器，视图更新不会触发网页重载。 |
| `Sources/Aster/BrowserSession.swift` | 用 WebKit 公开委托和 KVO 处理导航、网站存储、登录弹窗、媒体权限和页面状态。只为弹窗暂建额外浏览器。 |
| `Sources/Aster/Library.swift` | 在主线程合并受限网址与标题，清除查询参数，限定访问记录数量。小规模显式收藏使用 UserDefaults，省去数据库迁移。 |
| `Sources/Aster/Sidebar.swift` | SwiftUI 列表筛选、上下文菜单和偏好设置从同一份状态读取，本机范围和官网入口分开展示。 |
| `Sources/Aster/WebAdapter.swift` | 用独立 WKContentWorld 和受限消息通道传送侧栏元数据。观察范围局限于导航元素，结构异常时撤销临时样式并移除监听。 |
| `Sources/Aster/FileTransfers.swift` | 通过 WKDownloadDelegate、NSSavePanel 和同目录临时文件完成下载，下载中断时保留原文件。 |
| `Sources/Aster/HotKey.swift` | 用系统热键注册接口接收用户开启的组合键，无需读取全局键盘事件。 |
| `Packaging/Info.plist` | 为本机应用声明包标识、图标、系统版本与相机和麦克风用途说明。 |
| `Scripts/Icon.swift` | 用 Core Graphics 生成各分辨率的原创图标，打包时转为 ICNS。 |
| `Scripts/package.sh` | 组合 SwiftPM 的 Release 可执行文件与应用资源，临时签名、制盘并校验，供自用安装。 |
| `Scripts/test.sh` | 使用 Swift Testing 和选定工具链中的插件，兼容当前独立命令行工具。 |
| `Scripts/benchmark.sh` | 分进程启动三个 Release 对照组，并单列 WebKit 候选进程，便于排查内存归属。 |
| `Tests/AsterTests/LibraryTests.swift` | 使用隔离的偏好域测试地址分类、数据清除、去重、收藏和消息验证，不依赖在线账号。 |
| `Tests/AsterTests/BrowserTests.swift` | 在临时 WKWebView 上测试改名、导航、前后台、网页回退、草稿保留、权限及文件委托注册，另设可选的公开站点检查。 |
| `Tests/AsterTests/Benchmarks.swift` | 使用真实 WebKit 加载同一模拟长页面，记录主进程内存、脚本往返和首次布局，便于复现单页切换路径。 |
| `README.md` | 记录安装、快捷键、隐私边界、验证方法和测试结果。 |

### 一次 Release 对照结果

M1 Pro、32 GB、macOS 27.2.1。以下结果来自开发期间同一组离屏测试，每种模式各跑一次，不能据此判断模式之间的稳定性能差距。

| 模式 | 首次布局 | 100 次切换后宿主内存 | 5 秒平均空闲 CPU | 脚本往返 P95 |
| --- | ---: | ---: | ---: | ---: |
| 纯 WKWebView | 127 ms | 22.6 MiB | 0.030% | 5.46 ms |
| 原生基础侧栏 | 362 ms | 61.4 MiB | 0.048% | 1.52 ms |
| 原生增强侧栏 | 410 ms | 52.9 MiB | 0.047% | 1.94 ms |

独立运行的 Release 联网检查验证了首页可见的输入控件和邮箱登录选项。另已验证应用后台启动、退出、DMG 校验、只读挂载及可执行文件一致性。没有登录私人账号。真实聊天、账号持久化、媒体和文件操作、完整桌面交互、浏览器横向对比、整组进程总占用及长期耗电仍待验证。
