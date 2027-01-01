# Mado C 设计状态稿

这里是应随仓库提交的 **27份正式静态状态稿**，与上一级的交互原型分开维护。目录内容不依赖 `.stitch/`、登录凭据、Stitch CLI 或远程图片。

## 打开

项目根目录运行以下任一方式：

```sh
# 与交互原型使用同一服务
python3 -m http.server 4311 --bind 127.0.0.1 --directory design
# 地址：http://127.0.0.1:4311/prototypes/picsee-browser/states/index.html

# 单独预览状态稿，兼容原4313地址
python3 -m http.server 4313 --bind 127.0.0.1 --directory design/prototypes/picsee-browser/states
# 地址：http://127.0.0.1:4313/index.html
```

也可用 `npm run preview:prototype` / `npm run preview:states`。请经HTTP打开，索引需要读取本地manifest；不以双击file://作为验收方式。

## 素材分工

| 路径 | 作用 | 是否提交 |
| --- | --- | --- |
| `manifest.json` | 唯一页面目录：名称、文件、视口、来源类别及每页 HTML 的 SHA256 | 是 |
| `index.html` | 从manifest加载的浏览索引，不另维护一份页面列表 | 是 |
| 28个同名HTML | 正式静态状态；不声明按钮行为已实现 | 是 |
| `journeys.html` | 用户旅程图，是[计划 §1.6](../../../../docs/PICSEE_DEVELOPMENT_PLAN.md)旅程索引的视图（ADR-013），两者不一致时以 §1.6 为准；卡片只引用本目录的状态稿，不显示实现进度（进度看功能账簿）。不是状态稿，不进 `manifest.json`，由 `index.html` 链接 | 是 |
| `home-image-wall.html` | 首页图片墙参考稿，图片墙外观的来源：2026-10-30 用户在三个方向中选定 C（斜置拼贴、缓慢漂移）并要求放大（「选C，但是图片墙可以放大」），之后定为「C 取代 B4 外观，保留拖入反馈」（[grilling 记录](../../../../docs/plans/20261030-bottom-bar-home-wall-grilling.md)，spec #311）。正式状态是 21 `first-launch.html`（#317），`design:check` 从本页读取倾斜、透明度、圆角、阴影和漂移的期望值；21 的中央是 B4 的，不取本页的中央（#441）。`?theme=dark` 看深色。**不是状态稿，不进 `manifest.json`**；App 对照 21，不对照本页。原型在分支 `prototype/footer-transparent` | 是 |
| `grid-footer-fill.html` | 打开文件夹后的常驻底栏参考稿，80% 底栏外观的来源：2026-10-30 用户选定「填充 80%（很实）」、不要顶部分隔线（「不要，靠 80% 底色区分」），只有未打开文件夹的窗口没有底栏（「只有未打开文件夹的窗口没有底栏」），spec #311。正式状态是 11/12 和其他画网格底栏的页面（#317），`design:check` 从本页读取填充、分隔线和左侧竖线的期望值。`?theme=dark` 看深色。**不是状态稿，不进 `manifest.json`**；App 对照这些正式页，不对照本页。原型在分支 `prototype/footer-transparent` | 是 |
| `assets/images/`、`assets/manifest.json` | 13个按内容哈希命名的共享图片，替代95处重复base64 | 是 |
| `_ds/` | 设计系统编译后的运行时副本，由import工具同步 | 是，保证预览可直接运行 |
| `vendor/` | 固定版本React预览依赖；不是原生App依赖 | 是 |
| `provenance/stitch.json` | 原始Stitch screen IDs与打包前后哈希，不含凭据或签名下载URL | 是 |
| `_d_meta.json` | 设计系统绑定与资产索引 | 是 |

图片来源及摄影师链接见 [ASSETS.md](../ASSETS.md)。状态稿使用既有示例图及其缩略版；提取时保持原始图片字节，未改变构图。原型文件名、日期等演示信息不代表真实EXIF。

## 页内子情况

22、24、26 三页按 [ADR-014](../../../../docs/adr/0014-recoverable-folder-states-in-window.md) 把子情况放在同一页里，35、36 两页（#214，spec #212）、21、11、12 三页（#317，spec #311）和 37、38、39 三页（#680）同样如此；用查询参数切换，不带参数的地址就是主状态，`sha256` 固定的也是它的字节。按钮没有行为。

| 页面 | 不带参数 | 子情况 |
| --- | --- | --- |
| `empty-folder.html`（22-BD） | 这一层有子文件夹：子文件夹卡片、「包含子文件夹浏览」「选择其他文件夹…」，内容区可拖入 | `?case=no-subfolders` 最近打开的文件夹；`?drag=over` 拖入时的提示 |
| `permission-denied.html`（26-BC） | 授权失效：侧栏该文件夹变灰带 ⚠、子文件夹收起（› 与 `aria-expanded="false"`）；「重新选择文件夹…」「选择其他文件夹…」。侧栏「个人收藏」「最近查看」两行和「侧栏里的收藏和最近查看不受影响。」标为 **PENDING(P3-14)**：它们随 P3-14（J4）落地，P2-08c 验收不含（ADR-014） | `?cause=volume` 外接磁盘未连接；`?cause=missing` 找不到；`?cause=unknown` 原因分不清时的「无法访问此文件夹」；`?case=moved` 26M-C 同卷移动或改名后跟随，网格上方的提示条（不是权限失败）。各子情况同样带 PENDING(P3-14) 标注 |
| `folder-loading.html`（24） | 正在读取：进度、「取消读取」持有初始键盘焦点（#443） | `?case=failed` 读取失败 · 24F-A（#236 用户选定）：读取中途停止、授权根仍可读时，内容区居中写「没能读完“待整理”」和一句说明，「重试」为主按钮并持有键盘焦点，另有「选择其他文件夹…」；不显示部分网格，侧栏该文件夹与底栏都不显示部分计数，底栏写「读取未完成」。授权根不可读属于 26 |
| `settings.html`（35 设置 · B） | 设置窗口，左侧边栏（用户：「选B」）选中「通用」：外观、始终显示大图工具、语言说明。缓存大小、版本与构建号、上次检查时间都是示例，旁边标「示例」。App 还没有的控件置灰、不可聚焦并标「即将推出」（用户：「显示但置灰」）：「显示」三项（PREF-03）、「更新」的自动检查与立即检查（DIST-05）、「关于」的三个链接 | `?section=general\|display\|capture\|cache\|update\|about` 选中对应分类；「显示」与 15 页面板是同一组偏好。`?section=capture`「截图」（#680/#682，在「更新」之前，决定 5.1）：设置方案 A，一张表单分四组（截图工具条、截图之后、全局快捷键、文字识别），在固定大小的窗口里滚动；控件画的是 #682 的目标状态，不标「即将推出」；录屏权限状态下是决定 5.7 的原句。云端识别开关画成关闭并带「未填写密钥」：保存密钥并同意后才能打开（ADR-0019）；它的说明写明 ADR-0019 要求的披露：百度账号需要实名认证，百度文档列出的证件只有中国大陆证件，图片保存多久、中国大陆以外能否使用目前都未经确认。截图文件夹默认显示路径原文 `~/Downloads`（ADR-0018，grilling 3.3）。`?section=capture&bar=off` 关闭截图工具条：工具条组其余设置、截图之后、全局快捷键变灰、不可编辑但仍可见（决定 5.2，owner：「变灰，不能改」）；文字识别不变灰、仍可编辑（owner 2026-11-13：「文字识别不变灰」）：看图时的识别文字不需要工具条，云端识别只有一个全局开关（ADR-0019）；`?section=capture&scroll=ocr` 滚到文字识别（百度 OCR，未保存密钥：「测试」置灰并显示提示「填写并保存 API Key 和 Secret Key 后可测试。」）。百度 OCR「测试」（#1184，spec #1183，owner「先补状态稿」）：`?section=capture&scroll=ocr&case=saved` 已保存密钥、未测试，「测试」在已保存密钥那一行、「移除访问密钥」左边；`case=testing` 按钮变「取消」，转圈并显示「正在测试…」；`case=ok\|auth\|permission\|quota\|rate\|unreachable\|offline\|unknown\|cloudoff` 在密钥行下面显示一行结果（文案逐字取自 #1183），✓/⚠ 由状态样式画出，不在文案里；没有同意框的子情况（owner「去掉，没同意就不发送」）。加 `&lang=en` 时只有「测试」按钮、结果行和提示用英文，页面其余部分仍是中文。带 `scroll=ocr` 时 `case` 只作用于文字识别，表格识别显示默认状态；其余情况下 `case` 属于表格识别 |
| `capture-bar.html`（37 截图工具条 · A） | 整块屏幕（1280×800）：系统菜单栏、另一个 App 的窗口，Capture Bar 浮在上面：拖动把手、区域截图、窗口截图、全屏截图、识别文字、识别表格、打开 Mado、收起到菜单栏，最右是「更多」（…，#1012）。截图助手每次启动都是展开的工具条（#1010）。画的是默认位置：鼠标所在显示器的顶部居中、菜单栏下 32 px；拖动后按显示器记住位置（grilling 2.2）。#682 只断言工具条的尺寸与内部布局，不断言屏幕位置 | `?hover=region` 悬停填充和提示（名称与快捷键；固定稿写的是 #685 的 ⌃⇧⌘1，默认已改为 ⌃⌥1，#717）；`?state=collapsed` 收起，只剩菜单栏图标，名称「截图工具条」，没有悬停提示；点图标打开菜单，不直接恢复工具条（#984、#1011）；`?state=collapsed&menu=1` 菜单栏图标的菜单：显示截图工具条 / 打开 Mado / 分隔线 / 退出截图工具条；`?menu=1` 工具条菜单（点「更多」或在工具条上右键，#1012）：收起到菜单栏 / 打开 Mado / 分隔线 / 退出截图工具条。「退出截图工具条」把设置里「显示截图工具条」开关关掉，截图助手退出、登录时不再启动；Mado 没有运行也可以（#984）。菜单外观取 #984 一次性原型方案 B；`?state=denied` 录屏权限被拒：工具条下的说明与「打开系统设置」，区域截图与菜单栏图标带红点 |
| `capture-thumbnail.html`（38 截图缩略图 · A） | 截图后右下角的 Capture Thumbnail（存储打开）：240 宽的带框缩略图和下方「已存到 ~/Downloads · 已拷贝」 | `?hover=1` 悬停：变暗，出现 拷贝、标注、在 Mado 中打开、识别文字、移到废纸篓；`?save=off` 存储关闭并悬停：「存储」排第一（决定 3.5），状态行「只在剪贴板里 · 没有存储」；`?kind=text` 识别文字后的「已拷贝 N 个字符」与引擎标签「本机识别」；`?kind=text&engine=cloud` 同一通知，引擎标签为「百度云识别」：结果总会标明用了哪个引擎（grilling 3.2，可与 `panel=1` 组合）；`?kind=text&panel=1` 点开后的可编辑文字面板；`?kind=notext` 「未找到文字 · 剪贴板没有改变」（与 EXT-05 一致）。本页画的是截图后屏幕角落的位置（右 20、下 20）；看图窗口里的识别文字通知与面板（EXT-01）底边改在缩放组上方 8 pt、仍距右 20，不遮挡缩放组（owner 2026-11-15：「移到缩放组上方（推荐）」） |
| `annotate.html`（39 标注模式 · D） | 大图窗口的 Annotate Mode：右侧竖排工具条（选择 \| 箭头 矩形 文字 荧光笔 画笔 遮挡 裁剪 序号 \| 撤销 重做 \| 拷贝 存储 \| 完成），图片适应工具条左边的区域；矩形工具选中，有五个标记（两个矩形、一个箭头、序号 1、一段文字）。悬停提示带单字母快捷键 V A R T H P M C N（决定 5.5） | `?tool=redact` 遮挡选项浮层：马赛克/实色块、强度和常驻的可还原提示（决定 5.4）。强度滑块不带数值范围或数值标签：最低强度由 #693 的实现者在测试素材上测量，写进它的验收（决定 5.3）；画出来的马赛克只是示意；`?tool=redact&style=solid` 实色块；`?saved=1` ⌘S 之后的存储 HUD（同 `?hud=saved`）；`?sheet=unsaved` 有未存储标记时按 Esc：不存储 / 取消 / 存储。#1219（spec #1218，#1204 变体 C）：`?hud=copied` 拷贝后的 Result HUD「已拷贝」（148×148，不接收点击）；`?hud=saved` 存储 HUD：✓、「已存储为」、实际写入的文件名、「在访达中显示」（HUD 里唯一的 Tab 停靠点），宽不超过 360；`?name=long` 长文件名中间省略，完整文件名留在 title 与 aria-label；`?name=short` 短文件名时 HUD 仍宽 148（CSS `min-width`）；HUD 在让出工具条后的图片区居中（窗口减去右侧 64，四周 16），不遮工具条；材质同工具条（panel 72% 与工具模糊）、`--radius-popover`、`--shadow-soft`。`?busy=copy`、`?busy=save` 超过 0.3 秒后被按的按钮里显示 12 px spinner（aria-busy、「正在拷贝」「正在存储」），按钮尺寸不变，其他按钮外观不变（输入被丢弃，不是禁用；可以继续画，结果用点击时的标记）；`?panel=1` 会弹存储面板时按钮写「存储…」（12 px），只在这时存储按钮宽 44（工具条内宽 48 每侧减 2），工具条宽 48 与右侧 64 不变，`?busy=save&panel=1` 也是 44；`?state=hover`、`?state=pressed`、`?state=focus` 在四个样本（箭头、选中的矩形、拷贝、存储）上画悬停、按下、聚焦，与实时 :hover/:active/:focus-visible 共用规则；`?state=disabled` 撤销、重做、拷贝、存储的禁用样式；`?window=small` 440×360 小窗口；`?lang=en` 英文文字按钮与 HUD 文案；`?motion=reduced`、`?transparency=reduced`、`?contrast=more` 对应减少动态效果、降低透明度、增强对比度（另有同名 @media 规则）。计时（1.2 s、3 s、0.3 s）写在页面头注释里。新的结果替换当前 HUD，标记改变或离开时去掉存储 HUD；例外（决定 3）：离开时只有存储成功才显示，在未存提示（`?sheet=unsaved`）里选存储（保存副本）后，离开后在查看器上显示同一个存储 HUD（在查看器图片区居中，3 秒，悬停或键盘/辅助功能焦点在其上时不消失）；没有要存的内容时完成不显示 HUD。本页只画标注模式这一侧。增强对比度时带边框的按钮（`.btn`，如「在访达中显示」、提示里的不存储/取消）边框改用 `--color-control-border`，深浅外观都至少 3:1。旧的「已存储为」顶部提示条（`.save-confirmation`）不再是标注状态；查看器的「导出…」与 ⌘S 保存副本仍用它，CSS 与标记保留在本页。窗口矮到放不下工具条（约 530 以下）时，工具条在自身内部滚动（`max-height` + `overflow-y: auto`），本页不另设矮窗口子情况 |
| `table-entries.html`（40 识别表格 · 入口） | 整块屏幕，画识别表格的四个入口（grilling 决定 2，J6） | `?entry=bar` 截图工具条 A（悬停提示「截图并识别表格 ⌃⌥5」）；`?entry=menu` 显示菜单「识别表格…」；`?entry=panel` 文字面板「按表格重新识别」；`?entry=thumbnail` 截图缩略图「识别表格」。快捷键是占位 |
| `table-flow.html`（41 识别表格 · 流程） | 识别表格的对话框和结果（grilling 决定 3、8、9、11），背景是被识别的图片 | `?case=setup` 首次使用；`off` 云识别关闭；`consent` 首次发送前同意（写出主机名）；`working` 识别中；`result` 结果面板（原图对照、可改单元格、行列数、「第一行是表头」开关，默认开；`&header=off` 为关：第一行不加粗、行列数不写「含表头」）；`edited`、`copied`、`more`；`fail-key`、`fail-none`、`fail-cut`、`fail-offline`、`fail-big` 各种失败。35 设置「截图」里的「表格识别」组见 `settings.html?section=capture&scroll=table&case=…`；说明文字在帮助网站（`site/`） |
| `shortcuts.html`（36 键盘快捷键 · C） | 帮助 → 键盘快捷键打开的只读窗口（用户：「选 C」），三张卡片：文件与窗口（任何时候）、网格（浏览文件夹时）、大图（查看一张图片时）；没有搜索 | `?card=files\|grid\|viewer` 给该卡片加虚线描边，只用于对照，App 没有这个状态 |
| `crop-viewer.html`（#1050 裁剪 · A） | 查看器底部工具收起，居中显示尺寸、取消和确认；图片下方为裁剪栏留出 64 pt，八个手柄半露在图片外；固定比例和删中段留待 #1051 与 #994 | `?theme=light\|dark&lang=zh\|en` 对照两种外观和语言 |
| `first-launch.html`（21 首次打开） | 首页：没有底栏和侧栏，中央是 B4 的拖入提示「把照片文件夹拖到这里」和「选择文件夹…」「或按 ⌘O」，两行相距 18 pt，没有格式标签行（#441，用户：「打开首页的这行字我不喜欢，删掉」「B4 centre; re-pin page 21 (Recommended)」）；图片墙在中央后面缓慢漂移，「减弱动态效果」时不动 | `?drag=over` 拖入时：图片墙淡到 40%，提示改为「松开即可打开」并用强调色，虚线框用强调色；`?theme=dark` 深色 |
| `grid-light.html`、`grid-dark.html`（11/12 网格） | 底栏盖在网格上，窗口底色 80%，没有顶部分隔线 | `?scroll=behind` 多两行图片并把一行滚到底栏后面；`?transparency=reduced` 「减弱透明度」时底栏 100% |

22、24、26、35、36、21、37、38、39 都接受 `?theme=dark`；11/12 各是一种外观。35、36 由分支 `prototype/shortcuts-sheet` 上的 `prototype-settings.html?variant=B`、`prototype-shortcuts.html?variant=C` 定稿而来，原型文件不进本目录。15 页面板里的「键盘快捷键」入口已去掉（用户：「Page 15 中去掉快捷键入口」）。

`shortcuts.html` 每一行的 `data-shortcut` 写它对应的命令（`command:<CommandID>`、`menu:<菜单标题>` 或 `key:<按键处理>`，多个用 `|` 分隔）。`scripts/design/shortcut-model.mjs` 从 `CommandID.swift`、`App/Commands/CommandMenu.swift`、`ChromeWindowCommands.swift` 读出菜单快捷键，与页面逐行比较：页面上每个 `<li>` 都算一行，没有 `data-shortcut` 的行、行外的按键、多一行、少一行或按键不同都失败。`App/` 与 `Packages/MadoKit/Sources` 里每处 `keyDown` 的 `case`、`keyCode ==` 和 `.onKeyPress` 处理的按键，都要在该脚本的 `KEY_SITES` 里登记为页面上的某一行或写明不列入的理由（如聚焦控件内的 Tab/Space/Return、侧栏分隔条的方向键）；新增未登记的按键或登记的按键消失都失败。不比较：`keyDown` 里的修饰键变体（网格里 ⇧/⌘ 加方向键），以及同一文件里同一按键的第二处处理。编辑菜单的撤销、剪切、拷贝、粘贴、全选只作用于搜索框，不列入。

## #680 · 截图与标注（37–39 与 35「截图」）

来源：一次性原型分支 `prototype/680-capture-ui` 上的 `design/prototypes/capture-proto/`（提交 `96b47f79`），原型文件不进本目录。Owner 2026-11-13 在原型里选定设置 A、截图工具条 A、缩略图 A，标注模式改为第四种：「A A A .the fourth: 标注模式工具栏放在右边竖排，重新更新这个Prototype」；随后「好，做固定设计稿，然后派 #682 和 #690，设计稿风格与已有页面风格一致设计稿补充到 design 相关文件夹，update user journey」。决定见 [grilling 记录](../../../../docs/plans/20261113-capture-annotation-ocr-grilling.md)（第 2–5 组）与 spec #680。原型里的方案切换器、底部说明栏、「已选/未选」标记和状态行不进状态稿。

- 37、38 是整块屏幕，不是 Mado 窗口：背景用共享图片 `b2b2e3fddb8288fe4613.jpg` 当桌面，画一个示例文稿窗口。39 是大图窗口本身（同 13），图片 `b3525a0437e56edf3a3f.jpg`。
- 颜色都用 `_ds` token。以下是接受的例外（#680 r1）：38 缩略图悬停时的深色遮罩（黑 55%）和遮罩上的白色按钮文字；39 实色块遮挡（纯黑，导出时就是黑色）；39 的标记颜色全部固定、不用主题 token，深浅外观都一样：annotation red 固定为 `--color-danger` 浅色值 `#dc2626`（描边、填充、文字），序号数字和文字标记的描边（halo）固定为白色 `#fff`。标记是图片内容，拼合后的 Annotated Copy 不能随 App 外观变化。
- **按下填充例外**（#1219 M1，不新增 token）：39 的按下样式没有语义 token，状态稿直接写配方，原生实现照下面的值，不要另造。理由：按下是悬停的下一步，沿用悬停 token 的同一方向再加深一档；为一个页面的按下态新增全局 token 会改动 `_ds` 与所有固定页面的 SHA，超出 #1219 范围。若以后别处也要按下态，再提议 token 并同步本例外。
  - 普通按钮与未选中的工具（悬停 `--color-hover`）：按下 `color-mix(in srgb, var(--color-text) 16%, transparent)`。浅色 = `#1a1a1a` 16% 不透明度；深色 = `#e5e7eb` 16% 不透明度，叠在工具条材质上。
  - 填充按钮与选中的工具（存储、选中的工具；悬停 `--color-accent-fill-hover`）：浅色按下 `color-mix(in srgb, var(--color-accent-fill) 76%, var(--color-text))` = `#2251b9`；深色按下 `color-mix(in srgb, var(--color-accent-fill) 76%, #000)` = `#163ba4`。深色的悬停 token 本身就与 `#000` 混合，按下沿同一方向；若改与深色文字色 `#e5e7eb` 混合，填充变浅，白色 12 px 文字只有 4.38:1，不到 4.5。两种外观上白字都 ≥ 4.5:1（测试按工具条叠在 `--color-bg` 上计算）。
- #682 / #690 的度量写在下表（#680 r2），按页面 + 查询参数在 1280×800 视口用 `getBoundingClientRect` 测量，记为 [x, y, w, h]，单位 CSS px（= 原生 pt）。页面 CSS 仍是唯一 oracle；下表与 CSS 不一致时以 CSS 为准，并修正下表。

| 页面 / URL | 元素 | 值 |
| --- | --- | --- |
| 37 `capture-bar.html` | `.capture-bar` | [473.5, 56, 333, 40]：水平居中，顶部 56 = 菜单栏 24 + 32；padding 4，按钮间距 2，圆角 `--radius-popover`；所有按钮只有图标（owner 2026-11-24，选 A），名称和快捷键在悬停提示里；最右的「更多」34×32（#1012，owner 2026-12-05「Accept ~333 pt」） |
| 37 同上 | 拖动把手 `.grip`；`[data-action=region]` | 把手 32×32；动作按钮 34×32、只有 18 的图标，区域截图按钮 [511.5, 60, 34, 32]；动作依次为区域、窗口、全屏、识别文字、识别表格，分隔线后是打开 Mado、收起、更多 |
| 37 `?menu=1` | 工具条菜单 `#bar-menu` | [597, 102, 210, 99] |
| 37 `?state=collapsed` | 菜单栏图标 `#menubar-icon` | 图标 [1162.7, 1, 26, 22]，可访问名称「截图工具条」；收起状态不画提示 |
| 37 `?state=collapsed&menu=1` | 图标菜单 `#icon-menu` | [979, 27, 210, 99] |
| 38 `capture-thumbnail.html` | 角落 `#corner`；缩略图 `.thumb` | 右 20、下 20；缩略图 [1020, 595, 240, 156]，边框 3 `--color-panel`，圆角 8 |
| 38 `?hover=1` | 关闭按钮 `#thumb-close` | [1027, 602, 20, 20]：距缩略图外框左上 (7, 7)，即边框 3 内再 4 |
| 38 `?kind=text&panel=1` | 文字面板 `#panel` | 宽 380，右 20、下 20 |
| 39 `annotate.html` | 图片 `#annotate-image` | [352, 16, 512, 768]：1600×2400 按 0.32 缩放，适应工具条左边区域（右侧留 64，四周 16） |
| 39 同上 | 工具条 `.annotate-strip` | [1220, 146, 48, 508]：右 12、垂直居中；border-box 宽 48 = padding 4 + 内容 40 + padding 4，无边框；按钮间距 2 |
| 39 同上 | 工具按钮；文字按钮；分隔线 `.hsep` | 工具 32×32（矩形 x 1228, y 229；遮挡 x 1228, y 365）；拷贝/存储/完成 40×26（`?panel=1` 写「存储…」时存储 44×26，见下）；分隔线 24×1，上下 margin 4 |
| 39 `?hud=copied` | 拷贝 HUD `#result-hud[data-kind="copied"]` | [534, 326, 148, 148]：在图片区（x 16…1200，y 16…784）居中；✓ 44×44，「已拷贝」14 px / 500，间距 8；圆角 `--radius-popover`；不接收点击 |
| 39 `?hud=saved` | 存储 HUD `#result-hud[data-kind="saved"]` | 约 [514.2, 316, 187.6, 168]（宽随文件名，CSS `min-width: 148px`、`max-width: 360px`）：padding 20 24 16，间距 8；「已存储为」14 px / 500，文件名 12 px / 400，「在访达中显示」高 24、上边多 4；中心 (608, 400) |
| 39 `?hud=saved&name=long&window=small` | 同上，440×360 | 约 [19.3, 95.5, 337.5, 169]：宽受图片区限制（440 − 64 − 32 = 344），文件名中间省略；工具条 [380, 12, 48, 336] 不被遮挡 |
| 39 `?hud=saved&name=short` | 同上，短文件名 `.hud-name` | HUD [534, 316, 148, 168]：文件名 `a-annotated.png` 只有约 92 宽，HUD 仍取最小宽 148，中心 (608, 400) |
| 39 `?panel=1` | 存储按钮 `[data-action="save"].opens-panel` | [1222, 585, 44, 26]：只在写「存储…」/“Save…”时宽 44 = 工具条宽 48 − 每侧 2，水平居中；工具条仍 [1220, 146, 48, 508]，右侧留 64 不变；高、字号和其他按钮不变。原生 12 pt 系统字体实测：存储… 33.5、Save… 36.8，每侧至少 3.6。`?busy=save&panel=1` 同样 44 |
| 39 `?tool=redact` | 选项浮层 `#tool-options` | [972, 311, 236, 139.6]：右边 1208，与工具条间隔 **12**；尖角对准遮挡工具中心 |
| 39 `?tool=redact&style=solid` | 同上 | [972, 332, 236, 97.8] |
| 39 `?saved=1` | 存储 HUD `#result-hud[data-kind="saved"]` | 同 `?hud=saved`：约 [514.2, 316, 187.6, 168]，在图片区居中。旧的顶部提示条 `.save-confirmation` 不再是标注状态，本页不显示它 |
| 39 `?sheet=unsaved` | `.sheet` | [440, 0, 400, 142]，贴顶，带 `--color-scrim` |
| 39 两种外观 | 标记 | 描边 3；红 `#dc2626`，序号数字与文字 halo `#fff`（上一条） |
| 35 `settings.html?section=capture` | 截图面板 | [440, 158, 580, 482]，内部滚动，scrollHeight 约 1516（含「表格识别」组和文字识别的「测试」与提示，#1184 本机 Chromium 实测；每条提示一行，细节在帮助网站） |
| 35 同上 | 表单 | 两列 120 + 392，列距 16，行距 14；标签右对齐止于 x 586，控件从 x 602 开始 |
| 35 同上 | 工具条开关 `[data-bar-switch]`；5.7 原句 `[data-macos15-line]` | 开关 32×18 于 (602, 244.5)；原句 [602, 394.8, 392, 18]（一行） |

### #1250 · 截图云识别状态（P7-12，EXT-04/05，PREF-01）

下表是原生票 #1251–#1254 的固定地址与选择器。所有地址可加 `&theme=dark`、`&lang=en`（无其他查询参数时用 `?`）；35 页 1280×800，设置窗口 760×520、表单值列宽 392。38 页 1280×800，通知使用同一个 `#corner` / `.notice`、结果 `#notice-text`、引擎 `.engine`、原因 `[data-reason]` 和 `#panel` 组件。**查看器复用这些通知与面板选择器**，只把通知底边放到缩放组上方 8 pt、右边仍 20 pt；不另造查看器页。通知与面板的文案、字号、颜色、间距都以本页 CSS 为准。

| 页面 / 地址 | 选择器 | 原生断言属性（CSS px = pt） |
| --- | --- | --- |
| 38 `capture-thumbnail.html?kind=working` | `#corner #notice-working`, `#working-label`, `#working-cancel` | 右/下 20；通知高 34、圆角 999、padding 14、间距 8；文字/按钮 12；文本 `--color-text`，按钮 `--color-hover`；中文「正在识别文字…」/「取消」，英文 “Recognising text…”/“Cancel” |
| 38 `?kind=text&reason=quota` | `#notice-text .engine`, `#notice-text [data-reason]` | 引擎 18 高、圆角 999、字号 12；原因同字号/文字色；`本机识别 · 百度额度已用完` / `On-device Recognition · Baidu quota used up`；通知右/下 20，向左增长 |
| 38 `?kind=text&reason=key` | 同上 | `本机识别 · 百度密钥无效` / `On-device Recognition · Baidu keys not valid`；同一几何、字号和颜色 |
| 38 `?kind=text&reason=offline` | 同上 | `本机识别 · 没有网络` / `On-device Recognition · No network`；同一几何、字号和颜色 |
| 38 `?kind=text&reason=timeout` | 同上 | `本机识别 · 百度响应超时` / `On-device Recognition · Baidu timed out`；同一几何、字号和颜色 |
| 38 `?kind=text&reason=failed` | 同上 | `本机识别 · 百度识别失败` / `On-device Recognition · Baidu failed`；同一几何、字号和颜色 |
| 38 `?kind=text&copied=0` | `#notice-result`, `#notice-text .engine` | 「已识别 N 个字符 · 未拷贝」 / “Recognised N characters · Not copied”；12 字号、文字 `--color-text`；可叠 `engine=cloud` 或 `reason=…` |
| 38 `?kind=text&reason=quota&copied=0&panel=1` | `#panel`, `#panel .head .engine`, `#panel .head [data-reason]`, `#panel .icon-only` | 面板宽 380、右/下 20、圆角 `--radius-popover`；标题 13/600，引擎与原因 12，关闭按钮 26×26；两者同显且关闭可见 |
| 38 `?kind=ask` | `#capture-consent`, `#capture-consent-copy`, `#capture-agree[data-default]`, `#capture-local-only` | 系统告知样式：宽 460、padding 20/24、圆角 `--radius-popover`；标题 16、正文 13/1.55、按钮高 26、间距 8；正文用「识别文字」标示截图工具条动作；默认按钮「同意并上传」，次按钮「只用本机识别」；英文逐字见页面 |
| 35 `settings.html?section=capture&scroll=ocr&capture=local` | `#ocr-form [data-capture-local]`, `#ocr-form [data-capture-local] .btn` | 密钥行下方的值列，宽 392、间距 8；文字与按钮 13、按钮高 26/圆角 `--radius-control`；英文完整标签可独占一行，按钮另起一行，不拆标签；默认没有此行 |
| 35 `?section=capture&scroll=ocr&case=consent` | `#cloud-consent`, `#cloud-consent-copy`, `#cloud-consent-turn-on[data-default]`, `#cloud-consent-cancel`, `#cloud-consent-terms` | 宽 480、padding 20/24、圆角 `--radius-popover`；标题 16、正文 13/1.55、按钮高 26、间距 8；保留 App 的完整告知（只扩展首句，写出查看器图片与 Capture Bar 选区）；附「百度服务条款」链接，默认「同意并打开」，次按钮「取消」；英文逐字见页面 |

两种告知的按钮均有 2 px `--color-focus-ring` 可见焦点环；新文字两种主题对背景对比度至少 4.5:1。`kind=ask` 是旧的仅查看器同意记录第一次用截图时的补告知；35 页 `case=consent` 是新用户打开全局云识别时的完整同意。超过约 0.5 秒才显示 `kind=working`；截图从框选完成起最多等 10 秒，告知期间暂停计时。这些时间是原生实现约定，静态页不自行计时。
- 36 `shortcuts.html` 这次不变：它的行由 `scripts/design/shortcut-model.mjs` 与代码逐行比较，标注模式的单字母快捷键（V A R T H P M C N）、⌘E 与全局截图快捷键，由实现这些按键的 ticket 同时加进 36。

## #347 · Viewer Tools 与 Thumbnail Size 对照映射

Owner 于 2026-11-03 回复「A A C」：220 保留原高度比例，窄窗规则继续生效；图标、计数与缩放文字使用文字色及 halo。本表取代上一轮 `.72 × size` 的高度和仅图标处理。14/16/33 无参数仍为深色，`?theme=light|dark` 切换外观并保留其他根 class。13 `viewer-quiet.html`、25 `image-error.html`、27 `original-size.html` 也接受相同查询（#447，owner：「Add light pins (Recommended)」）；无参数或无效参数仍为原深色，13 的工具仍隐藏。三页的浅色背景/文字沿用 14 的 tokens，浅色工具填充、blur 与 inset backing 同 14；深色工具保留原实色，未随之改成半透明。

**固定输入**：五页都把 canonical `design/picsee-ui-system/tokens/viewer-grid.css`（与 `_ds` 副本逐字相同）内联为 `<style data-viewer-grid-tokens>`；14/16/33 的 `<style data-viewer-tools>` 内联 `viewer-grid-variants.css` 的作者源。没有 linked stylesheet 或 `@import` 决定这些页的几何或颜色。Grid 的尺寸规则在既有 inline media cascade 内，`PinnedDesign.swift` 直接解析同一份被 HTML SHA 固定的规则。修改作者源后必须同步内联和 manifest；design check 检查同步。

| 页面 / URL | Selector | Property | Value |
| --- | --- | --- | --- |
| 14 `viewer-controls.html?theme=light`、16 `viewer-inspector.html?theme=light`、33 `viewer-filmstrip.html?theme=light` | `.viewer-floating-controls > [data-viewer-controls]`（14/16：`leading/navigation/zoom`；33：`leading/zoom`） | `background-color`; `backdrop-filter` / `-webkit-backdrop-filter` | `color-mix(in srgb,var(--color-panel) var(--tool-background-opacity),transparent)`；panel `#fff`，opacity `50%`；`blur(20px) saturate(1.6)` |
| 同三页 `?theme=dark`（无参数默认） | 同上 | 同上 | panel `#141821`，opacity 仍 `50%`；同一 blur/saturation |
| 同三页，两种外观 | `[data-viewer-controls]::before` | `inset`; `border-radius`; `background-color` | 内衬 `2px` / `4px`；panel 的 `50%`（`--tool-content-backing-opacity`），在外层 50% 上叠加，使控件内部有效 panel 比例为 75%；外层设置的默认含义不变 |
| 同三页，两种外观 | `[data-viewer-controls] .ds-icon-button`、`.viewer-file-label > span`、`.zoom-label`；33 `.c-filmstrip .c-strip-count` | `color`; `text-shadow` | `var(--color-text)` = 浅 `#1a1a1a` / 深 `#e5e7eb`；`var(--tool-foreground-halo)` = `0 0 1px var(--color-panel)` |
| 同三页，两种外观 | `[data-viewer-controls] svg` | `filter` | `drop-shadow(var(--tool-glyph-ink)) drop-shadow(var(--tool-foreground-halo))`；同位文字色叠印 `0 0 0 var(--color-text)` 减少细线抗锯齿稀释，外缘 halo 同上；不改 SVG 线宽 |
| 同三页，两种外观 | `[data-viewer-controls]` | `border-radius`; `box-shadow` | 保留既有 `var(--radius-control)` = `6px` 与 `var(--shadow-soft)` |
| 11 `grid-light.html?thumbnail-size=140`、12 `grid-dark.html?thumbnail-size=140`，宽 >720 | `[data-thumbnail-size="140"]`（根元素属性选择器）；`.photo-grid`；`.thumbnail-wrap` | `--thumb-min`; `height` | min track `140px`，高 `H(width) × 140 / 220`，1280 时约 `119.735px` |
| 11/12 `?thumbnail-size=220`（无参数 / 无效参数默认），宽 >720 | `:root`；同上 | 同上 | min track `220px`，高 `H(width)`，1280 时 `188.16px` |
| 11/12 `?thumbnail-size=280`，宽 >720 | `[data-thumbnail-size="280"]`（根元素属性选择器）；同上 | 同上 | min track `280px`，高 `H(width) × 280 / 220`，1280 时约 `239.476px` |
| 11/12，全三档，宽 ≤720 | `.photo-grid`；`.thumbnail-wrap` | `grid-template-columns`; `height` | min track 固定 `145px`，高 `150px`；Thumbnail Size 在这里不影响几何 |
| 11/12，全三档，宽 ≤480 | `.photo-grid`；`.thumbnail-wrap` | 同上 | 一列 `1fr`，高 `150px` |
| 11/12，全三档、两种外观 | `.photo-name`；`.grid-bottom-bar` | 文件名 / 底栏 | 名称 `nowrap/hidden/ellipsis`；底栏保持窗口底部、高 `40px`、`--color-bg` 的 `80%`、无顶线；支持组合 `?transparency=reduced` / `?scroll=behind` |

`H(width)`：默认 `clamp(135px,14.7vw,225px)`；既有 ≥1600 断点为 `200px`，≤1050 为 `165px`。宽 >720 时，网格可用宽 A、列距 G、最小列宽 size：`n=max(1,floor((A+G)/(size+G)))`，实际 cell 宽 `(A-(n-1)G)/n`。≤720 把 size 换为 145；≤480 固定 n=1。cell 的既有内边距、行距与列距仍按 media cascade。1 CSS px 对应原生设计 1 pt；浏览器小数以渲染帧为准。

`npm run design:check` / `node scripts/verify_design_catalog.js` 在真实浏览器检查两种外观、480/720/1050/1280/1600 × 140/220/280、无参数/无效参数回退、长中英名截断与底栏不随尺寸变化。Viewer 检查三页 × 两种外观 × 平白/平黑底图，以截图内控件实际合成颜色与实际 glyph/text 核心像素计算对比度（glyph ≥3:1，计数和缩放文字 ≥4.5:1），并检查 halo；这不是原生设备验收。

16 的信息面板不变；33 只更新计数文字的文字色/halo，胶片条面板、图像、导航和布局规则不变。**13/25/27 的深色以及 28/34 保留的 solid tools 仅用于各自其他状态的旧对照，tool fill 已被本表的 14/16/33 取代，#351 不得使用它们作工具填充 oracle**。尤其浅色 Inspector 应用 `viewer-inspector.html?theme=light` 对照 tool fill，不用 page34。

Swift 默认几何 oracle 仍有效：`.thumbnail-wrap` 读取 root `--thumbnail-height` → `--thumbnail-height-base`，默认只解析原 clamp/200/165（≤720 直接 150），无须解析属性变体乘法。`GridThumbnailParity281Tests` 的 1280/188.16 与各断点默认行、`GridShellTests`、`PinnedDesignTests` 的默认值保持一致；后续 #349 另断言尺寸变体。

## #443 · 初始动作焦点

Owner 于 2026-11-03 选定「Keep focus on the action (Recommended)」：设计跟随 App。24 主状态的「取消读取」与 26 `?case=volume` / `?cause=volume` 的「选择其他文件夹…」在浅深色都持有初始键盘焦点并显示既有焦点环；24F 的「重试」保持不变。只更新设计源和测试，App 行为不变；对应账簿 FOLDER-01、ACCESS-03。

| 固定输入 | SHA256 |
| --- | --- |
| `folder-loading.html` | `9531f552f4cc9fc4295315a988305671614a5ce1de7065c41425f28f4467328c` |
| `permission-denied.html`（#502 已重固定，动作焦点不变） | `e634308e79e4acf4832d799b02bfe565d4c289f1cffd7e31a23473bf9a51f8ad` |
| `manifest.json`（#443 当时的整份文件，#447 后已更新） | `3d4e8d83d8155d2688d1d3a7493c303e4563b3ced586418ab561de5d595ec6b3` |

## 维护

每页的 `sha256` 固定当前 HTML 的原始字节。修改正式状态稿后，先确认设计变更，再对该 HTML 运行 `shasum -a 256 <文件>`，将结果写入 `manifest.json` 对应条目；不要为绕过测试而重新固定哈希。`npm run design:check`（先 `npm ci --ignore-scripts` 与 `npx playwright install chromium`；可本地运行，CI 也在 `Design check` job 中运行；该 job 是 required check，owner 已在 #613 阶段 C 启用）用 `package-lock.json` 固定的 Playwright 在两个空闲端口上起预览服务，运行 `scripts/verify_design_catalog.js`：先跑 `scripts/design/*.test.mjs` 与快捷键对照，再检查 25 页的资源与布局、每页 HTML 与 `sha256` 一致、15 页没有「键盘快捷键」、35/36 的分类与卡片（逐个查询参数、浅深色、示例数值都标「示例」、35 每个分类的控件逐个列为可用或「即将推出」、36 每个可见行都有 `data-shortcut`）、22/26 的来源与 22/24/26 的子情况（24 读取失败：「重试」持有焦点、没有部分网格或计数、子情况样式只用设计 token）（含收起的子文件夹、PENDING(P3-14) 标注，以及说明文字没有只剩一两个字的行：字距在 −1…+1 px 之间逐档检查，结果不随机器字体变化），以及 `journeys.html` 的入口表、只播放主路径、每条支线结果播到正确的目的页、没有手写进度徽章、不引用原型文件和播放器焦点（含点过预览之后的 Esc 与 Tab）。端口可用 `PICSEE_DESIGN_PORT`、`PICSEE_STATES_PORT` 指定。

画网格底栏的 11 页（11、12、15、22、23、24、26、29、30、31、32）共用同一段 `<style data-bottom-bar>`：底栏绝对定位在窗口底部，网格滚动区和侧栏伸到它后面，底部留白加上底栏的 40px，内容仍能完整滚出底栏。#317 的检查从两张参考稿读取期望值，比较 21 的图片墙和拖入状态（21 的中央不与参考稿比较，按 B4 中央检查：提示、按钮、间距 18、没有格式标签行，#441）、每个底栏页的填充、分隔线、左侧竖线和滚动区；显示大图命令栏的页面原先固定为 #317 之前的 `sha256`（用户：「不改，只改网格底栏」）；#347 按用户确认的磨砂工具组设计更新 14/16/33 三项 pin；#447 再更新 13/25/27 三项 pin，加入浅色对照并保留原深色外观，其他大图页的 pin 保持不变。

以 [主设计规范](../../../DESIGN.md)、[组件与原生映射](../../../picsee-ui-system/native/README.md) 和 [实施计划](../../../../docs/PICSEE_DEVELOPMENT_PLAN.md) 为依据。浏览器交互仍在 [viewer-v2.html](../viewer-v2.html)，完整状态稿不等于原生实现。

`.stitch/` 仅为本地捕获/生成/迁移工作目录，整体忽略。当前机器可保留 `.stitch/deliverables` 指向本目录的兼容链接；仓库和预览均不依赖这个链接。截图与运行检查输出属于 `evidence/`，无需复制到每份稿旁边。

## #540 · Viewer Tools 不透明度变体

14/16/33 的 `?theme=light|dark&tool-opacity=30|50|100`、默认回退和 #351 应固定的 selector / computed-style 值统一维护在 [UI 对照契约 §#540](../../../../docs/agents/ui-parity-contract.md#540--viewer-tools-不透明度变体351-固定输入)。

## #502 · 所有侧栏状态保留添加控件

Owner 于 2026-11-04 选择「Re-pin the design (Recommended)」：第 22 页（含 `?case=no-subfolders`）与第 26 页的各分支保留「文件夹」标题的 `+` 和虚线「添加文件夹」按钮，与第 11、24 页复用相同标记和 CSS。控件位于侧栏，独立于替换子状态的文件夹树；内容区几何、#518 最近列表滚动规则和既有动作焦点不变。此重固定对齐既有 App，未增加原生功能。
