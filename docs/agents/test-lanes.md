# 测试 lane 与 RED receipt

从 AGENTS.md 原样挪来（2026-11-15）。写 RED receipt、跑单个 Swift 或 App 测试、维护 App 隔离清单、跑 Trash 集成 lane 时读这里。重任务的锁见 [heavy-lock.md](heavy-lock.md)。

Swift RED 使用手动 lane `swift-red`，只跑指定测试。先写能编译的失败断言，再记录；`--files` 只选指纹文件，不选择测试。record 和 verify 必须传相同的过滤器（环境变量不会写入 receipt）：

```sh
# 固定使用已验收的 tdd-guardian 0.10.2；测试可用 MADO_TDD_PLUGIN_ROOT 覆盖
plugin_root="$HOME/.claude/plugins/cache/xiaolai/tdd-guardian/0.10.2"
export MADO_SWIFT_FILTER='测试函数名'
node "$plugin_root/scripts/tdd-guardian/receipt.js" record --id P0-XX-WI-1 --lane swift-red --files Packages/MadoKit/Tests/MadoCoreTests/ItemIDTests.swift
# 实现后，保留相同 MADO_SWIFT_FILTER
node "$plugin_root/scripts/tdd-guardian/receipt.js" verify --id P0-XX-WI-1
node "$plugin_root/scripts/tdd-guardian/receipt.js" show
node --test scripts/tdd/*.test.mjs
```

也可直接用 `node scripts/tdd/swift-lane.mjs itemIDSurvivesJSONRoundTrip` 跑单测。所有已启动框架均须完成根运行；编译失败、零测试、崩溃或不完整输出退出 70，不输出计数。正常断言失败退出 1；计数前打印 `swift-lane filter=<f>` 供输出 tail 审计，verify 仍须传相同过滤器。

App RED 也可只跑指定测试：`node scripts/tdd/app-lane.mjs [filter]`，或在 receipt 的 record **和** verify 前设置同一个 `MADO_APP_FILTER`。参数优先于环境变量；filter 是匹配运行时完整 ID 的正则表达式（例如 `issue512ChildReadKeepsTitleCurrentRowAndFailureDash`，多个测试用 `nameA|nameB`）。环境变量不会写入 receipt，`--files` 仍只选指纹文件。设置 `MADO_APP_LANE_NO_RETRY=1` 记录 RED。receipt lane `app-red` 的命令是 `node scripts/tdd/app-red-lane.mjs`（#916）：先在 heavy lock 下 build-for-testing 到 `MADO_APP_DERIVED_DATA_PATH`（默认 `.build/dd-ci`，输出写入 `.build/app-red/build.log`），再用同样的参数运行 `app-lane.mjs`。它不用插件的 setupCommand：插件给 setup 的超时固定为 300 秒，排队等锁会耗尽这段时间（#871 fix 5 超时 7 次）。build 失败、等锁超时或被终止都退出 70，不算 RED。直接运行 `app-lane.mjs` 时，仍要先 build-for-testing 到 `.build/dd-ci`。成功解析后、计数前打印 `app-lane filter=<f>`；零匹配或执行集合不符退出 70，不输出计数。从环境变量读取 filter 时会在 stderr 提示；完整运行前先执行 `unset MADO_APP_FILTER`。未传 filter 时先跑保留的 MadoAppTests bundle（应用隔离清单），再用 `xcodebuild test-without-building` 跑 MadoHostedFocusTests 组；合并结果，环境错误退出 70、测试失败退出 1、成功退出 0。`MADO_APP_DERIVED_DATA_PATH` 可覆盖默认的 `.build/dd-ci`。过滤后的保留组精确 ID 通过 `xcrun xctest -XCTest` 传入，Swift Testing 路径已有真实 bundle 运行证据；XCTest 过滤路径仅有 Node 假进程覆盖（真实 App bundle 没有 XCTestCase）。过滤选择中的每个测试必须通过或失败；任何跳过均退出 70，不输出计数。隔离清单中的保留组测试始终排除。

App lane：`node scripts/tdd/app-lane.mjs` 读取 `scripts/tdd/app-quarantine.json`（默认 `[]`）。隔离时添加 `{"id":"MadoAppTests.someTest()","issue":411,"reason":"具体原因","owner":"负责人","expires":"2026-11-22"}`；每条必须有正整数 issue、非空 reason 和 owner，以及真实的 YYYY-MM-DD 格式 expires。expires 按本次隔离期限填写，在该 UTC 日期当天仍有效；早于当前 UTC 日期时，lane 退出 70。修复后删除对应条目。XCTest 标识用 `Class/method`，Swift Testing 用运行时列举的模块限定形式 `Module.func()` 或 `Module.Suite/method()`。实测 `XCTestInvertScope` 不会排除目标；非空清单因此先从编译 bundle 枚举两类测试，再由原来的 `xcrun xctest -XCTest` 只运行剩余标识，并逐项核对执行集合。hosted 测试 ID 不能隔离；只选 hosted 组且隔离清单非空时退出 70。未指定 filter 时，非空清单必须保留至少一个 Swift Testing 测试，否则以明确的不支持提示退出 70。选定运行的完整一致输出中，测试失败退出 1；环境失败或输出不完整、不一致退出 70。清单无效、枚举失败、标识不支持或有歧义均退出 70；已不存在的标识先警告再退出 70。CI 会逐条打印标识与 issue；未指定 filter 且清单为空时，保留组保持原运行参数和解析规则。
CI 的 App 测试（#1140）：`App build` 只做一次 build-for-testing，用 `scripts/ci/app-groups.mjs` 从编译出的 bundle 枚举测试 ID 并按 `scripts/ci/app-groups.json` 的整文件规则分成两组，再用 `scripts/ci/app-seal.mjs` 给 `Build/Products` 和 `.xctestrun` 生成 sha256 清单后打包上传。`App group 1`、`App group 2` 下载同一份产物，校验 tar、清单和分组计划的 sha256 后，用 `app-lane.mjs "<本组精确 ID>"` 运行本组（重试、隔离清单、超时与崩溃证据和本地 lane 相同；hosted 测试全部在 hostedGroup）。`App tests`（ubuntu）用 `scripts/ci/app-union.mjs` 核对两组结果的并集等于枚举集合，缺失、重复、未知 ID、组失败或计数不符都失败；job 名和 `app_test_step` 等输出不变。新增 AppTests 文件不需改规则：未列出的文件按 `Issue<n>` 前缀归组，否则进 defaultGroup，并在计划的 `defaulted` 里列出。`app_filter` 或 `app_repeat > 1` 的手动运行只跑单个 App group 1，按原语义执行并标为非正式。本地 `app-lane.mjs` 与 receipt lane 不受影响。

CI 的 `.agents` 技能脚本测试（#1149）：`Agent skill tests`（ubuntu，`timeout-minutes: 30`）在每个 PR、main 推送和手动运行上执行 `.agents/skills/mado-delegator/scripts/*.test.mjs` 与 `.agents/skills/mado-verify/tests/*.test.mjs`（`node --test --test-concurrency=1`）。它没有 job 级 `if` 和 `needs`，只改文档、只改 agents、改原生的 PR 都会运行；Walking skeleton 要求它成功（`scripts/ci/walking-skeleton.mjs`：`Agent skill tests did not succeed`）。GitHub runner 不设 TMPDIR，`os.tmpdir()` 是 `/tmp`，而这些脚本按 #941 拒绝 `/tmp` 下的报告和 agy 目录，所以测试前一步 `Make a TMPDIR outside /tmp` 在 `$RUNNER_TEMP` 下建私有目录、按路径分量拒绝 `/tmp` 与 `/private/tmp`、检查可写后写入 `$GITHUB_ENV`。在 Linux 上直接跑这些文件时同样要先把 `TMPDIR` 指到 `/tmp` 以外。

本地在 `~/Documents` 下的 worktree 运行时，`.build/dd-ci` 中的 Mado.app 可能触发文件夹访问授权提示；即使把 DerivedData 放到 Documents 外，也可能拿不到目标 key window。这类本地失败不能当作 hosted CI 的测试结论。
升级 Xcode 后，重跑混合 XCTest + Swift Testing probe，确认枚举 ABI 与控制台标签仍兼容。

新 API 先写可编译桩，桩单独提交在 RED 之前（#898）：只有签名、没有行为（`fatalError` 或 throw），提交说明带 `Stub-For: <receipt-ID>`；然后在干净的生产代码树上 record RED，实现提交带它的 `Red-Receipt:`。`tdd-separation` lane（`.agents/skills/mado-verify/scripts/tdd-separation.mjs`）核对 RED 记录时没有生产文件与 `head_sha` 不同；它说明 RED 记录在干净的已提交树上，不证明先写了测试。`dirty_source` 被插件截到 50 条，满 50 条按未知处理：先清掉未跟踪的工具噪声（`.tokenize/`、`__pycache__/`）再 record。审计仍须核对桩与 RED。断言消息含 “No such file or directory” 时，插件会把失败升级为环境失败并拒收有效 RED。

Trash 集成 lane（#672）：真实 `FileManager.trashItem` 测试只在 `#if MADO_TRASH_INTEGRATION` 内编译，默认包 lane 不运行，名单在 `scripts/tdd/trash-integration.json`。`node scripts/tdd/trash-lane.mjs` 自行取锁：先单独编译（`.build/trash-integration`），再在一次锁内逐个场景运行，每个场景 120 秒，随后 TERM、10 秒、KILL、5 秒；整条命令预算 10 分钟（不含编译）。首个超时或存活进程即停止，不重试；缺前置条件（Swift、`~/.Trash`）或场景被跳过时退出 70 且不输出计数。`node scripts/tdd/trash-lane.mjs --discover` 双向证明默认 lane 不含这些场景、集成 lane 恰好多出它们。不要用外层 `scripts/heavy-lock.sh` 包它。

完整包 lane（`node scripts/tdd/unit-lane.mjs`，#1258）和 CI 一样分两段，在同一次 heavy-lock 准入内依次运行：先 non-UI（`--skip 'MadoMacUITests\.'`，并行），再 MacUI（`--no-parallel --skip '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\.'`）。两段的 skip 模式只在 `scripts/tdd/unit-locked.mjs` 的 `UNIT_PARTS` 里定义一次，`unit-lane.test.mjs` 把它们和 ci.yml 的两个 Package job 比较，并证明 `Package.swift` 的每个 test target 恰好在一段里运行；新增 test target 时要把它加进其中一段。每段各有 600 秒 watchdog，日志在 `<run>/non-ui/` 和 `<run>/macui/`，输出各一行 `unit-lane: part <shard> exit=<n>: <Test run 行>`，owner-gates 的 summary 收录这两行。一段的测试失败不影响另一段运行，lane 取第一个失败状态；超时（124）、清理失效（70）或信号会停止后续一段（`part macui not run`）；watchdog 自己被信号杀掉时 lane 取 128+信号（例如 SIGKILL 为 137），同样停止。一段只有在 swift 退出 0、且它自己日志里**最后一行** `Test run with` summary 是完整的通过行时才算通过，之后才导出它的 shard：开头是 ✔ 或 ━，`Test run with <n> tests in <m> suites passed after <s> seconds.`，可带 ` with <k> known issues`，单复数都可，以句号结尾，n 大于 0。最后一行是 failed、被截断、开头符号不同或句号后还有文字时，不会退回采用更早的通过行；XCTest 的 `Executed … tests` 行不算。测试自己最后打印一行完全相同的 summary 不在防范范围内。不满足时输出 `unit-lane: part <shard> ran no tests: <原因>`（原因里引用找到的那一行），lane 失败，状态 66（不与 65/70/75/124 冲突），另一段照常运行。开覆盖率时每段前清空 profile，每段通过后导出自己的 shard，最后合并评估；测试全部通过而导出或评估失败时仍是 65。过滤 lane（`swift-lane.mjs`）不变，仍是一个进程。

## 包测试不要长时间占用协作线程池（#774）

CI runner 只有 3 个协作线程。2026-11-18 的两次包运行中，几百个测试在启动后几十秒内一个都没完成，每个测试报 45–80 秒。原因是两类测试长时间占住协作线程或磁盘：

- `p204R3FlatFolderBeyondRecursiveEntryLimitStillCompletes` 在协作线程上同步创建并删除 100,000 个硬链接。本机单独运行 47.7 秒，在 CI 上等于整次包运行的时长。现在改为注入 `maxVisitedEntries`，只建 16 个链接。
- `Issue688TextRowResolverPropertyTests` 的 8 个属性遍历都是同步 CPU 计算，本机 debug 构建合计一百多秒。现在用 `offCooperativePool`（`MadoApplicationTests/OffCooperativePool.swift`）放到独立的串行队列上运行：仍在原测试的 task 里，`#expect`、`Test.current` 和时间限制不变。

规则：

1. 运行超过约 1 秒的同步 CPU 计算或阻塞等待（`DispatchSemaphore`、`wait(timeout:)`、`Thread.sleep`、大量文件系统操作）不要放在协作线程上。把测试改成 `async`，用 `offCooperativePool { … }` 包住同步部分；需要等待外部线程释放时，用 #770 的 `cancelAndRelease` 写法，在独立线程上等待和释放。
2. 规模参数可注入时（上限、批量、截止时间），测试注入小值，并另加一个断言，证明这个小值确实被超过；不要为了拿到默认值去创建大量真实文件。默认值单独断言。
3. 不要靠加长时间限制或减少属性测试的样本来缩短时间。也不要用 `.serialized` 处理 CPU 密集的测试套件：串行后各测试的耗时相加，会全部落在关键路径上。
4. 合并前在本机完整跑一次包测试的 non-UI 段（`--skip 'MadoMacUITests\.'`，即完整 lane 的第一段），看最慢的十个测试。新出现的 5 秒以上测试要能说明它占的是 CPU、协作线程，还是在挂起等待。
