///|
fn issues(
  files : Array[@moonsystemd.UnitFile],
  rule : String,
) -> Array[@moonsystemd.Finding] {
  @moonsystemd.check_units(files).filter(fn(item) { item.rule_id == rule })
}

///|
fn target_unit(name : String, deps : String) -> @moonsystemd.UnitFile raise {
  @moonsystemd.parse_unit("[Unit]\n" + deps, name=name + ".target")
}

///|
test "multiple ExecStart points to the surviving drop-in" {
  let base = service("Type=simple\nExecStart=/bin/old")
  let merged = base.with_dropin(
    "[Service]\n# forgotten reset\nExecStart=/bin/new",
    source="drop/10.conf",
  )
  let findings = issues([merged], "multiple-exec-start")
  assert_eq(findings.length(), 1)
  assert_eq(findings[0].file, "drop/10.conf")
  assert_eq(findings[0].line, 3)
  assert_eq(findings[0].level, "error")
}

///|
test "reset and replacement eliminate the multiple-command error" {
  let base = service("Type=simple\nExecStart=/bin/one\nExecStart=/bin/two")
  let fixed = base.with_dropin("[Service]\nExecStart=\nExecStart=/bin/three")
  assert_true(@moonsystemd.check_units([fixed]).is_empty())
}

///|
test "oneshot permits multiple commands but not Restart=always" {
  let unit = service(
    "Type=oneshot\nExecStart=/bin/one\nExecStart=/bin/two\nRestart=always",
  )
  let findings = @moonsystemd.check_units([unit])
  assert_eq(findings.length(), 1)
  assert_eq(findings[0].rule_id, "oneshot-restart")
}

///|
test "ExecStop-only oneshot requires RemainAfterExit" {
  let file = service("Type=oneshot\nExecStop=/bin/stop")
  assert_eq(issues([file], "missing-exec-start").length(), 1)
  assert_true(
    @moonsystemd.check_units([
      file.with_dropin("[Service]\nRemainAfterExit=yes"),
    ]).is_empty(),
  )
}

///|
test "quoted semicolons and escaped separators stay inside a command" {
  let file = service("ExecStart=/bin/sh -c 'echo ok ; echo again' \\;")
  assert_true(issues([file], "multiple-exec-start").is_empty())
  let two = service("ExecStart=/bin/one ; /bin/two")
  assert_eq(issues([two], "multiple-exec-start").length(), 1)
}

///|
test "unknown service type and restart policy are separate errors" {
  let unit = service("ExecStart=/bin/run\nType=simpel\nRestart=bad")
  assert_eq(issues([unit], "invalid-service-type").length(), 1)
  assert_eq(issues([unit], "invalid-restart").length(), 1)
}

///|
test "dbus service must declare BusName" {
  let unit = service("Type=dbus\nExecStart=/bin/db")
  assert_eq(issues([unit], "missing-bus-name").length(), 1)
  assert_true(
    issues(
      [unit.with_dropin("[Service]\nBusName=org.example.Foo")],
      "missing-bus-name",
    ).is_empty(),
  )
}

///|
test "audit uses effective duration fields only" {
  let unit = service(
    "ExecStart=/bin/start\nRestartSec=oops\nRestartSec=2s\nTimeoutStartSec=infinity\nWatchdogSec=-1",
  )
  let found = issues([unit], "invalid-timespan")
  assert_eq(found.length(), 1)
  assert_true(found[0].message.contains("WatchdogSec"))
  assert_eq(found[0].line, 6)
}

///|
test "bad calendar versus valid but never" {
  let timer = @moonsystemd.parse_unit(
    "[Timer]\nOnCalendar=2027-02-29\nOnCalendar=24:00\nOnBootSec=-2",
    name="bad.timer",
  )
  assert_eq(issues([timer], "invalid-on-calendar")[0].line, 3)
  assert_eq(issues([timer], "calendar-never")[0].line, 2)
  assert_eq(issues([timer], "invalid-timespan")[0].line, 4)
}

///|
test "calendar-never is not a relative expiry test" {
  let file = @moonsystemd.parse_unit("[Timer]\nOnCalendar=@0", name="a.timer")
  assert_true(issues([file], "calendar-never").is_empty())
}

///|
test "timer has no triggers after a list reset" {
  let file = @moonsystemd.parse_unit(
    "[Timer]\nOnBootSec=15min\nOnCalendar=",
    name="a.timer",
  )
  assert_eq(issues([file], "missing-timer-trigger").length(), 1)
}

///|
test "explicit Environment resolves quoted words, shadowing and unsets" {
  let file = service(
    (
      #|Environment="X=two words" Y=1 A=x=y NO_EQUALS
      #|Environment=Y=2 REMOVE=1
      #|UnsetEnvironment=Y=1 REMOVE
    ),
  )
  let env = file.environment()
  assert_eq(env["X"], "two words")
  assert_eq(env["Y"], "2")
  assert_eq(env["A"], "x=y")
  assert_false(env.contains("REMOVE"))
  assert_false(env.contains("NO_EQUALS"))
}

///|
test "three-node mixed ordering cycle has a real traversal" {
  let a = target_unit("a", "After=c.target")
  let b = target_unit("b", "After=a.target\nBefore=c.target")
  let c = target_unit("c", "Before=tail.target")
  let tail = target_unit("tail", "")
  let cycles = issues([tail, b, c, a], "ordering-cycle")
  assert_eq(cycles.length(), 1)
  assert_eq(cycles[0].related.join(" "), "a.target b.target c.target a.target")
  assert_eq(cycles[0].unit, "a.target")
  assert_eq(cycles[0].line, 2)
}

///|
test "reversed Before is the same order, not a cycle" {
  let a = target_unit("a", "After=b.target b.target")
  let b = target_unit("b", "Before=a.target")
  let edges = @moonsystemd.ordering_edges([a, b])
  assert_eq(edges.length(), 1)
  assert_eq(edges[0].before, "b.target")
  assert_eq(edges[0].after, "a.target")
  assert_true(issues([a, b], "ordering-cycle").is_empty())
}

///|
test "disjoint cycles each yield a witness" {
  let files = [
    target_unit("a", "After=b.target"),
    target_unit("b", "After=a.target"),
    target_unit("c", "Before=d.target"),
    target_unit("d", "Before=c.target"),
  ]
  assert_eq(issues(files, "ordering-cycle").length(), 2)
}

///|
test "one strongly connected component produces a single shortest witness" {
  let files = [
    target_unit("a", "Before=b.target c.target"),
    target_unit("b", "Before=c.target"),
    target_unit("c", "Before=a.target"),
  ]
  let cycles = issues(files, "ordering-cycle")
  assert_eq(cycles.length(), 1)
  assert_eq(cycles[0].related.join(","), "a.target,c.target,a.target")
}

///|
test "self-loop from a unit name specifier" {
  let file = target_unit("a", "After=%n")
  assert_eq(
    issues([file], "ordering-cycle")[0].related.join(","),
    "a.target,a.target",
  )
}

///|
test "non-ordering mutual requirements do not create start-order edges" {
  let files = [
    target_unit("a", "Requires=b.target"),
    target_unit("b", "Requires=a.target"),
  ]
  assert_true(@moonsystemd.ordering_edges(files).is_empty())
  assert_true(issues(files, "ordering-cycle").is_empty())
}

///|
test "Requires conflicts with a member in a different list position" {
  let a = target_unit(
    "a", "Requires=other.target db.target\nConflicts=db.target repair.target",
  )
  let found = issues([a], "requires-conflicts")
  assert_eq(found.length(), 1)
  assert_eq(found[0].related[0], "db.target")
}

///|
test "Conflicts is symmetric across unit files" {
  let a = target_unit("a", "Requires=b.target")
  let b = target_unit("b", "Conflicts=a.target")
  assert_eq(issues([a, b], "requires-conflicts").length(), 1)
}

///|
test "soft wants and missing external order endpoints" {
  let a = target_unit(
    "a", "Wants=b.target\nConflicts=b.target\nAfter=network.target",
  )
  assert_true(@moonsystemd.check_units([a]).is_empty())
  assert_eq(@moonsystemd.ordering_edges([a]).length(), 1)
}

///|
test "orphan timer uses basename by default" {
  let timer = @moonsystemd.parse_unit(
    "[Timer]\nOnCalendar=weekly",
    name="jobs.timer",
  )
  let found = issues([timer], "orphan-timer")
  assert_eq(found[0].related[0], "jobs.service")
  let svc = @moonsystemd.parse_unit(
    "[Service]\nExecStart=/bin/jobs",
    name="jobs.service",
  )
  assert_true(@moonsystemd.check_units([timer, svc]).is_empty())
}

///|
test "timer explicit target overrides matching basename" {
  let timer = @moonsystemd.parse_unit(
    "[Timer]\nUnit=other.target\nOnBootSec=1h",
    name="jobs.timer",
  )
  assert_eq(issues([timer], "orphan-timer")[0].line, 2)
  assert_true(
    issues([timer, target_unit("other", "")], "orphan-timer").is_empty(),
  )
}

///|
test "template satisfies a timer activation instance" {
  let timer = @moonsystemd.parse_unit(
    "[Timer]\nUnit=jobs-worker@cache.service\nOnCalendar=daily",
    name="cache.timer",
  )
  assert_true(
    issues([timer, service("ExecStart=/bin/%i")], "orphan-timer").is_empty(),
  )
}

///|
test "timer cannot activate another timer" {
  let timer = @moonsystemd.parse_unit(
    "[Timer]\nUnit=bad.timer\nOnActiveSec=1s",
    name="bad.timer",
  )
  assert_eq(issues([timer], "invalid-timer-target").length(), 1)
}

///|
test "deep acyclic chain uses an explicit stack" {
  let units = []
  for i in 0..<4096 {
    units.push(target_unit(i.to_string(), "Before=\{i+1}.target"))
  }
  assert_true(@moonsystemd.check_units(units).is_empty())
}
