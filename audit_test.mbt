///|
fn hardened_service() -> @moonsystemd.UnitFile raise {
  service(
    (
      #|ExecStart=/usr/bin/worker
      #|User=worker
      #|NoNewPrivileges=yes
      #|CapabilityBoundingSet=
      #|ProtectSystem=strict
      #|ProtectHome=yes
      #|PrivateTmp=yes
      #|PrivateDevices=yes
      #|ProtectKernelTunables=yes
      #|ProtectKernelModules=yes
      #|ProtectControlGroups=yes
      #|ProtectKernelLogs=yes
      #|RestrictSUIDSGID=yes
      #|LockPersonality=yes
      #|MemoryDenyWriteExecute=yes
      #|RestrictRealtime=yes
      #|RestrictNamespaces=yes
      #|PrivateNetwork=yes
      #|RestrictAddressFamilies=AF_UNIX
      #|SystemCallFilter=@system-service
      #|SystemCallArchitectures=native
    ),
  )
}

///|
test "unrestricted service reaches ten before modifiers" {
  let raw = service("ExecStart=/bin/run")
  let exposure = @moonsystemd.assess_security(raw)
  assert_eq(exposure.exposure_score, 10.0)
  let sum = exposure.factors.fold(init=0, fn(n, f) { n + f.tenths })
  assert_eq(sum, 100)
  let report = @moonsystemd.audit([raw])
  assert_true(report.findings.any(fn(f) { f.rule_id == "root-user" }))
  assert_true(report.findings.any(fn(f) { f.rule_id == "no-new-privileges" }))
}

///|
test "complete explicit controls remove the baseline exposure" {
  let hardened = hardened_service()
  let report = @moonsystemd.audit([hardened])
  assert_true(report.exposure_score == Some(0.0))
  assert_true(report.units[0].factors.is_empty())
  assert_true(report.findings.is_empty())
}

///|
test "root spelling and numeric UID are both privileged" {
  for user in ["root", "0", "000"] {
    let report = @moonsystemd.audit([
      service("User=\{user}\nExecStart=/bin/run"),
    ])
    assert_true(
      report.findings.any(fn(f) { f.rule_id == "root-user" && f.line == 2 }),
    )
  }
}

///|
test "dynamic user changes identity and implied controls" {
  let report = @moonsystemd.audit([
    service("DynamicUser=yes\nExecStart=/bin/run"),
  ])
  assert_false(
    report.findings.any(fn(f) {
      f.rule_id == "root-user" || f.rule_id == "no-new-privileges"
    }),
  )
  assert_true(report.units[0].exposure_score.unwrap_or(10.0) < 6.0)
}

///|
test "boolean off values do not improve the score" {
  let file = service(
    "ExecStart=/bin/run\nNoNewPrivileges=no\nPrivateTmp=off\nProtectHome=false\nPrivateDevices=0",
  )
  assert_eq(@moonsystemd.assess_security(file).exposure_score, 10.0)
}

///|
test "explicit empty capability list is safer than a broad list" {
  let base = hardened_service()
  let allowed = base.with_dropin(
    "[Service]\nCapabilityBoundingSet=CAP_NET_BIND_SERVICE",
  )
  let broad = allowed.with_dropin(
    "[Service]\nCapabilityBoundingSet=CAP_SYS_ADMIN",
  )
  assert_true(
    @moonsystemd.assess_security(allowed).exposure_score <
    @moonsystemd.assess_security(broad).exposure_score,
  )
  assert_eq(
    @moonsystemd.assess_security(
      broad.with_dropin("[Service]\nCapabilityBoundingSet="),
    ).exposure_score,
    0.0,
  )
}

///|
test "inverting capabilities leaves unmentioned ones available" {
  let service = hardened_service().with_dropin(
    "[Service]\nCapabilityBoundingSet=~CAP_SYS_ADMIN",
  )
  assert_eq(@moonsystemd.assess_security(service).exposure_score, 0.9)
}

///|
test "root write exception is reported at the effective override location" {
  let service = hardened_service().with_dropin(
    "[Service]\nReadWritePaths=/srv/data -/ \"/opt/apps\"",
    source="foo.service.d/90.conf",
  )
  let report = @moonsystemd.audit([service])
  assert_eq(report.errors, 1)
  assert_eq(report.findings[0].file, "foo.service.d/90.conf")
  assert_eq(report.findings[0].line, 2)
  assert_eq(report.findings[0].rule_id, "writable-root")
  assert_true(report.exposure_score == Some(1.5))
}

///|
test "write to a subtree is distinct from write to root" {
  let file = hardened_service().with_dropin(
    "[Service]\nReadWritePaths=/var/lib/demo",
  )
  assert_true(@moonsystemd.audit([file]).findings.is_empty())
}

///|
test "reset removes a broad write exception" {
  let file = hardened_service().with_dropin(
    "[Service]\nReadWritePaths=/\nReadWritePaths=\nReadWritePaths=/run/x",
  )
  assert_eq(@moonsystemd.assess_security(file).exposure_score, 0.0)
}

///|
test "privileged command prefix is visible even in a hardened service" {
  let service = hardened_service().with_dropin(
    "[Service]\nExecStartPre=-+/usr/bin/setup",
  )
  let report = @moonsystemd.audit([service])
  assert_true(report.findings.any(fn(f) { f.rule_id == "privileged-command" }))
  assert_true(report.exposure_score == Some(1.2))
}

///|
test "ambient capabilities add explicit risk without exceeding the cap" {
  let base = service(
    "ExecStart=/bin/run\nAmbientCapabilities=CAP_SYS_ADMIN\nReadWritePaths=/",
  )
  let report = @moonsystemd.audit([base])
  assert_true(
    report.findings.any(fn(f) { f.rule_id == "ambient-capabilities" }),
  )
  assert_true(report.exposure_score == Some(10.0))
}

///|
test "manager action without a process has no ExecStart requirement" {
  let action = @moonsystemd.parse_unit(
    "[Unit]\nSuccessAction=poweroff-force",
    name="shutdown.service",
  )
  let report = @moonsystemd.audit([action])
  assert_true(report.findings.is_empty())
  assert_true(report.exposure_score == None)
}

///|
test "audit orders units and reports the worst service score" {
  let weak = @moonsystemd.parse_unit(
    "[Service]\nExecStart=/bin/weak",
    name="a.service",
  )
  let hard = hardened_service()
  let report = @moonsystemd.audit([hard, weak])
  assert_eq(report.units[0].name, "a.service")
  assert_true(report.exposure_score == Some(10.0))
  assert_eq(report.render(), @moonsystemd.audit([weak, hard]).render())
}

///|
test "batch syntax failures retain paths and positions" {
  let d : @moonsystemd.Diagnostic = {
    source: "bad.service",
    line: 7,
    column: 4,
    message: "missing equals",
  }
  let report = @moonsystemd.audit([hardened_service()], diagnostics=[d])
  assert_eq(report.errors, 1)
  assert_eq(report.findings[0].column, 4)
  assert_true(report.render().contains("bad.service:7:4: error [unit-syntax]"))
}

///|
test "SARIF results include rule references, messages and physical regions" {
  let report = @moonsystemd.audit([
    service("ExecStart=/bin/a\nExecStart=/bin/b"),
  ])
  guard report.sarif() is Object(doc) && doc["runs"] is Array([Object(run)]) else {
    fail("missing run")
  }
  assert_true(doc["version"] == Json::string("2.1.0"))
  guard run["tool"] is Object(tool) &&
    tool["driver"] is Object(driver) &&
    driver["rules"] is Array(rules) &&
    run["results"] is Array(results) else {
    fail("missing driver or results")
  }
  assert_true(driver["name"] == Json::string("moonsystemd"))
  assert_eq(results.length(), report.findings.length())
  for result in results {
    guard result is Object(fields) &&
      fields["ruleIndex"] is Number(index, ..) &&
      rules[index.to_int()] is Object(rule) else {
      fail("invalid rule reference")
    }
    assert_true(rule["id"] == fields["ruleId"])
    guard fields["message"] is Object(message) &&
      message["text"] is String(text) else {
      fail("missing message")
    }
    assert_false(text.is_empty())
    guard fields["locations"] is Array([Object(loc)]) &&
      loc["physicalLocation"] is Object(physical) &&
      physical["region"] is Object(region) else {
      fail("missing location")
    }
    assert_true(region.contains("startLine") && region.contains("startColumn"))
    guard fields["level"] is String(level) else { fail("missing level") }
    assert_true(["warning", "error", "note"].contains(level))
  }
}

///|
test "SARIF paths are UTF-8 percent-encoded without losing slashes" {
  let file = @moonsystemd.parse_unit(
    "[Service]\nExecStart=/bin/a",
    name="demo.service",
    source="/path a/é #.service",
  )
  let output = @moonsystemd.audit([file]).sarif().stringify()
  assert_true(output.contains("file:///path%20a/%C3%A9%20%23.service"))
}

///|
test "empty reports remain valid SARIF runs" {
  let report = @moonsystemd.audit([])
  guard report.sarif() is Object(doc) && doc["runs"] is Array([Object(run)]) else {
    fail("missing run")
  }
  assert_true(run["results"] is Array([]))
}

///|
test "an empty unit mask cannot expose a running service" {
  let report = @moonsystemd.audit([
    @moonsystemd.parse_unit("", name="x.service"),
  ])
  assert_true(report.exposure_score == None)
  assert_true(report.units[0].exposure_score == None)
  assert_true(report.findings.is_empty())
}

///|
test "a reset of User= restores the implicit root identity" {
  let file = hardened_service().with_dropin(
    "[Service]\nUser=",
    source="90-root.conf",
  )
  let report = @moonsystemd.audit([file])
  assert_eq(report.findings.length(), 1)
  assert_eq(report.findings[0].file, "90-root.conf")
  assert_eq(report.findings[0].rule_id, "root-user")
  assert_true(report.exposure_score == Some(1.8))
}

///|
test "network denials and explicit allow exceptions change residual exposure" {
  let base = hardened_service().with_dropin("[Service]\nPrivateNetwork=no")
  assert_eq(@moonsystemd.assess_security(base).exposure_score, 0.4)
  let denied = base.with_dropin("[Service]\nIPAddressDeny=0.0.0.0/0 ::/0")
  assert_eq(@moonsystemd.assess_security(denied).exposure_score, 0.0)
  let exception = denied.with_dropin("[Service]\nIPAddressAllow=localhost")
  assert_eq(@moonsystemd.assess_security(exception).exposure_score, 0.1)
  let open = exception.with_dropin("[Service]\nIPAddressAllow=any")
  assert_eq(@moonsystemd.assess_security(open).exposure_score, 0.4)
}

///|
test "syscall deny list covers less than a system service allow list" {
  let unit = hardened_service().with_dropin(
    "[Service]\nSystemCallFilter=\nSystemCallFilter=~@mount",
  )
  assert_eq(@moonsystemd.assess_security(unit).exposure_score, 0.2)
  let permissive = unit.with_dropin("[Service]\nSystemCallFilter=")
  assert_eq(@moonsystemd.assess_security(permissive).exposure_score, 0.3)
}

///|
test "SARIF preserves Windows drive letters and encodes reserved characters" {
  let file = @moonsystemd.parse_unit(
    "[Service]\nExecStart=/bin/run",
    name="demo.service",
    source="C:\\my units\\test#1.service",
  )
  let output = @moonsystemd.audit([file]).sarif().stringify()
  assert_true(output.contains("file:///C:/my%20units/test%231.service"))
}

///|
test "cross-file execution errors carry both command locations into SARIF" {
  let base = @moonsystemd.parse_unit(
    "[Service]\n  ExecStart=/x",
    name="old path/app.service",
  )
  let bad = base.with_dropin("[Service]\nExecStart=/y", source="new/20.conf")
  let report = @moonsystemd.audit([bad])
  let error = report.findings.filter(fn(f) {
      f.rule_id == "multiple-exec-start"
    })[0]
  assert_eq(error.file, "new/20.conf")
  assert_eq(error.evidence[0].source, "old path/app.service")
  assert_eq(error.evidence[0].line, 2)
  assert_eq(error.evidence[0].column, 3)
  let sarif = report.sarif().stringify()
  assert_true(sarif.contains("\"relatedLocations\":[{\"id\":1"))
  assert_true(sarif.contains("old%20path/app.service"))
  assert_true(sarif.contains("First effective ExecStart="))
}

///|
test "the other side of a conflict references the winning drop-in" {
  let a = target_unit("a", "Requires=b.target")
  let b = target_unit("b", "").with_dropin(
    "[Unit]\nConflicts=a.target",
    source="drop/90.conf",
  )
  let f = issues([a, b], "requires-conflicts")[0]
  assert_eq(f.file, "a.target")
  assert_eq(f.evidence[0].source, "drop/90.conf")
}

///|
test "ordering evidence follows the actual witness, excluding the primary edge" {
  let a = target_unit("a", "After=c.target")
  let b = target_unit("b", "After=a.target")
  let c = target_unit("c", "After=b.target")
  let f = issues([a, b, c], "ordering-cycle")[0]
  assert_eq(f.evidence.length(), 2)
  assert_eq(f.evidence[0].source, "b.target")
  assert_eq(f.evidence[1].source, "c.target")
  assert_eq(f.evidence[1].line, 2)
  assert_true(f.evidence[0].message.contains("a.target before b.target"))
}

///|
test "a repeated trigger points back to the firing condition, not the service" {
  let timer = triggered("tick.timer", "[Timer]\nOnBootSec=2s").with_dropin(
    "[Timer]\nOnCalendar=hourly",
    source="time.conf",
  )
  let worker = triggered(
    "tick.service", "[Service]\nExecStart=/x\nRemainAfterExit=yes",
  )
  let f = issues([timer, worker], "persistent-timer-service")[0]
  assert_eq(f.file, "tick.service")
  assert_eq(f.evidence[0].source, "time.conf")
  assert_eq(f.evidence[0].line, 2)
  let bad = timer.with_dropin(
    "[Timer]\nOnUnitInactiveSec=\nOnUnitActiveSec=bad",
  )
  assert_true(issues([bad, worker], "persistent-timer-service").is_empty())
}

///|
test "SARIF preserves literal backslashes in escaped Unix unit names" {
  let file = @moonsystemd.parse_unit(
    "[Service]\nExecStart=/x",
    name="/units/a\\x2db.service",
  )
  let sarif = @moonsystemd.audit([file]).sarif().stringify()
  assert_true(sarif.contains("file:///units/a%5Cx2db.service"))
}
