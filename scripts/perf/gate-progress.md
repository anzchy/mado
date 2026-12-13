# 提前查看 owner-gates 进度（#1124）

在运行门禁的工作树中记录这次运行的完整提交号和唯一前缀。只使用本次运行的新前缀，即使同一个提交重跑也要换前缀。旧文件中的 SHA 无法区分同一提交的两次运行。

以下示例适用于本来就需要启动的实现者检查。已有门禁在运行时，直接用那次运行的 SHA、前缀和输出目录执行最后一条命令，避免重复启动。

```sh
head_sha=$(git rev-parse HEAD)
prefix="progress-$(date +%Y%m%d-%H%M%S)-$$"
summary="${MADO_GATES_OUT:-$HOME/.mado/herdr/delegator}/$prefix-summary.txt"
printf 'head=%s\nsummary=%s\n' "$head_sha" "$summary"
.agents/skills/mado-delegator/scripts/owner-gates.sh --role implementer "$PWD" "$head_sha" "$prefix" origin/main
```

在另一个终端用上面打印的两个值设置 `head_sha` 和 `summary`，观察最多五分钟。省略 `--watch 300000` 可读取一次快照。

```sh
node scripts/perf/gate-progress.mjs "$summary" --head "$head_sha" --watch 300000
```

- 命令逐行输出 JSON。查看 `swift` 和 `lcov` 两项。只读取已换行的记录，`pending` 表示尚未取得结果，`skipped` 表示未执行。看到两项 `pass` 时可以开始排查后续工作，其他门禁仍可能失败。
- `failures` 记录失败阶段的退出码。即使后续重跑通过，仍需处理首次失败。`advisory` 是 TDD 报告信息。`done` 仅表示摘要已写入 `DONE`，请核对正式门禁的退出状态、完整证据和必需 CI。
- `diagnosticOnly` 始终为真。工具退出码 0 表示读取成功，阶段失败也可能返回 0。无效摘要或 SHA 不匹配返回 2。超时返回 124，仅结束观察，不影响正在运行的门禁。不要用这个命令作为合并条件。

## 启用与回退

合并后，在包含本改动的检出目录中按需运行观察器。停止观察即可停用。owner-gates 的调度、锁、角色和签核要求保持不变。

使用新版 `.github/workflows/ci.yml` 的原生检查自动采用一次构建。PR、主分支推送和启用 App 测试的手动运行用 `build-for-testing`，同时生成 Mado.app 和两个测试 bundle。仅构建的手动运行用 `build`。两种模式都检查产品身份和 entitlements。测试模式还要检查两个测试可执行文件，再运行原有测试。恢复原构建流程时通过回退 PR 一并恢复 workflow 和对应契约测试，保留所有必需检查。

## 时间数据的适用范围

- 在 25 个有门禁记录的历史功能 PR 中，12 个在最终提交后五分钟内已写入 Swift 和覆盖率通过结果。保留每次实际执行耗时、把启动等待上限设为 60 秒的模拟结果为 23/25。观察器只让已有结果更早可见，不会缩短排队时间。
- 两次分组试跑中，`owner-gates.test.mjs` 的 45 项测试累计分别约 257 秒和 254 秒。该文件与 #1120 的证据保护工作重叠，本次保留原有用例。
- 合并构建减少一次 Xcode 调用。缓存、排队和 App 测试时长会影响总耗时。应分别比较 GitHub 上的构建步骤、App tests 作业和整次 CI，五分钟是反馈目标。

## App 构建集成验证

修改构建步骤时，用以下两组检查配合工作流契约测试。记录每次运行的提交、命令、退出码和产品检查结果。只在专用工作树中使用新建的 DerivedData 目录，保留已有运行的证据。

1. **M1 · 真实构建与复用**。在已生成工程的 Mac 工作树中，按 `Build unsigned app` 的参数，分别用 `scripts/heavy-lock.sh xcodebuild` 执行 `build` 和 `build-for-testing`，两种模式使用不同目录。对每个产物运行 `node scripts/name-checks/built-product.mjs <产品目录>/Mado.app --entitlements App/Resources/Mado.entitlements`。按 `Build App tests` 步骤核对两个可执行文件，再复用测试目录重复构建和核对。每次只在锁中执行一个重任务。按 owner-gates 执行本机 retained 测试，完整 hosted 测试看 PR 的 App tests 作业。
2. **M2 · 身份与权限反例**。用独立临时目录中的 App 副本修改 `CFBundleIdentifier`，确认同一产品检查命令返回非零。再对正确产物传入错误的临时 entitlements 模板，检查也必须失败。最后用原模板和原产物复查通过。保留原始产物和仓库模板不变。

这两组检查直接验证 Xcode 产物。仓库的 Swift `integration` 测试只覆盖文件授权路径，不能用它推断构建或产品身份检查结果。
