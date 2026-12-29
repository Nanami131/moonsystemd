///|
fn triggered(name : String, text : String) -> @moonsystemd.UnitFile raise {
  @moonsystemd.parse_unit(text, name~)
}

///|
test "three activation mechanisms resolve one concrete unit" {
  let units = [
    triggered("import.service", "[Service]\nExecStart=/bin/true"),
    triggered("import.timer", "[Timer]\nOnBootSec=3min"),
    triggered(
      "accept.socket", "[Socket]\nListenStream=8123\nService=import.service",
    ),
    triggered("drop.path", "[Path]\nPathChanged=/srv/drop\nUnit=import.service"),
  ]
  let report = @moonsystemd.audit(units)
  assert_eq(report.errors, 0)
  assert_eq(report.activations.length(), 3)
  assert_eq(report.activations[0].via, "Service")
  assert_eq(report.activations[1].via, "Unit")
  assert_eq(report.activations[2].via, "default")
  for edge in report.activations {
    assert_eq(edge.resolution, "exact")
    assert_true(edge.definition == Some("import.service"))
  }
  assert_true(@moonsystemd.check_units(units).is_empty())
  assert_true(report.sarif().stringify().contains("\"activations\":["))
  assert_eq(report.render(), @moonsystemd.audit(units.rev()).render())
}

///|
test "Accept selects a template, not the single service" {
  let socket = triggered(
    "proxy.socket", "[Socket]\nAccept=yes\nListenStream=8080",
  )
  let one = triggered("proxy.service", "[Service]\nExecStart=/bin/true")
  let missing = issues([socket, one], "orphan-socket")
  assert_eq(missing[0].line, 2)
  assert_eq(missing[0].related[0], "proxy@.service")
  let template = triggered(
    "proxy@.service", "[Service]\nExecStart=/bin/proxy %i",
  )
  assert_true(@moonsystemd.check_units([socket, template]).is_empty())
  let single = socket.with_dropin("[Socket]\nAccept=no")
  assert_true(@moonsystemd.check_units([single, one]).is_empty())
}

///|
test "a custom Socket Service does not override Accept=yes" {
  let socket = triggered("p.socket", "[Socket]\nAccept=yes\nListenStream=80").with_dropin(
    "[Socket]\n  Service=p@.service",
    source="90.conf",
  )
  let error = issues([socket], "invalid-socket-target")[0]
  assert_eq(error.file, "90.conf")
  assert_eq(error.column, 3)
  assert_true(error.message.contains("Accept=yes"))
  assert_true(issues([socket], "orphan-socket").is_empty())
}

///|
test "a datagram cannot dispatch per-connection workers" {
  let socket = triggered("p.socket", "[Socket]\nAccept=yes\nListenDatagram=53")
  assert_eq(issues([socket], "incompatible-accept")[0].line, 3)
  let stream = socket.with_dropin("[Socket]\nListenStream=\nListenStream=53")
  assert_true(issues([stream], "incompatible-accept").is_empty())
}

///|
test "all address directives share resets, unknown keys neither reset nor satisfy" {
  for
    key in [
      "ListenStream", "ListenDatagram", "ListenSequentialPacket", "ListenFIFO", "ListenSpecial",
      "ListenNetlink", "ListenMessageQueue", "ListenUSBFunction",
    ] {
    let unit = triggered("x.socket", "[Socket]\nListenStream=80\nListenTypo=")
    assert_true(issues([unit], "missing-socket-listener").is_empty())
    let reset = unit.with_dropin(
      "[Socket]\n  \{key}=\nListenTypo=/tmp/f",
      source="90.conf",
    )
    let problem = issues([reset], "missing-socket-listener")[0]
    assert_eq(problem.file, "90.conf")
    assert_eq(problem.line, 2)
    assert_eq(problem.column, 3)
  }
}

///|
test "all path watches can reset siblings" {
  let keys = [
    "PathExists", "PathExistsGlob", "PathModified", "PathChanged", "DirectoryNotEmpty",
  ]
  for first in keys {
    for second in keys {
      let base = triggered("w.path", "[Path]\n\{first}=/run/job")
      let reset = base.with_dropin(
        "[Path]\n\{second}=\nPathTypo=/tmp",
        source="10.conf",
      )
      assert_eq(issues([reset], "missing-path-watch")[0].file, "10.conf")
      let restored = reset.with_dropin("[Path]\n\{first}=%t/queue")
      assert_true(issues([restored], "missing-path-watch").is_empty())
      assert_true(issues([restored], "relative-activation-path").is_empty())
    }
  }
}

///|
test "relative watches and FIFO paths point at their assignments" {
  let p = triggered("a.path", "[Path]\nPathChanged=queue\nPathExists=/run/a")
  let s = triggered("b.socket", "[Socket]\nListenFIFO=run/q")
  assert_eq(issues([p, s], "relative-activation-path").length(), 2)
  assert_true(issues([p], "missing-path-watch").is_empty())
}

///|
test "activation target types and invalid references" {
  for
    target in [
      "q.path", "q.invalid", "oops", "/a.service", "a b.service", "a@.service",
    ] {
    let p = triggered("a.path", "[Path]\nPathExists=/a\nUnit=\{target}")
    assert_eq(issues([p], "invalid-path-target")[0].line, 3)
    assert_true(issues([p], "orphan-path").is_empty())
  }
  let s = triggered("b.socket", "[Socket]\nListenStream=80\nService=a.target")
  assert_eq(issues([s], "invalid-socket-target").length(), 1)
  let p = triggered("a.path", "[Path]\nPathExists=/a\nUnit=q.target")
  assert_true(@moonsystemd.check_units([p, target_unit("q", "")]).is_empty())
}

///|
test "path alias, conflicting aliases and exact name precedence" {
  let p = triggered("a.path", "[Path]\nDirectoryNotEmpty=/tmp/test")
  let a = triggered(
    "b.service", "[Service]\nExecStart=/x\n[Install]\nAlias=a.service",
  )
  let b = triggered(
    "c.service", "[Service]\nExecStart=/x\n[Install]\nAlias=a.service",
  )
  assert_eq(@moonsystemd.activations([p, a])[0].resolution, "alias")
  assert_eq(issues([p, a, b], "ambiguous-activation-target").length(), 1)
  let exact = triggered("a.service", "[Service]\nExecStart=/x")
  assert_eq(@moonsystemd.activations([p, a, b, exact])[0].resolution, "exact")
}

///|
test "an empty target shadows its template" {
  let s = triggered(
    "d@dev.socket", "[Socket]\nListenStream=80\nService=x@%i.service",
  )
  let template = triggered("x@.service", "[Service]\nExecStart=/x")
  let empty = triggered("x@dev.service", "")
  let link = @moonsystemd.activations([s, template])[0]
  assert_eq(link.resolution, "template")
  assert_eq(link.target, "x@dev.service")
  assert_true(link.definition == Some("x@.service"))
  assert_eq(issues([s, template, empty], "empty-activation-target").length(), 1)
}

///|
test "later Timer and Path Unit assignments do not redirect an existing trigger" {
  for
    (name, section, key) in [
      ("a.timer", "Timer", "OnBootSec=5min"),
      ("a.path", "Path", "PathExists=/a"),
    ] {
    let file = triggered(name, "[\{section}]\n\{key}\nUnit=b.service").with_dropin(
      "[\{section}]\nUnit=\nUnit=c.service",
      source="20.conf",
    )
    let missing = issues([file], "orphan-" + section.to_lower())[0]
    assert_eq(missing.file, name)
    assert_eq(missing.related[0], "b.service")
    assert_eq(file.origin(section, "Unit").unwrap().line, 3)
    let ignored = issues([file], "ignored-activation-target")
    assert_eq(ignored.length(), 2)
    assert_eq(ignored[1].file, "20.conf")
    assert_eq(ignored[1].line, 3)
  }
}

///|
test "recurring timer will not restart a service left active" {
  let worker = triggered("w.service", "[Service]\nExecStart=/x").with_dropin(
    "[Service]\nRemainAfterExit=yes",
    source="stay.conf",
  )
  for
    value in [
      "OnCalendar=weekly", "OnUnitInactiveSec=5min", "OnUnitActiveSec=10",
    ] {
    let timer = triggered("w.timer", "[Timer]\n\{value}")
    let item = issues([timer, worker], "persistent-timer-service")[0]
    assert_eq(item.file, "stay.conf")
    assert_eq(item.related[0], "w.timer")
  }
  for value in ["OnCalendar=2027-01-01", "OnBootSec=5min", "OnCalendar=bad"] {
    let timer = triggered("w.timer", "[Timer]\n\{value}")
    assert_true(issues([timer, worker], "persistent-timer-service").is_empty())
  }
}

///|
test "a reverse explicit edge closes an implicit activation cycle" {
  let service = triggered("a.service", "[Service]\nExecStart=/x")
  for
    (name, body) in [
      ("a.timer", "[Timer]\nOnBootSec=1"),
      ("a.socket", "[Socket]\nListenStream=80"),
      ("a.path", "[Path]\nPathChanged=/in"),
    ] {
    let trigger = triggered(name, body).with_dropin(
      "[Unit]\nAfter=a.service",
      source="10-order.conf",
    )
    let cycle = issues([service, trigger], "ordering-cycle")[0]
    assert_eq(cycle.file, "10-order.conf")
    assert_eq(cycle.line, 2)
    assert_eq(cycle.related.length(), 3)
    assert_true(cycle.message.contains("implicit"))
    assert_eq(@moonsystemd.ordering_edges([service, trigger]).length(), 1)
  }
}

///|
test "dependency resets retain order and conflict edges" {
  let a = target_unit("a", "After=b.target\nRequires=b.target").with_dropin(
    "[Unit]\nAfter=\nRequires=\nWants=",
    source="20.conf",
  )
  let b = target_unit("b", "After=a.target\nConflicts=a.target")
  assert_eq(issues([a, b], "ordering-cycle").length(), 1)
  assert_eq(issues([a, b], "requires-conflicts").length(), 1)
  assert_eq(issues([a, b], "ineffective-dependency-reset").length(), 2)
  assert_eq(a.origin("Unit", "After").unwrap().source, "a.target")
  assert_eq(a.get("Unit", "After").unwrap(), "b.target")
}

///|
test "port validation respects prefixes, endpoint types and numeric bounds" {
  for
    address in [
      "1", "65535", "127.0.0.1:123", "[::1]:65535", "@ipc", "/run/ipc:0", "%t/sock",
      "vsock:3:80000", "010", "0x50", "+80",
    ] {
    let socket = triggered("a.socket", "[Socket]\nListenStream=\{address}")
    assert_true(issues([socket], "invalid-listen-port").is_empty())
  }
  for
    address in [
      "0",
      "65536",
      "-1",
      "08",
      "0x10000",
      "bad",
      "[::1]:0",
      "127.0.0.1:65536",
      "9".repeat(1000),
    ] {
    let socket = triggered("a.socket", "[Socket]\nListenDatagram=\{address}")
    assert_eq(issues([socket], "invalid-listen-port")[0].line, 2)
  }
}

///|
test "a Unix sequential socket can accept connections" {
  let unix_socket = triggered(
    "a.socket", "[Socket]\nListenSequentialPacket=/run/test\nAccept=yes",
  )
  assert_true(issues([unix_socket], "invalid-sequential-packet").is_empty())
  let internet = unix_socket.with_dropin(
    "[Socket]\nListenSequentialPacket=1234\nMaxConnections=0",
  )
  assert_eq(issues([internet], "invalid-sequential-packet").length(), 1)
  assert_eq(issues([internet], "zero-max-connections").length(), 1)
}

///|
test "empty socket Service is invalid even if a same-name service exists" {
  let socket = triggered("a.socket", "[Socket]\nListenStream=80\nService=")
  let svc = triggered("a.service", "[Service]\nExecStart=/a")
  assert_eq(issues([socket, svc], "invalid-socket-target")[0].line, 3)
}

///|
test "origin retains unexpanded references even after ineffective assignments" {
  let unit = triggered(
    "a@.timer", "[Unit]\nAfter=db@%i.service\nAfter=\n[Timer]\nUnit=svc@%i.service\nUnit=other.service",
  ).instantiate("blue")
  assert_eq(unit.origin("Unit", "After").unwrap().value, "db@%i.service")
  assert_eq(unit.origin("Timer", "Unit").unwrap().value, "svc@%i.service")
  assert_eq(@moonsystemd.activations([unit])[0].target, "svc@blue.service")
}

///|
test "a target that depends on the hostname remains unresolved offline" {
  let timer = triggered(
    "x.timer", "[Timer]\nOnCalendar=daily\nUnit=sync@%H.service",
  )
  let report = @moonsystemd.audit([timer])
  assert_eq(report.errors, 0)
  assert_eq(report.findings[0].rule_id, "unresolved-activation-target")
  assert_eq(report.findings[0].line, 3)
  assert_eq(report.activations[0].resolution, "unresolved")
}
