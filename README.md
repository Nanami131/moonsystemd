# moonsystemd

在提交前检查 systemd 配置。输入 unit 和 drop-in 文本，就能读出生效的命令、推算定时器的下一次 UTC 触发时间、找出跨文件的启动顺序环，并把审计结果导出为 JSON 或 SARIF 2.1.0。

根包 `nanami131/moonsystemd` 和 [CLI](cmd/main) 均用 MoonBit 编写，只依赖标准库和目标运行时。分析过程不连接 PID 1，不启动服务，不执行 unit 里的命令，也不调用外部分析器。许可证为 [MIT](LICENSE)。

[公开接口](pkg.generated.mbti) · [四端复验](#verify)

## 一分钟复现一次错误覆盖

在仓库根目录运行。`examples/incident` 只用于分析，里面故意保留了几种配置错误。

```sh
moon run cmd/main --target native -- audit examples/incident
```

报告里有一条指向 [10-replace.conf 第 3 行](examples/incident/api.service.d/10-replace.conf#L3) 的 `multiple-exec-start`。原服务的启动命令仍在，新的又追加了一条。下面这个正确的覆盖文件先写了空的 `ExecStart=`，再写新命令。

```sh
moon build --target native
ms=_build/native/debug/build/cmd/main/main.exe
"$ms" parse --dropin examples/10-replace.conf --instance blue \
  --json examples/queue-worker@.service
```

```json
{"name":"queue-worker@blue.service","sections":{"Unit":{"Description":"Queue blue on queue-worker@blue.service"},"Service":{"Type":"simple","User":"worker","ExecStart":["/opt/bin/new-worker blue --role=worker --literal=%i"],"Environment":["MODE=live"],"NoNewPrivileges":"yes","CapabilityBoundingSet":[]}}}
```

[覆盖原文](examples/10-replace.conf) 中间的整行注释没有混进启动参数。`%i` 变成 `blue`，`%j` 取前缀末段 `worker`，`%%i` 只展开一次，留下字面量 `%i`。

## 命令行

以下示例沿用前面的 `ms` 变量。也可以用 `moon run cmd/main --target js --` 后接相同的命令和参数。

```text
calendar [--from ISO8601-UTC] [--iterations N] [--json] <expr>
timespan [--json] <expr>
parse [--dropin FILE]... [--instance NAME] [--json] <unit-file>
audit [--format json|sarif|text] <path...>
```

支持 `--key=value` 和 `--` 参数分隔符。建议把表达式放在单引号中，防止终端展开星号。输出和可读诊断写到标准输出。参数、时间表达式、文件读取或单文件语法失败时退出码为 2。批量审计会收集语法错误并继续检查其余文件，报告完成时返回 0。CI 可依据 JSON 中的 `errors` 和 `warnings` 自定门槛。

### 月末、星期和不可能的日期

```sh
"$ms" calendar --from 2026-12-31T23:59:59Z --iterations 5 \
  --json 'Mon..Fri *-*~01 18:00:00'
```

```json
{"normalized":"Mon..Fri *-*~01 18:00:00","next_utc":["2027-03-31T18:00:00Z","2027-04-30T18:00:00Z","2027-05-31T18:00:00Z","2027-06-30T18:00:00Z","2027-08-31T18:00:00Z"]}
```

1、2、7 月的最后一天都在周末。要找每月最后一个星期五，可以用 `Fri *-*~01..07 18:00:00`。

```sh
"$ms" calendar --from 2026-12-31T23:59:59Z --iterations 5 --json 'Fri *-*-13 00:00:00'
"$ms" calendar --from 2026-01-01T00:00:00Z --json '2027-02-29'
"$ms" calendar --json '24:00'
```

```text
{"normalized":"Fri *-*-13 00:00:00","next_utc":["2027-08-13T00:00:00Z","2028-10-13T00:00:00Z","2029-04-13T00:00:00Z","2029-07-13T00:00:00Z","2030-09-13T00:00:00Z"]}
{"normalized":"2027-02-29 00:00:00","next_utc":[]}
OnCalendar:1:1: value must be in 0..23
```

- 严格晚于 `--from`。为了让每次构建结果可复现，省略时基准固定为 `1970-01-01T00:00:00Z`。默认取 1 次，可取 0 到 100000 次。基准支持日期、UTC 时间和 1 至 6 位小数秒。
- 对齐本机 systemd 245 的语法和 1970–2199 搜索窗口。支持星期集合、双点区间、数字锚点步长、月末倒数、别名、整秒 `@timestamp` 和秒字段的小数。该版本接受 `*:0/15`，拒绝 `*:*/15`。为限制畸形输入的成本，表达式最多 65,536 个 UTF-16 代码单元，每个数字字段最多 256 项。
- 合法日历找不到未来日期时返回空数组。语法错误会返回非零退出码。规范化仅供展示，例如 245 会把 `00:00:00..02` 显示成 `*-*-* 00:00:*`，求值始终保留原区间。
- 默认 UTC。可显式使用 UTC、GMT、Etc/GMT 偏移及部分命名时区，包括上海、东京、加德满都、新加坡、伦敦、柏林、纽约和悉尼。完整名单及夏令时规则在 [zone.mbt](zone.mbt)。输出一律是 UTC。未收录的区域会报错。内置规则不覆盖整套 IANA 数据，也不会自动获取将来的政策调整。

### 微秒时长

```sh
"$ms" timespan --json '1year 1month 1.5h 5us'
"$ms" timespan --json infinity
"$ms" timespan --json '-1s'
```

```text
{"microseconds":34192800000005,"normalized":"1y 1month 1h 30min 5us"}
{"microseconds":"infinity","normalized":"infinity"}
TimeSpan:1:1: negative durations are not allowed
```

裸数字按秒计。`M` 是月，`m` 是分。年固定为 31,557,600 秒，月固定为 2,629,800 秒。`TimeSpan` 的小数按每一位的单位权重截断，`OnCalendar` 的秒字段则舍入到微秒。解析时检查单项和累加溢出，保留无穷大的特殊值。

有限时长以十进制整数原样写入 JSON。超过 `2^53−1` 时，普通 JS `JSON.parse` 的 `Number` 可能失去精度。需要完整精度时，用能保留大整数的 JSON 读取器，或直接调用返回 `UInt64?` 的 `TimeSpan::microseconds()`。

### 配置复位与来源

- `parse` 依照 `--dropin` 给出的顺序叠加，可重复此选项，也可在单个选项后连续传入多个 `.conf`。空值清空，标量以后写为准，命令、环境、依赖、定时条件等可重复键保留每次赋值。JSON 中标量为字符串，列表为字符串数组。清空后分别为 `""` 和 `[]`。
- `OnCalendar=` 与单调定时条件共享复位，`Listen*`、`Condition*` 和 `Assert*` 也按各自的列表复位。重复键表见 [unit.mbt](unit.mbt)。未列出的指令默认作为标量保留。依赖的空值按本库的配置重放模型处理，实际管理器对移除依赖有额外限制。
- 传入 `--instance` 后展开 `%n %N %p %P %i %I %j %J %f %t %S %E %C %L %T %V %%`。未知代码原样保留。主机目录采用系统管理器的固定默认值。不会读取主机环境、`EnvironmentFile=` 或用户数据库。
- 文本按 UTF-8 读取，支持 BOM 和 CRLF。文件、行、列均来自原始输入，行列从 1 开始，列按 UTF-16 代码单元计。单个物理行或逻辑行最多 1,048,576 个代码单元，单文件最多 65,536 个逻辑条目，含节头。单项展开上限同逻辑行，实例化后的值总计至多 16,777,216 个代码单元。

### 目录审计与 SARIF

```sh
"$ms" audit --format text examples/incident |
  grep -E 'exposure_score=10|ordering-cycle|multiple-exec-start|^4 units'
"$ms" audit examples/hardened.service
```

```text
api.service  exposure_score=10/10
examples/incident/api.service:3:1: error [ordering-cycle] After=/Before= ordering cycle: api.service -> cache.service -> db.service -> api.service
examples/incident/api.service.d/10-replace.conf:3:1: error [multiple-exec-start] Multiple ExecStart= commands for Type=simple. Only Type=oneshot allows more than one. Clear ExecStart= before replacing it in a drop-in.
4 units, 6 errors, 5 warnings
hardened.service  exposure_score=0/10
1 units, 0 errors, 0 warnings
```

```sh
"$ms" audit --format json examples/incident > _build/report.json
"$ms" audit --format sarif examples/incident > _build/report.sarif
```

目录模式读取顶层 unit 和对应的 `.d/*.conf`。类型、短横线前缀、模板和具体单元目录中，同名文件取更具体的一份，再按文件名字典序重放。单独传文件时只分析传入的集合。不会递归搜寻整台机器或把 `.wants` 子目录当作新单元。

审计覆盖启动命令数量、服务类型与重启策略、常用布尔和沙箱模式、时间值、触发器、直接的 `Requires` 与 `Conflicts` 矛盾，以及 `After` 和 `Before` 构成的顺序环。每个成环的强连通分量给出一条真实闭合路径。孤儿 Timer 只表示在输入集合及其声明的别名、模板中找不到目标。SARIF 的 `ruleId`、`level`、`message.text` 与 `locations` 可直接关联到源文件。

`exposure_score` 的范围是 0–10，越高表示暴露越多。按 [security.mbt](security.mbt) 中 20 个基线控制项累加，默认 root 计 1.8 分、能力边界未限制计 1.2 分、未开启 `NoNewPrivileges` 计 1 分。根目录可写、高权限的 `AmbientCapabilities`和 `+` 特权命令另加风险。将每项 `factors[].tenths` 相加再除以 10，最高取 10。汇总取进程型服务中的最大值。没有可评分服务时，库返回 `None`，JSON 省略汇总的 `exposure_score`。没有评分的单元也省略该字段。

这是对提交文件的静态估计。它不复刻 `systemd-analyze security` 的全部版本权重，不查询运行中进程、内核特性、隐式依赖或管理器默认配置。0 分也不能证明服务在实际环境中安全。

## 从另一个 MoonBit 模块直接导入

无需发布到 Mooncakes。把本仓库和新建的 `consumer/` 放在同一父目录，在父目录创建 `moon.work`。

```text
members = ["moonsystemd", "consumer"]
```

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
  try {
    let base = @sd.parse_unit(
      "[Service]\nExecStart=/old\nUser=worker",
      name="queue-worker@.service",
    )
    let patch = @sd.parse_unit(
      "[Service]\nExecStart=\nExecStart=/new %i %%i",
      name="10.conf",
    )
    let unit = @sd.merge_dropins(base, [patch]).instantiate("blue")
    println(unit.values("Service", "ExecStart").join(" "))
    let cal = @sd.parse_calendar("Fri *-*-13")
    println(cal.next_utc("2026-12-31T23:59:59Z", iterations=2).join(", "))
    println(@sd.parse_timespan("1.5h 5us").microseconds().unwrap_or(0UL))
    println(@sd.audit([unit]).render())
  } catch {
    e => println(e.diagnostic())
  }
}
```

在 `consumer/` 中运行 `moon run . --frozen --target native`。开头三行应为下列内容，随后是暴露度和两条警告。

```text
/new blue %i
2027-08-13T00:00:00Z, 2028-10-13T00:00:00Z
5400000005
```

| 要做的事 | 根包入口 |
| --- | --- |
| 查看原始记录、有效值、最后一次复位 | `unit.assignments()`、`unit.entries(section, key)`、`unit.origin(section, key)` |
| 取最后值、所有值、区分缺失与清空 | `unit.get(...)`、`unit.values(...)`、`unit.has(...)` |
| 解析覆盖文本、获取显式环境 | `unit.with_dropin(text, source="90.conf")`、`unit.environment()` |
| 从已校验的时刻推进一步 | `cal.next(@sd.parse_utc(from))` 返回 `UtcTime?` |
| 单独检查顺序边或语义 | `@sd.ordering_edges(units)`、`@sd.check_units(units)` |
| 检查沙箱、导出报告 | `@sd.assess_security(unit)`、`@sd.audit(units).sarif()` |

<a id="verify"></a>
## 四端复验

实测工具链为 `moon 0.1.20261218`、`moonc v1.0.0-rc3+59b6157b9`、Node.js 22.23.1、Ubuntu 20.04。项目没有第三方模块依赖。

```sh
moon fmt --check
moon check --deny-warn
moon check --target all --deny-warn
moon test --target all --deny-warn
moon test --target all --release --deny-warn
moon build --target all --deny-warn
moon build --target all --release --deny-warn
```

`all` 在该版本覆盖 `wasm-gc`、`wasm`、`js`、`native`。可以把 `all` 换成其中一个目标单独运行。根包没有主机 I/O。CLI 在 native 和 WASI 使用标准库文件接口，在 JS 声明 Node 内置 `node:fs` 只读方法，在 Wasm-GC 使用 `moonrun` 的文件接口。后两者需要对应宿主。项目没有 C 源文件、C FFI 或子进程调用。

当前工具链在 glibc 2.31 上链接 native 测试需要 `-lpthread`。给普通库加此链接选项时，整模块构建会尝试链接一个缺少 `main` 的可执行文件。因此根包选用 `pkgtype(kind: "foreign_library")` 产生静态库，供 MoonBit 使用的接口仍由根包直接导出。`cmd/main` 才是 CLI。

### 本地验证记录

以下是 2026 年 12 月 28 日在本机的开发验证记录。各批次可能存在重叠，不能相加作为独立样本数。仓库自动测试可独立运行，批量对拍使用的是开发期生成的输入。

| 检查 | 范围和结果 |
| --- | --- |
| 仓库自动测试 | 调试和优化构建每端各 233 项通过。包括 [512 种三节点有向图、230 年月末及多层覆盖性质测试](properties_test.mbt)。 |
| 时间对拍 | 本机 `systemd 245.4-4ubuntu3.24`。7,866 条不同日历输入，2,511 条匹配、5,355 条共同拒绝。5,342 条不同时长输入，2,525 条匹配、2,817 条共同拒绝。 |
| 追加日历边界 | 7,190 组复合列表和区间、6,400 组进位、3,896 组时区用例分别核对。官方 CLI 显示到秒，日历小数秒另由库测试断言。时长核对十进制微秒和可读串。 |
| 发行版文件 | `/lib/systemd/system` 顶层 195 个 service、23 个 socket、12 个 timer，排除符号链接。230 个均解析，字段存在性检查通过。四端逐文件 JSON 一致，调试和优化构建的整批三种报告也分别逐字节一致。 |
| 报告 | 该批文件有 0 个语义错误、535 个静态风险提示。逐项检查 SARIF 规则索引、级别、消息、路径、行和列。未使用在线 Schema 验证服务。 |
| 大输入 | 11 类各 2 MiB 的输入，包括长行、密集续行、空行、NUL 和扩展放大。四端正常返回结果或有界诊断。另用逐项递增的 UTC 参考序列核对了连续 100,000 次整秒和 100,000 次微秒触发。 |

在装有 systemd 245 的开发机，可以手动对照下面的两个例子。正式库和 CLI 运行时都不需要它。

```sh
TZ=UTC LC_ALL=C systemd-analyze calendar \
  --base-time='2026-12-31 23:59:59 UTC' --iterations=5 'Mon..Fri *-*~01 18:00:00'
TZ=UTC LC_ALL=C systemd-analyze timespan '1year 1month 1.5h 5us'
```

用以下 Bash 片段对本机发行版文件逐个复查。它只读取普通文件，将临时输出放在项目构建目录。发行版和安装的软件包会影响文件数量。

```bash
set -eu
ms=_build/native/debug/build/cmd/main/main.exe
js=_build/js/debug/build/cmd/main/main.js
mkdir -p _build/compare
units=()
for file in /lib/systemd/system/*.{service,socket,timer}; do
  if [[ -L "$file" || ! -f "$file" ]]; then continue; fi
  units+=("$file")
  "$ms" parse --json "$file" > _build/compare/native
  node "$js" parse --json "$file" > _build/compare/js
  cmp _build/compare/native _build/compare/js
  for target in wasm wasm-gc; do
    moonrun "_build/$target/debug/build/cmd/main/main.wasm" -- \
      parse --json "$file" > "_build/compare/$target"
    cmp _build/compare/native "_build/compare/$target"
  done
done
echo "checked ${#units[@]} unit files"
"$ms" audit --format sarif "${units[@]}" > _build/compare/units.sarif
```

本机对上述报告执行 `sha256sum _build/compare/units.sarif`，得到 `06b8ff85e094b49fbace4b352eeccc4e41ecfd507ddb4632514d525827bd8f63`。路径或文件集变化都会改变这个值。

<details>
<summary>用 Bash 自动核对 16 个 systemd 245 参考样例</summary>

这段可选的开发检查只比较官方输出中的规范化串、绝对时间、微秒值和可读时长，忽略随当前时间变化的 `From now`。`diff` 返回非零即可看到第一处差异。

```bash
set -euo pipefail
export TZ=UTC LC_ALL=C
ms=_build/native/debug/build/cmd/main/main.exe
for expr in 'Mon..Fri *-*~01 18:00:00' 'Fri *-*-13' '*:0/7' '*:0..59/7' \
            '2027-02-29' '2026-04-31' '*-02-29' 'Mon..Fri 09,17:30' 'quarterly'; do
  expected=$(systemd-analyze calendar --iterations=5 \
    --base-time='2026-12-31 23:59:59 UTC' -- "$expr" | awk '
    /Normalized form:/ { sub(/^.*form: +/, ""); sub(/ +$/, ""); print "Normalized: " $0 }
    /Next elapse:|Iter\. #/ {
      sub(/^ *[^:]*: +/, "")
      if (++i == 1) printf "Next UTC: "
      print ($1 == "never" ? "[]" : $2 "T" $3 "Z")
    }')
  actual=$("$ms" calendar --from 2026-12-31T23:59:59Z --iterations 5 "$expr")
  diff -u <(echo "$expected") <(echo "$actual")
done
for span in '1year' '1month' '1.23456789min' '2h30min' '20us' '9223372036854775807us' infinity; do
  expected=$(systemd-analyze timespan -- "$span" | awk '
    $1 == "us:" { us = $2 }
    $1 == "Human:" {
      sub(/^ *Human: +/, ""); sub(/ +$/, "")
      if ($0 == "infinity") us = "\"infinity\""
      printf "{\"microseconds\":%s,\"normalized\":\"%s\"}\n", us, $0
    }')
  diff -u <(echo "$expected") <("$ms" timespan --json "$span")
done
echo '16 reference cases passed'
```

</details>

<details>
<summary>复查根包测试覆盖</summary>

在干净检出中执行。Wasm-GC 测试对根包覆盖了 1,579 / 1,699 个编译器插桩点。这里不含命令行入口。文件读取、参数及退出码另外以真实进程验证。

```sh
moon test --target wasm-gc --enable-coverage --deny-warn
moon coverage report -p nanami131/moonsystemd -f full_summary
```

</details>
