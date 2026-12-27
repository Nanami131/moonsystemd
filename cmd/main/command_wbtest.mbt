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
