# 复盘：owner-gates 与 GitHub CI 的顺序、耗时和教训（2026-12-20）

这次的目标来自 #1145：在 Mac mini 上，本地 owner-gates 的 Node lane 中位数 ≤ 480 s（8 min），且**不删除、不弱化任何测试**。#1145 已于 2026-12-20 关闭，main 上 Node lane 中位数为 **437.3 s**。

- 追踪 issue：#1145（诊断基线 #1144，上级 #1130、#1142）
- 实施 PR：#1169（#1164，并发 4）、#1175（#1170，拆分最慢的 4 组文件）、#1177（#1171，release 测试去掉嵌套运行）、#1181（#1172，拆分 unit-lane、app-lane）
- 后续 issue：#1173、#1174、#1178、#1179、#1180

本文只记录有日志或 run ID 的数字。由日志写入时间推算的 lane 时长是近似值，标为「约」。

## 1. owner-gates：顺序与耗时

脚本：`.agents/skills/mado-delegator/scripts/owner-gates.sh`。各 lane 依次执行，每个重任务各自前台取 heavy-lock，同一时间只跑一个。

| # | Lane | 做什么 | 耗时（Mac mini，热） |
|---|---|---|---|
| 0 | preflight | 读 load、内存、压力，检查有没有别的重任务；load 超过 `OWNER_GATES_MAX_LOAD`（6）就拒绝开跑 | 秒级 |
| 1 | swift | `swift test --package-path Packages/MadoKit`：2961 个测试，58 个 suite | 101–103 s |
| 2 | lcov | 用上一步的覆盖率数据判定 Package 行与函数 100 % | 秒级（与 swift 日志同一时刻写完） |
| 3 | xcodegen | 生成工程 | 秒级 |
| 4 | xcodebuild | build-for-testing | 热缓存约 3 s；App 有改动时约 33 s |
| 5 | apptests | retained App 测试（1210 个）；hosted 默认关闭（`OWNER_GATES_HOSTED=0`，以 GitHub CI 为准）。没有 App 面改动时跳过 | 约 315 s（d1168b） |
| 6 | source-scans | 源码扫描 | 秒级 |
| 7 | node | `node --test --test-concurrency=4`，150 个文件（`scripts/ci/integration/` 下 8 个 hosted/App 集成文件被排除，summary 的 `node-excepted=` 行列出名字）。失败时只按 rerun 计划重跑失败的文件 | **434–450 s**（main，3 次） |
| 8 | tdd-separation | RED receipt 分离检查，工具类改动只报告（`required=no`） | 秒级 |
| 9 | ledger / diffcheck / design | 账簿 HTML 同步、`git diff --check`、`npm run design:check`（27 个状态） | 约 32 s |

整次运行（summary 以 `DONE` 结尾才算数）：

| 运行 | 提交 | 类型 | 墙钟 | 说明 |
|---|---|---|---|---|
| m1145f3 | main d374bd5 | 无 App 面改动 | 12:54:04 → 13:03:41，约 9.6 min | swift 约 105 s，node 437.3 s，其余合计约 35 s |
| m1145f1 | main d374bd5 | 同上 | 12:23:49 → 12:36:02，约 12.2 min | node 449.7 s |
| d1168b | 8f35c63（#1176） | App 面改动 | 10:29:06 → 10:50:48，约 21.7 min | 启动时 load 4.24，另有一个 node 重任务在跑；swift 日志 5.5 min 后才写完（测试本身 101 s，其余推测是等锁）；apptests 约 315 s；node 约 562 s，这时 #1170–#1172 都还没合入 |

在现在的 main 上跑一次 App 面改动，**估计**约 15–16 min（swift 105 + build 33 + apptests 315 + node 437 + 收尾 35 s）。这是由上面两次运行拼出来的数，还没有实测过。

### Node lane 的变化

| 阶段 | 并发 | Node lane | 来源 |
|---|---|---|---|
| 基线（#1144，127 个文件串行） | 1 | 1426–1583 s | #1145 正文 |
| #1164 合入后 | 4 | 513–560 s（中位数 556 s） | d1159r、d1133r、d1150r |
| 试并发 6 | 6 | 528.4 s，剩余内存降到 27 %，压力 2 | m1145c6，没有采用 |
| + #1170（拆 4 组慢文件） | 4 | 530–599 s | #1170 基线运行 |
| + #1171（release 去嵌套） | 4 | 497.1 s | d1171 |
| + #1172（拆 unit-lane、app-lane） | 4 | 442.3 s / 409.7 s | d1172、d1172f |
| **main d374bd5，3 次热运行** | 4 | 449.7 / 434.3 / 437.3 s，**中位数 437.3 s** | m1145f1–f3 |

各项改动在单独运行时的效果：

| 改动 | 单独运行，改前 | 单独运行，改后 |
|---|---|---|
| `owner-gates.test.mjs`、`agy-audit-dispatch`、`dispatch-audit`、`ui-parity-pr-body-lint` | 最长约 185 s | 每部分不超过约 60 s |
| `check-entitlements.test.mjs`（去掉嵌套的 `node --test`） | 47.8 s | 0.2 s |
| 13 个 release 文件，以并发 4 一起跑 | 90.3 s | 30.4 s |
| `unit-lane.test.mjs` → 3 部分 | 91.9 s | 18.5 / 35.4 / 41.0 s |
| `app-lane.test.mjs` → 4 部分 | 55.9 s | 19.7 / 8.5 / 0.3 / 28.7 s |

测试数没有减少：Node lane 从 2908 个变成 2910 个，多出的是两个新的拆分守卫用例；skipped 一直是 3 个。

## 2. GitHub CI（`ci.yml`）：顺序与耗时

job 依赖关系：

```
changes ─┬─ package-tests (non-UI) ─┐
         ├─ package-macui-tests ────┼─ package-coverage ─┐
         ├─ app-build ─ app-group ×2 ─ app-tests ────────┤
         ├─ ledger-check ───────────────────────────────┤
         ├─ agents-tests ───────────────────────────────┼─ walking-skeleton（汇总，必需检查）
         └─ design-check（并行，不在汇总里）
```

2026-12-20 的三次运行（单位：min，取 job 自己的开始到结束时间）：

| Job | main push d374bd5<br>run 50675494408 | PR #1181 492d216<br>run 50674131908 | PR #1176 8f35c63<br>run 50663505167 |
|---|---:|---:|---:|
| Native inputs | 0.2 | 0.1 | 0.1 |
| Ledger HTML check | 1.2 | 1.4 | 1.4 |
| Design check | 2.6 | 2.0 | 2.3 |
| Package tests (non-UI) | 6.5 | 2.6 | 5.4 |
| Package tests (MacUI) | **13.5** | 5.4 | 8.4 |
| Package coverage | 0.2 | 0.2 | 0.2 |
| App build | 6.5 | 2.9 | 3.6 |
| App group 1 / 2 | 4.6 / 6.6 | 6.9 / **7.3** | 6.4 / **7.8** |
| App tests（汇总） | 0.3 | 0.2 | 0.2 |
| Agent skill tests | 9.1 | 7.4 | 9.1 |
| Walking skeleton | 0.1 | 0.2 | 0.1 |
| **整次墙钟** | **14.4** | **11.3** | **12.6** |
| 关键路径 | MacUI → coverage → skeleton | App build → group 2 → App tests → skeleton | App build → group 2 → App tests → skeleton |

同一天其他运行的墙钟：

- main push 6 次：12.1–14.9 min（096d4b4 12.1、762d602 13.8、cb8470a 14.1、0e35526 14.7、fbe5a5d 14.9、d374bd5 14.4）。
- PR：只改工具的 8.7–9.5 min（#1167、#1161、#1175），带 App 测试的 11.3–14.1 min（#1181、#1176、#1177）。

**main 上的 Swift job 一直明显比 PR 慢**：在 5 次 main push 中，MacUI 用 10.8–13.6 min、non-UI 6.5–9.7 min、App build 5.7–6.5 min；而 PR 上分别是 5.4–8.4、2.6–5.4、2.6–3.6 min。原因还没查（可能与缓存或 main 上的额外步骤有关，未验证）。main 的关键路径因此是 MacUI，不是 App 测试。如果下一步要给 CI 提速，应该从这里查起。

## 3. 两套门禁的分工

- **GitHub CI 是唯一约束结果**，合并只看它。它把 Swift、App 和 Agent 测试拆到多台 runner 上并行，所以墙钟比本地短。
- **owner-gates 是合并前的本地证据**，PR 正文的 Gates 表里引用它的 summary。它在一台机器上串行跑完全部 lane，多出 CI 没有的检查：tdd-separation 和 receipt。它也更早发现问题：审计和 PR 之前就能跑。
- 本地瓶颈是 Node lane，CI 瓶颈是 MacUI（main）或 App group（PR）。一边提速并不会让另一边变快。

## 4. 贡献最大的提速手段（从 session 记录中整理）

来源：2026-12-15 至 12-20 的 Claude Code 会话（delegator、opus-imple-1/2、opus-auditor）和 Codex 会话。数字已在对应 issue/PR 上核对过；只在 session 里出现、GitHub 上找不到的，标为「session 记录」。按贡献大小排列。

### 采用且有实测

| # | 手段 | 效果 | 出处 |
|---|---|---|---|
| 1 | **owner-gates 的 Node lane 从串行改为并发 4** | 1426–1583 s → 513–560 s，单项最大的一步。单个文件原本只用 0.61–0.75 个 CPU 核，大部分时间在等待，所以并行收益大 | #1164 / PR #1169，诊断 #1144 |
| 2 | **GitHub CI：App 只构建一次（build-for-testing），再分两组 runner 跑测试** | 合并后的真实流量（11 次运行）P90 从 19:13 降到 14:51，P50 为 12:26。但正式试点没有通过：第 1 对快了 230 s，macOS 分钟数却多了 14.9 %，超过 10 % 的上限；第 2 对失败，因为 #1140 自己的测试把测试数绑死在一个提交上（#1156） | #1140、#1142 |
| 3 | **拆分最慢的测试文件**，让每部分单独运行不超过约 60 s | 见第 1 节的表；并发 4 时，最长的单个文件决定了 lane 的下限 | #1170、#1172 |
| 4 | **共用只读的假可执行文件，不再每个测试写一个新的** | 三处：<br>• #845：新写的二进制在第一次运行时会被 macOS 检查，在 3 s 的超时里多出约 2 s 卡顿，改成链接入库的假文件，超时仍是 3000 ms；负载下重复 20 次全绿（session 记录）。审计 M1 指出：负载下的「改前」运行本来也是绿的，所以消除 flake 还没有被证明。<br>• #1133：dispatch-audit 的 22 个逐用例脚本合成一个共享假文件，123.6 s → 106.7 s（−13.7 %）。<br>• #1171：相同内容的假脚本每个进程只写一次，设为只读后再链接给各个场景。Codex 咨询把「复用不可变的假可执行文件」列为头号手段 | #845 / PR #1162、#1133 / PR #1167、#1171 / PR #1177；只读守卫测试见 #1180 |
| 5 | **去掉嵌套、没有并发上限的 `node --test`** | `check-entitlements` 47.8 s → 0.2 s；13 个 release 文件 90.3 s → 30.4 s。Codex 咨询测出，并发时 release-recipe 比单独跑慢 5.2 倍、check-entitlements 慢 2.8 倍，这把问题指向了文件之间的争抢 | #1171 |
| 6 | **只在机器安静时启动 gates（1 分钟和 5 分钟 load < 5）** | 同一套 Node 测试：安静时 395 s，load 5–6 时 566 s。这是 Fable 咨询的建议：先在安静的机器上测量，再谈优化；5 分钟 load 还在 14.5 的「重跑」不算安静 | #1145 评论、delegator session 2026-12-20 |
| 7 | **修掉测试假程序里的竞态，而不是加重试** | 假 herdr 原地覆写 state.json，读到半截文件就报 "Unexpected end of JSON input"；清理时写入者还在写，报 ENOTEMPTY。修复后连跑 20 次干净，全套 758/758 通过（session 记录）。这是并发 4 能稳定运行的前提 | delegator session 2026-12-19，#1149 系列 |
| 8 | **测试的临时目录不放在 /tmp** | Linux Agent job：TMPDIR=/tmp 时 260 个测试失败，改到 `$RUNNER_TEMP` 下后 756/756 通过、0 跳过，于是 28 个 `.agents` 测试文件得以成为必需 job。#1159 再加一个共用的 fixture 根目录 helper，失败时报错、从不跳过，默认 TMPDIR 下 222/222 通过 | #1149 / PR #1158、#1159 / PR #1163 |
| 9 | **main push 也跑 Agent tooling，并且不复用旧结果** | CLI 测试清掉继承来的 `GITHUB_*` 变量，显式设置事件；复用测试在 push 设置下从 12/13 变成 14/14 通过 | #1150 / PR #1161 |
| 10 | **Node 版本只认一个来源（`.nvmrc`）** | owner-gates 把 Homebrew 放在 PATH 最前，实际跑的是 Node 24.15，CI 跑的是 22；现在会打印警告。Node 22 并发 4 跑出 529.5 s，落在 Node 24 的 395–566 s 范围内，**没有证明速度差别**；CI 保持 22 | #1151 |

### 提出过，但没有采用或没有证明

- **GitHub 上 SwiftPM 只构建一次（#1141）：** 构建 job 本身要约 9 min，唯一一对完整的对照只快了 13 s（session 记录）。放弃。
- **MacUI 放到构建 runner 上跑（#1157）：** SwiftPM 分钟数只降了 15.1 %（规则要求 ≥ 20 %），最差的一对慢了 232 s（上限 180 s）。没有合并。根因是缓存热时 main 的 SwiftPM job 本来就只要 6.9–8.5 min。另外，两对同时跑会让 macOS runner 排队，所以之后改成一次只跑一对。
- **同一提交上已经绿过的 Node 结果直接复用：** 估计每次可省约 32 min，是历史估算，没有实测，也没有实现。
- **按改动范围缩小本地 Node lane：** 估计最多省约 12 min。要先证明每个测试依赖哪些文件才能做，属于 #1145 第 3 步，会改变合并条件，需要 owner 再确认。

### 不该优化的地方

- **进程启动** 只占 Node lane 约 0.5 %，不值得优化（#1144）。
- **最慢的 100 个测试占 46 % 的时间**，大多在等超时和 sleep，不是在算（delegator session）。所以靠并行和拆分有效，靠更快的机器没用。
- **heavy-lock 排队是隐藏成本：** 基线运行里 Node 等锁不到 8 s，但实施者在高峰时常常要等 15–30 min 才拿到锁，有一次等满 1800 s 后以退出码 75 结束（Codex session 2026-12-19）。对策是规定取锁顺序、停掉卡在队列里的 worktree 准备任务，`npm ci` 也走锁。

### 不确定的

- 「失败只重跑出错的文件」（rerun-plan）来自 11 月的 #892，不是这一波的成果。
- 本地 lane 排除 `scripts/ci/integration/` 的 8 个文件，session 里有讨论（opus-imple-1，2026-12-19），但没找到实测收益。

## 5. 经验与教训

### 测量

1. **先测量，再动手。** #1144 的基线显示 Node 占热运行的 76–78 %，最慢的 5 个文件约占 42 %，所以才按「提并发 → 拆最慢文件 → 去掉重复运行」的顺序做。没有基线的话，很可能先去优化 Swift。
2. **单次样本的波动约 ±30 s，只用中位数下结论。** 同一个提交 492d216 上，两次运行分别是 464.5 s 和 409.7 s。#1145 是否完成，按 main 上 3 次热运行的中位数判定，每次都在 load < 5 时启动。
3. **记录启动时的 load。** 同一套测试，在 load 高或内存紧张时会变慢，甚至出错（见第 11 条）。每份 summary 都写 load、mem_free 和 pressure，数字才能比较。

### 改动本身

4. **`node --test` 会把文件参数排序。** #1172 第 1 轮让 owner-gates 按「最长优先」排列文件，但 CLI 会重新排序，这个顺序根本没有生效。实施者自己测出的提速来自同一个 PR 里的拆分，不是排序。审计（H1）用一个打印启动时间的探针证明了这一点：`node:test` 的 `run({files, concurrency})` 保留参数顺序，CLI 不保留。修复轮整体回退了排序；要让排序生效，见 #1178。**教训：一个声称的优化要单独测量，不能和别的改动捆在一起测。**
5. **嵌套的 `node --test` 不受外层并发限制。** `check-entitlements.test.mjs` 在内部又起了一个没有并发上限的 `node --test`，把另外三个 release 文件重跑了一遍。去掉嵌套后，它从 47.8 s 降到 0.2 s，并发 4 时也不再和其他文件争抢 CPU。
6. **拆文件要有守卫。** `split-test-families.test.mjs` 检查每组拆分后的文件：helpers 模块不注册测试，各部分加起来与原文件的测试清单完全一致。审计逐组重建了测试清单（unit-lane 16 = 16，app-lane 251 = 251）。共享 fixture 只移动，不复制。
7. **拆分要同步改掉所有固定了文件名的地方。** 包括 heavy-lock receipt-lane 白名单、fixture-env 和 fixture-pid 扫描、known-flakes fixture、tdd-guardian 的 lane 配置。漏掉的一个（`scripts/perf/node-split.mjs` 的 `VERIFIED_LINUX_FILES`）作为 M2 留在 Still open。
8. **提高并发有上限。** 并发 6 并不比 4 快（528 s 对 556 s，属于噪声范围），剩余内存却降到 27 %，接近 25 % 的下限，所以保持 4。

### 流程

9. **rebase 会让基于旧提交的证据失效。** 每次 rebase 之后都要：用 `rebase-verify.sh` 确认 MESSAGES same 和 CODE same；在 PR 正文的 Gates 行写上 `CODE same <hash>`；对 App 面 PR，在新的 head 上重新发 mado-verify 证据评论。tdd-separation 的 receipt 记录的是旧 head SHA，rebase 后会报 `refused unknown=2`，只能以报告方式说明原因。
10. **App 面 PR 的证据必须在 PR head 上，真机冒烟过的那个提交必须能在 CI 里取到。** #1176 的 PR 正文 lint 先后报了 4 个错：缺 UI-Parity 表、Device-Smoke 写了短 SHA、证据 head 与 PR head 不一致、冒烟过的提交在 CI 里取不到。最后一个的解决办法是把那个提交推成单独的 ref。**rebase 之前先把冒烟过的提交推上去。**
11. **合并前先读 merge-gate 的 verdict 行，不要用 `&&` 经过 `tail` 串联。** 管道的退出码来自 `tail`，所以 merge-gate 判了「拒绝」，合并照样执行（#1177）。已开 #1179。
12. **交接文件只在最终完成时写，第 1 行写 `Impl-Ready: <任务>`。** listener 靠这一行触发。提前写占位内容会让 delegator 收到一个假的完成通知。
13. **一次只跑一个重任务，load < 5 才启动 owner-gates。** #845 的 gates 曾在 preflight 被拒两次（load 7.92 和 6.07）。改成等 load < 5 再启动后，今天的运行再没有被拒过。`OWNER_GATES_MAX_LOAD` 保持 6，是否调整要由 owner 看数据决定。
14. **负载高时，Swift 套件会卡住。** m1145f2 启动时 5 分钟和 15 分钟 load 约为 5，结果以 `swift=124`（watchdog）结束：几个 MadoMacUITests 开始后再也没有结束。症状与 #1174 相同，现在看是整个套件的问题，不是某一个测试。在 #1174 查清之前，Swift 超时要先看 load，再怀疑代码。

## 6. 未完成的事

- #1178：通过 `node:test` `run()` 让「最长优先」真正生效。
- #1174：负载下的 Swift 套件卡住。
- #1179：merge-gate 的串联用法。
- #1173、#1180：本轮审计的后续项。
- main 上 Swift 相关 job 比 PR 慢一倍左右，原因未查（第 2 节）。
- `OWNER_GATES_MAX_LOAD` 的取值，等 owner 看数据决定。
