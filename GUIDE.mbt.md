# 在 MoonBit 里检查一组 unit

这些示例和库一起参加 `moon test`。使用包的默认名称 `@moonsystemd`。如果在 `moon.pkg` 中取了别名 `@sd`，调用时换成相应前缀即可。

## 先找出真正生效的启动命令

保留解析时的文件名。后面问“谁改了这条命令”时，就能拿到原始行列。
`merge_dropins` 按调用者给出的次序重放，最后再实例化，避免重复展开百分号。

```mbt check
///|
test "guide: replace a templated command" {
  let base = @moonsystemd.parse_unit(
    "[Service]\nExecStart=/old %i",
    name="sync@.service",
  )
  let patch = @moonsystemd.parse_unit(
    "[Service]\nExecStart=\nExecStart=/new %i %%i",
    name="90.conf",
  )
  let file = @moonsystemd.merge_dropins(base, [patch]).instantiate("blue")
  let starts = file.entries("Service", "ExecStart")
  assert_eq(starts.length(), 1)
  assert_eq(starts[0].value, "/new blue %i")
  assert_eq(starts[0].source, "90.conf")
  assert_eq(starts[0].line, 3)
}
```

## 文件名、目标名和模板名

实例可以由模板提供。把请求的实例名展示给运维人员，把定义文件名交给编辑器定位。

```mbt check
///|
test "guide: locate a service template" {
  let watch = @moonsystemd.parse_unit(
    "[Path]\nPathChanged=/run/inbox\nUnit=sync@blue.service",
    name="inbox.path",
  )
  let worker = @moonsystemd.parse_unit(
    "[Service]\nExecStart=/bin/sync %i",
    name="sync@.service",
  )
  let report = @moonsystemd.audit([worker, watch])
  let link = report.activations[0]
  assert_eq(link.target, "sync@blue.service")
  assert_eq(link.definition.unwrap(), "sync@.service")
  assert_eq(link.resolution, "template")
  assert_eq(link.origin.unwrap().line, 3)
  assert_eq(report.errors, 0)
}
```

## 在变更检查里只处理新增问题

同一批文件有旧警告时，也能单独取出变更带来的新警告。若只关心新增错误，过滤 `introduced`。要连加固退化一起检查，使用 `has_regression()`。

```mbt check
///|
test "guide: empty User restores the service default" {
  let old = @moonsystemd.parse_unit(
    "[Service]\nUser=sync\nExecStart=/bin/sync",
    name="sync.service",
  )
  let next = old.with_dropin("[Service]\nUser=", source="40.conf")
  let delta = @moonsystemd.diff([old], [next])
  assert_true(delta.has_regression())
  assert_eq(delta.introduced.length(), 1)
  assert_eq(delta.introduced[0].rule_id, "root-user")
  let setting = delta.changes[0].settings[0]
  assert_true(setting.after is Some([]))
  assert_eq(setting.after_reset.unwrap().source, "40.conf")
}
```

## 推算下一次执行时间

`next_utc` 的起点不包含在结果内。无有效日期返回空数组，非法表达式则抛出带位置的 `ParseError`。

```mbt check
///|
test "guide: the last Friday of each month" {
  let cal = @moonsystemd.parse_calendar("Fri *-*~01..07 18:00:00")
  let next = cal.next_utc("2027-01-29T18:00:00Z", iterations=2)
  assert_eq(next.join(", "), "2027-02-26T18:00:00Z, 2027-03-26T18:00:00Z")
  let impossible = @moonsystemd.parse_calendar("2027-02-29")
  assert_true(impossible.next_utc("2027-01-01").is_empty())
  let delay = @moonsystemd.parse_timespan("1.5h 5us")
  assert_eq(delay.microseconds().unwrap(), 5400000005UL)
}
```

## 重放多个搜索目录

把各目录的文件按优先级从高到低传入。纯文本接口同样适用于内存中的 Git 快照。先检查 `diagnostics`，有解析错误的单元不会出现在 `units` 里。批量报告可以直接用 `set.audit()`，它会带上所有诊断。

```mbt check
///|
test "guide: resolve a local override above a vendor setting" {
  let set = @moonsystemd.resolve_units(
    [
      { path: "etc/app.service.d/10.conf", text: "[Service]\nUser=app", },
      { path: "lib/app.service", text: "[Service]\nExecStart=/bin/app", },
      { path: "lib/app.service.d/10.conf", text: "[Service]\nUser=root", },
    ],
    layered=true,
  )
  assert_true(set.diagnostics.is_empty())
  assert_eq(set.units[0].get("Service", "User").unwrap(), "app")
  assert_eq(set.layers[0].shadowed[0], "lib/app.service.d/10.conf")
  assert_eq(set.audit().errors, 0)
}
```

## 合并定时条件

`forecast` 用每个 timer 生效的日历规则生成时间表。两条规则同时命中时，事件上的 `matches` 表示命中数，来源取第一条。目标是否存在可以通过 `activations` 另行检查。

```mbt check
///|
test "guide: coalesce two calendar rules" {
  let file = @moonsystemd.parse_unit(
    "[Timer]\nOnCalendar=hourly\nOnCalendar=daily",
    name="rollup.timer",
  )
  let plan = @moonsystemd.forecast([file], "2026-12-31T23:59:59Z", iterations=2)
  assert_eq(plan.events[0].matches, 2)
  assert_eq(plan.events[0].target, "rollup.service")
  assert_eq(plan.events[1].utc.iso8601(), "2027-01-01T01:00:00Z")
}
```
