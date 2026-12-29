///|
fn Command::finish(
  self : Command,
  files : Array[Input],
) -> String raise @sd.ParseError {
  self.evaluate(files).text
}

///|
test "CLI ordered drop-ins can be grouped or repeated" {
  let cmd = prepare([
    "parse", "--dropin", "20.conf", "10.conf", "--json", "a.service", "--dropin=30.conf",
  ])
  assert_eq(cmd.paths().join(","), "a.service,20.conf,10.conf,30.conf")
}

///|
test "CLI parse merges and then instantiates the template" {
  let cmd = prepare([
    "parse", "--instance", "db", "--dropin", "10.conf", "--json", "foo@.service",
  ])
  let result = cmd.finish([
    { path: "foo@.service", text: "[Service]\nExecStart=/old", },
    { path: "10.conf", text: "[Service]\nExecStart=\nExecStart=/bin/%i %%i", },
  ])
  assert_eq(
    result,
    (
      #|{"name":"foo@db.service","sections":{"Service":{"ExecStart":["/bin/db %i"]}}}
    ),
  )
}

///|
test "CLI calendar accepts flags around a quoted expression" {
  let cmd = prepare([
    "calendar", "--iterations=2", "Mon..Fri 12:00", "--json", "--from", "2026-12-25T12:00:00Z",
  ])
  assert_eq(
    cmd.finish([]),
    (
      #|{"normalized":"Mon..Fri *-*-* 12:00:00","next_utc":["2026-12-28T12:00:00Z","2026-12-29T12:00:00Z"]}
    ),
  )
}

///|
test "CLI invalid date schedule and invalid grammar are distinct" {
  let cmd = prepare(["calendar", "--json", "2027-02-29"])
  assert_true(cmd.finish([]).contains("\"next_utc\":[]"))
  let invalid = try {
    ignore(prepare(["calendar", "--json", "2027-13-29"]))
    false
  } catch {
    _ => true
  }
  assert_true(invalid)
}

///|
test "CLI rejects missing arguments and unknown options" {
  for
    args in [
      ["parse"],
      ["parse", "--dropin"],
      ["timespan", "--typo", "3h"],
      ["calendar", "--iterations", "-1", "weekly"],
      ["calendar", "--from"],
      ["unknown"],
    ] {
    let failed = try {
      ignore(prepare(args))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}

///|
test "directory audit sorts overrides by their names" {
  let cmd = prepare(["audit", "--format", "text", "units"])
  let result = cmd.finish([
    { path: "units/web.service", text: "[Service]\nExecStart=/bin/original", },
    {
      path: "units/web.service.d/20-replace.conf",
      text: "[Service]\nExecStart=\nExecStart=/bin/new",
    },
    {
      path: "units/web.service.d/10-extra.conf",
      text: "[Service]\nExecStart=/bin/extra",
    },
  ])
  assert_false(result.contains("multiple-exec-start"))
  assert_true(result.contains("1 units, 0 errors"))
}

///|
test "template and instance overrides apply once in specificity order" {
  let cmd = prepare(["audit", "jobs"])
  let result = cmd.finish([
    { path: "jobs/worker@foo.service", text: "[Service]\nExecStart=/worker", },
    {
      path: "jobs/worker@.service.d/10.conf",
      text: "[Service]\nExecStart=/extra",
    },
    {
      path: "jobs/worker@foo.service.d/10.conf",
      text: "[Service]\nUser=worker",
    },
    { path: "jobs/service.d/50.conf", text: "[Service]\nNoNewPrivileges=yes", },
  ])
  assert_false(result.contains("multiple-exec-start"))
  assert_false(result.contains("root-user"))
  assert_false(result.contains("no-new-privileges"))
}

///|
test "audit includes syntax errors while retaining good units" {
  let cmd = prepare(["audit", "--format=sarif", "demo"])
  let sarif = cmd.finish([
    { path: "demo/a.service", text: "[Service]\nExecStart=/a", },
    { path: "demo/b.timer", text: "[Timer\nOnCalendar=weekly", },
  ])
  assert_true(sarif.contains("unit-syntax") && sarif.contains("root-user"))
  assert_true(sarif.contains("demo/b.timer"))
}

///|
test "directory discovery skips unrelated subdirectories and hidden files" {
  let queue = []
  queue_files(queue, Inspect("units/"), [
    "a.target", "demo.timer", "a.target.wants", ".x.service", "a.target.d", "extra.txt",
  ])
  assert_eq(queue.length(), 3)
  assert_true(queue.pop() is Some(Read("units/a.target")))
  assert_true(queue.pop() is Some(Dropins("units/a.target.d")))
  assert_true(queue.pop() is Some(Read("units/demo.timer")))
}

///|
test "late short filename supersedes early long filename in a directory" {
  let output = prepare(["audit", "units"]).finish([
    { path: "units/run.service", text: "[Service]\nExecStart=/old", },
    {
      path: "units/run.service.d/10-long-description.conf",
      text: "[Service]\nUser=root\nExecStart=/second",
    },
    {
      path: "units/run.service.d/90.conf",
      text: "[Service]\nUser=app\nExecStart=\nExecStart=/new",
    },
  ])
  assert_false(output.contains("root-user"))
  assert_false(output.contains("multiple-exec-start"))
}

///|
test "drop-in ordering follows UTF-8 scalar order, including supplementary characters" {
  let names = ["😀.conf", "90.conf", "10-long.conf", "\uE000.conf", "9.conf"]
  names.sort_by(@sd.compare_filenames)
  assert_true(
    names == ["10-long.conf", "9.conf", "90.conf", "\uE000.conf", "😀.conf"],
  )
}

///|
test "audit exit threshold is independent of rendering" {
  let warning : Array[Input] = [
    { path: "a.path", text: "[Path]\nPathExists=/a", },
  ]
  let error : Array[Input] = [{ path: "a.path", text: "[Path\n", }]
  for format in ["text", "json", "sarif"] {
    let cmd = prepare(["audit", "--format", format, "a.path"])
    assert_false(cmd.evaluate(error).rejected)
    let strict = prepare([
      "audit", "--format", format, "--fail-on=error", "a.path",
    ])
    assert_eq(cmd.finish(error), strict.finish(error))
    assert_true(strict.evaluate(error).rejected)
    assert_false(strict.evaluate(warning).rejected)
    let warnings = prepare([
      "audit", "a.path", "--format", format, "--fail-on", "warning",
    ])
    assert_true(warnings.evaluate(warning).rejected)
    assert_true(warnings.evaluate(error).rejected)
    assert_false(warnings.evaluate([]).rejected)
  }
}

///|
test "diff checks each directory separately, even for identical inputs" {
  let cmd = prepare([
    "diff", "--format=json", "--fail-on=regression", "old", "new",
  ])
  assert_true(cmd.previous() is [Inspect("old")])
  assert_true(cmd.jobs() is [Inspect("new")])
  let old : Array[Input] = [
    { path: "old/demo.service", text: "[Service]\nExecStart=/x\nUser=app", },
  ]
  let new : Array[Input] = [
    { path: "new/demo.service", text: old[0].text, },
    { path: "new/demo.service.d/10.conf", text: "[Service]\nUser=", },
  ]
  assert_false(cmd.evaluate(old, previous=old).rejected)
  let output = cmd.evaluate(new, previous=old)
  assert_true(output.rejected)
  assert_true(output.text.contains("root-user"))
  assert_true(output.text.contains("new/demo.service.d/10.conf"))
  assert_false(cmd.evaluate(old, previous=new).rejected)
  let changes = prepare(["diff", "--fail-on", "change", "new", "old"])
  assert_true(changes.evaluate(old, previous=new).rejected)
  assert_false(changes.evaluate(old, previous=old).rejected)
}

///|
test "diff stops on invalid input rather than reporting a deletion" {
  let cmd = prepare(["diff", "a", "b"])
  let invalid : Array[Input] = [{ path: "b/y.socket", text: "[Socket\n", }]
  for (previous, files) in [([], invalid), (invalid, [])] {
    try {
      ignore(cmd.evaluate(files, previous~))
      fail("expected parse failure")
    } catch {
      @sd.Invalid(d) => assert_eq(d.source, "b/y.socket")
      e => fail(e.to_string())
    }
  }
}

///|
test "audit and diff reject unknown thresholds and wrong arity" {
  for
    args in [
      ["diff", "old"],
      ["diff", "x", "y", "z"],
      ["diff", "--fail-on=error", "x", "y"],
      ["diff", "--format=sarif", "x", "y"],
      ["audit", "--fail-on=change", "x"],
      ["audit", "--fail-on", "x", "--fail-on=typo"],
    ] {
    let invalid = try {
      ignore(prepare(args))
      false
    } catch {
      _ => true
    }
    assert_true(invalid)
  }
}

///|
test "a shadowed syntax error never displaces the winning drop-in" {
  let files : Array[Input] = [
    { path: "units/a-b@prod.service", text: "[Service]\nExecStart=/a", },
    { path: "units/service.d/10.conf", text: "[Service\n", },
    { path: "units/a-.service.d/10.conf", text: "[Service]\nExecStart=/b", },
    { path: "units/a-b@.service.d/10.conf", text: "[Service]\nExecStart=/c", },
    { path: "units/a-b@prod.service.d/10.conf", text: "[Service]\nUser=app", },
    { path: "units/service.d/90.conf", text: "[Service]\nUser=other", },
  ]
  let { units, diagnostics, .. } = @sd.resolve_units(files)
  assert_true(diagnostics.is_empty())
  assert_eq(units.length(), 1)
  assert_eq(units[0].values("Service", "ExecStart").join(","), "/a")
  assert_eq(units[0].get("Service", "User").unwrap(), "other")
  let { units: again, diagnostics: errors, .. } = @sd.resolve_units(files.rev())
  assert_true(errors.is_empty())
  assert_eq(again[0].render(), units[0].render())
}

///|
test "selected invalid layers are reported once and never fall back to lower priority" {
  let files : Array[Input] = [
    { path: "a.service", text: "[Service]\nExecStart=/a", },
    { path: "b.service", text: "[Service]\nExecStart=/b", },
    { path: "c.target", text: "[Unit]", },
    { path: "service.d/10.conf", text: "[Service\n", },
  ]
  let { units, diagnostics, .. } = @sd.resolve_units(files)
  assert_eq(diagnostics.length(), 1)
  assert_eq(diagnostics[0].source, "service.d/10.conf")
  assert_eq(units.length(), 1)
  assert_eq(units[0].name, "c.target")
}

///|
test "an empty unit is not resurrected by a type-wide drop-in" {
  let { units, diagnostics: _, .. } = @sd.resolve_units([
    { path: "a.service", text: "", },
    { path: "service.d/10.conf", text: "[Service]\nExecStart=/a", },
  ])
  assert_true(@sd.audit(units).exposure_score is None)
}
