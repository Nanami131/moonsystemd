# moonsystemd

[![CI](https://github.com/Nanami131/moonsystemd/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Nanami131/moonsystemd/actions/workflows/ci.yml)

一个离线检查 systemd 配置的 MoonBit 库和命令行工具。把两个目录交给它，看哪些设置真正发生了变化、哪个覆盖文件引入了启动环、哪些服务放宽了权限。也可以只算一条 `OnCalendar=` 接下来何时触发。

只读传入的文件。分析不连接 PID 1，不执行 unit 中的命令，也不依赖系统安装 systemd。根包只用 MoonBit 标准库。

[可运行的库示例](GUIDE.mbt.md) · [命令与预期输出](CLI.md) · [公开接口](pkg.generated.mbti) · [复验](#verify) · [MIT](LICENSE)

## 一分钟复现一次发布回归

在仓库根目录运行。需要 MoonBit 工具链，下面用 native，也可以把第一条命令的目标换成 `js` 并安装 Node.js。

```sh
moon run cmd/main --target native -- audit examples/rollout/before
```

```text
collect.service  exposure_score=4.6/10
collect.path -> collect.service [exact]
collect.socket -> collect.service [exact]
collect.timer -> collect.service [exact]
4 units, 0 errors, 0 warnings
```

这三个入口都能启动采集服务。现在多放两个 drop-in，再比较生效配置。

```sh
moon build --target native
ms=_build/native/debug/build/cmd/main/main.exe
"$ms" diff examples/rollout/before examples/rollout/after
```

输出开头是 `modified collect.service  exposure 4.6 -> 6.7`，末行是 `2 units changed, 5 new findings, 0 resolved`。从报告点回原文件，可以找到三个容易漏掉的细节。

- [40-compat.conf 第 2 行](examples/rollout/after/collect.service.d/40-compat.conf#L2) 写了 `Before=collect.path`。路径单元本来就排在被触发的服务之前，两个方向合起来成环。
- [同一文件第 5、7 行](examples/rollout/after/collect.service.d/40-compat.conf#L5) 清空 `User=`，服务恢复默认 root 身份。又设置了 `RemainAfterExit=yes`，上一次任务退出后仍处于 active，整点到来时可能不会再启动。
- [50-network.conf](examples/rollout/after/collect.socket.d/50-network.conf) 换成了数据报监听，却要求每条连接派生一个实例。这里应使用 `Accept=no`。若确实需要按连接启动，则应改用面向连接的监听，并提供 `collect@.service`。

示例只用于分析。要核对修复效果，交换两个目录再跑一次。原有的五项问题将出现在 `resolved` 中。

## 接到 CI

```sh
"$ms" audit --format sarif --fail-on error examples/rollout/after > _build/review.sarif
"$ms" diff --format json --fail-on regression examples/rollout/before examples/rollout/after
```

上面两条命令均会写完报告并返回 **1**。省略 `--fail-on` 时，检查完成就返回 **0**，便于由调用方处理报告。

| 命令 | 可选门槛 | 何时返回 1 |
| --- | --- | --- |
| `audit` | `error` / `warning` | 有错误 / 有错误或警告 |
| `diff` | `change` / `regression` | 有生效配置或诊断变化 / 有新增错误、警告或既有服务的任一风险项变差 |
| 两者 | `never`（默认） | 不因检查结果改变退出码 |

参数错误、读取失败、单文件解析失败返回 **2**。批量 `audit` 将 unit 语法错误记作 `unit-syntax`，跳过受影响的单元，继续检查其余文件。`diff` 若遇到语法错误会直接返回 2，避免把解析失败误报为文件删除。诊断和报告均写到标准输出。

```text
audit [--layered] [--format json|sarif|text] [--fail-on error|warning|never] <path...>
diff [--format json|text] [--fail-on regression|change|never] <before> <after>
parse [--dropin FILE]... [--instance NAME] [--json] <unit-file>
timers [--layered] [--from ISO8601-UTC] [--iterations N] [--json] <path...>
calendar [--from ISO8601-UTC] [--iterations N] [--json] <expr>
timespan [--json] <duration>
```

支持 `--key=value`、`--` 参数分隔符和 `--version`。含星号的表达式建议用单引号括起来。

## 多目录覆盖与来源

```sh
"$ms" audit --layered examples/roots/etc examples/roots/run examples/roots/lib
```

```text
worker.service  exposure_score=5.6/10
worker.service  apply examples/roots/run/service.d/10.conf
worker.service  apply examples/roots/etc/worker.service.d/20.conf
worker.service  skip examples/roots/lib/worker.service.d/20.conf
1 units, 0 errors, 0 warnings
```

默认各目录独立，同名 unit 会报 `duplicate-unit`。`--layered` 把参数当作从高到低的搜索路径，适合在本地重放从机器上导出的目录。

1. 同名主文件只取最先遇到的一份。零字节主文件视作屏蔽，通用覆盖文件不会使它重新生效。
2. 同名 `.conf` 按 systemd 245 的顺序选择。逐个根目录查找名称相关的覆盖，目录内先看完整名称，再看模板和从长到短的短横线前缀。所有根目录都找过后，才按相同的根目录次序看 `service.d/` 等类型目录。
3. 被选中的文件按 UTF-8 文件名排序后重放。落选文件的语法不会影响结果。`layers` 列出主文件、依次应用的文件和被遮蔽的文件。

只扫描目录顶层的 unit 和相应的 `.d/*.conf`，不遍历 `.wants/` 或 `.requires/`。单独传入文件时只分析传入的集合。不会查询主机的实际加载路径、符号链接关系或安装状态。

### 单个模板的覆盖与展开

```sh
"$ms" parse --dropin examples/10-replace.conf --instance blue --json examples/queue-worker@.service
```

```json
{"name":"queue-worker@blue.service","sections":{"Unit":{"Description":"Queue blue on queue-worker@blue.service"},"Service":{"Type":"simple","User":"worker","ExecStart":["/opt/bin/new-worker blue --role=worker --literal=%i"],"Environment":["MODE=live"],"NoNewPrivileges":"yes","CapabilityBoundingSet":[]}}}
```

`parse` 按手工指定的次序应用 `--dropin`。可重复传入，也可在一个选项后连续列出多个 `.conf`。标量通常以后写为准，列表保留顺序。空值在 JSON 中分别表示为 `""` 和 `[]`。有几处值得单独留意。

- `ExecStart=` 先清空再写新命令。[错误示例](examples/incident/api.service.d/10-replace.conf) 漏掉了清空，运行 `"$ms" audit examples/incident` 可看到两条命令的冲突。
- 定时条件共享复位，监听地址、路径监视条件也各自共享复位。例如空的 `PathChanged=` 可以同时移除旧的 `DirectoryNotEmpty=`。具体列表见 [unit.mbt](unit.mbt)。
- 依赖边只能追加。空的 `After=`、`Requires=` 等不会移除旧边。按 systemd 245 的行为，Timer 和 Path 的首个非空 `Unit=` 绑定目标，后续赋值会触发 `ignored-activation-target`。绑定值无效时工具会诊断，不尝试猜测管理器如何恢复。
- `--instance` 支持 `%n %N %p %P %i %I %j %J %f %t %S %E %C %L %T %V %%`。未知代码原样保留，系统目录使用固定默认值。不会加载主机环境、用户数据库或 `EnvironmentFile=`。

## 报告怎么读

### audit

- `activations` 列出请求名 `target` 和找到的定义名 `definition`。`resolution` 区分直接匹配、模板、别名、缺失、空定义、歧义、无效引用和离线无法展开的引用。`Accept=yes` 默认寻找同名的 `@.service`。缺失警告只针对这批输入，声明了 `Alias=` 也不保证线上已经启用。
- `findings` 带规则、级别、文件和从 1 开始的行列。列按 UTF-16 代码单元计算。跨文件的另一处依据在 `evidence` 中，对应 SARIF 2.1.0 的 `relatedLocations`。每个成环的强连通分量给一条真实闭环。图中包含显式 `Before=/After=` 和已解析目标的触发顺序，不把多个实例合并成同一个模板节点。
- `exposure_score` 取进程型服务的最大值，无可评分服务时省略。每个服务将 `factors[].tenths` 相加再除以 10，最高取 10。例如默认 root 计 1.8 分，未限制能力边界计 1.2 分。具体理由和权重见 [security.mbt](security.mbt)。这是一套静态估计，不复刻 `systemd-analyze security` 的版本权重，也不判断运行时内核能力。

### diff

两边各传一个文件或目录，按文件名匹配 unit。改名会表现为删除和新增。按节名和键比较生效值，保留同键列表内的次序，忽略注释、文件移动、相同行为的覆盖来源变化。不会把 `60s` 和 `1min` 等不同字面值归一成同一配置。

- `changes[].settings` 同时保留两侧的值和来源。缺失字段表示没有这个键，空数组表示已清空。共享复位时，`after_reset` 还能指向另一个键。
- `introduced` 和 `resolved` 按单元名、规则、级别、消息和关联单元匹配，重复问题按出现次数抵消。行号变化不会重新打开旧问题。
- `regression` 还会比较两边都能评分的同名服务。即使总分均已封顶，某个控制项放宽仍会被发现。新增或移除服务没有可比的旧分数，仍会比较诊断。

## 把多个 timer 排到一张时间表

```sh
"$ms" timers --from 2027-01-04T08:59:59Z --iterations 4 examples/schedule
```

```text
2027-01-04T09:00:00Z  cache.timer -> warm@cache.service  examples/schedule/cache.timer:3 (2 matches)
2027-01-04T09:00:00Z  report.timer -> report.service  examples/schedule/report.timer:2
2027-01-04T09:30:00Z  report.timer -> report.service  examples/schedule/report.timer:3
2027-01-04T10:00:00Z  cache.timer -> warm@cache.service  examples/schedule/cache.timer:3
cache.timer  non-calendar triggers omitted
```

工作日 9 点，`cache.timer` 的整点规则和[高峰规则](examples/schedule/cache.timer.d/30-peak.conf)同时命中，只算一次，位置指向首条命中规则。不同 timer 同时触发则按名称排列。`--iterations` 限制整张表的事件数。库用标准库优先队列，每条日历规则只保留一个待合并的时间点。

这里只列 UTC 日历计划，不模拟开机时刻、服务状态、随机延迟、精度窗口或停机补触发。含其他触发条件的 timer 会列在 `non_calendar` 中。目标名来自配置，是否能找到定义请另用 `audit` 检查。无效日历会定位到原文件并返回 2。

## 时间表达式

```sh
"$ms" calendar --from 2026-12-31T23:59:59Z --iterations 2 --json 'Mon..Fri *-*~01 18:00:00'
"$ms" timespan --json '1year 1month 1.5h 5us'
```

```text
{"normalized":"Mon..Fri *-*~01 18:00:00","next_utc":["2027-03-31T18:00:00Z","2027-04-30T18:00:00Z"]}
{"microseconds":34192800000005,"normalized":"1y 1month 1h 30min 5us"}
```

1、2 月最后一天都在周末。要找每月最后一个星期五，用 `Fri *-*~01..07 18:00:00`。

- 从严格晚于 `--from` 的时间开始，默认基准是 `1970-01-01T00:00:00Z`。默认 1 次，可取 0–100000 次。搜索范围是 1970–2199 年，合法但无匹配的日历返回空数组。支持星期集合、区间、步长、倒数日、别名、整秒时间戳及小数秒。按 systemd 245 语法写 `*:0/15`。当步长不能整除 60 时，`*:0/7` 和显式区间 `*:0..59/7` 在跨小时处可能不同。规范化串仅供展示。
- 默认时区 UTC。内置部分命名时区和夏令时规则，见 [zone.mbt](zone.mbt)。未收录的区域会报错。不会自动加载 IANA 数据或未来的政策更新。
- 时长裸数字按秒计。`M` 是月，`m` 是分。年固定为 31,557,600 秒，月固定为 2,629,800 秒。有限时长用十进制整数输出，`infinity` 单独表示。超过 `2^53−1` 时 JS 的普通数字可能失去精度，库接口可直接取得 `UInt64?`。

## 在另一个 MoonBit 模块中使用

把本仓库和 `consumer/` 放在同一父目录，在父目录建 `moon.work`，内容为 `members = ["moonsystemd", "consumer"]`。无需在线发布。

`consumer/moon.mod`

```text
name = "sample/consumer"
version = "0.1.0"
import {
  "nanami131/moonsystemd@0.1.0",
}
```

`consumer/moon.pkg`

```text
import {
  "nanami131/moonsystemd" @sd,
}
pkgtype(kind: "executable")
options(link: { "native": { "cc-link-flags": "-lpthread" } })
```

`consumer/main.mbt`

```moonbit
fn main {
  let set = @sd.resolve_units([
    { path: "sync.path", text: "[Path]\nPathChanged=/run/inbox" },
    { path: "sync.service", text: "[Service]\nExecStart=/bin/sync" },
  ])
  let report = set.audit()
  for edge in report.activations {
    println("\{edge.trigger} -> \{edge.target}")
  }
}
```

在 `consumer/` 运行 `moon run . --frozen --target native`，输出 `sync.path -> sync.service`。更多例子见 [GUIDE.mbt.md](GUIDE.mbt.md)，其中的代码随 `moon test` 一起执行。

| 用途 | 根包入口 |
| --- | --- |
| 解析和合并 | `parse_unit`、`merge_dropins`、`resolve_units`、`UnitFile::instantiate` |
| 追查来源 | `assignments`、`entries`、`origin`、`get`、`values`、`has`、`environment` |
| 检查依赖 | `activations`、`ordering_edges`（仅显式顺序）、`check_units` |
| 评估与比较 | `assess_security`、`audit`、`UnitSet::audit`、`AuditReport::sarif`、`diff` |
| 计算时间 | `forecast`、`parse_calendar`、`parse_utc`、`Calendar::next`、`Calendar::next_utc`、`parse_timespan` |

<a id="verify"></a>
## 复验

已用 `moon 0.1.20261218`、`moonc v1.0.0-rc3+59b6157b9`、Node.js 22.23.1 在 Ubuntu 20.04 上测试。四个目标为 native、js、wasm、wasm-gc。

```sh
moon fmt --check
moon check --target all --deny-warn
moon test --target all --deny-warn
moon build --target all --deny-warn
moon testcli test CLI.md
```

- `bash scripts/check.sh` 同时验证调试和优化构建、公开接口、CLI 的真实退出码与四端输出，还会生成本地文档和模块压缩包。需要 Bash、Node.js 及完整 MoonBit 工具链。
- `bash scripts/check.sh --system-units` 额外读取 `/lib/systemd/system` 下非符号链接的 service、timer、socket、path，逐字节对比四端报告，核对 JSON 与 SARIF 的规则和位置。
- `bash scripts/reference.sh` 在 native 调试构建后与 systemd 245 对照日历、时长和临时 unit。需要可用的 `systemd-analyze verify`，用 `--time-only` 可只对照时间。脚本不安装或启动服务。

### 适用边界

单元文本按 UTF-8 读取，支持 BOM、CRLF 和跨注释续行。单个物理行或逻辑行最多 1,048,576 个 UTF-16 代码单元，单文件最多 65,536 个逻辑条目。实例化后的值合计最多 16,777,216 个代码单元。日历表达式最多 65,536 个代码单元，每个数字字段最多 256 项。

工具只检查已实现的指令和顺序约束。未知指令默认保留为标量。端口检查覆盖 Internet 端口范围和部分地址族组合，不探测网卡、端口占用或虚拟机套接字。线上行为仍受管理器版本、默认依赖和运行环境影响。

根包无主机 I/O。CLI 在 native 和 WASI 使用标准库文件接口，JS 使用 Node 内置文件接口，Wasm-GC 使用 `moonrun` 文件接口。glibc 2.31 下 native 链接需要 `-lpthread`，根包采用 `foreign_library` 生成静态库，命令行入口在 [cmd/main](cmd/main)。

## 许可

代码、示例和文档采用 [MIT 许可证](LICENSE)。仓库不附带 systemd 源码、发行版 unit 文件或第三方运行时。分发副本时请保留版权和许可声明。
