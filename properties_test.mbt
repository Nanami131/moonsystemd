///|
/// Exhaust all 2^9 directed graphs on three labelled units. A tiny Boolean
/// transitive closure acts as an independent oracle for the SCC traversal.
test "every three-unit ordering graph has exactly one real witness per cyclic component" {
  let names = ["a.target", "b.target", "c.target"]
  for bits in 0..<512 {
    let reach = Array::makei(3, _ => Array::make(3, false))
    let units = []
    for i in 0..<3 {
      let before = []
      for j in 0..<3 {
        if (bits & (1 << (i * 3 + j))) != 0 {
          before.push(names[j])
          reach[i][j] = true
        }
      }
      units.push(
        @moonsystemd.parse_unit(
          "[Unit]\nBefore=" + before.join(" "),
          name=names[i],
        ),
      )
    }
    for k in 0..<3 {
      for i in 0..<3 {
        for j in 0..<3 {
          if reach[i][k] && reach[k][j] {
            reach[i][j] = true
          }
        }
      }
    }
    let expected = []
    for i in 0..<3 {
      let mut first = reach[i][i]
      for j in 0..<i {
        if reach[i][j] && reach[j][i] {
          first = false
        }
      }
      if first {
        expected.push(names[i])
      }
    }
    let actual = []
    for item in @moonsystemd.check_units(units) {
      assert_eq(item.rule_id, "ordering-cycle")
      let path = item.related
      assert_true(path.length() >= 2 && path[0] == path[path.length() - 1])
      actual.push(path[0])
      for i in 1..<path.length() {
        let a = path[i - 1][0].to_int() - 97
        let b = path[i][0].to_int() - 97
        assert_true((bits & (1 << (a * 3 + b))) != 0)
      }
    }
    actual.sort()
    assert_true(actual == expected)
  }
}

///|
/// Walk month lengths from the known Thursday 1970-01-01. This reference
/// does not use the library weekday function or its carry logic.
test "all weekday month ends over the complete 1970 through 2199 horizon" {
  let schedule = @moonsystemd.parse_calendar("Mon..Fri *-*~01 18:00:00")
  let mut instant = @moonsystemd.parse_utc("1970-01-01")
  let mut weekday = 3
  for y in 1970..<2200 {
    let feb = if y % 4 == 0 && y != 2100 { 29 } else { 28 }
    let lengths = [31, feb, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    for i, days in lengths {
      let last = (weekday + days - 1) % 7
      if last < 5 {
        guard schedule.next(instant) is Some(found) else {
          fail("missed a weekday close")
        }
        assert_true(
          found.year == y && found.month == i + 1 && found.day == days,
        )
        assert_true(found.hour == 18 && found.minute == 0 && found.second == 0)
        assert_eq(found.weekday(), last + 1)
        instant = found
      }
      weekday = (last + 1) % 7
    }
  }
  assert_true(schedule.next(instant) == None)
}

///|
/// Batch, staged and pre-merged drop-ins must retain exactly the same log.
/// A map-only overlay loses a clear followed by an assignment.
test "drop-in grouping never loses a reset or expands specifiers twice" {
  let base = service("User=old\nExecStart=/old %i")
  let fragments = [
    "ExecStart=", "ExecStart=/new %i", "ExecStart=\nExecStart=/bin/echo %%i", "User=",
    "User=other\nEnvironment=PROFILE=%i", "Environment=\nEnvironment=X=%%n",
  ]
  for first in fragments {
    for second in fragments {
      let a = service(first)
      let b = service(second)
      let batch = @moonsystemd.merge_dropins(base, [a, b]).instantiate("blue")
      let staged = @moonsystemd.merge_dropins(
        @moonsystemd.merge_dropins(base, [a]).instantiate("blue"),
        [b],
      )
      let grouped = @moonsystemd.merge_dropins(base, [
        @moonsystemd.merge_dropins(a, [b]),
      ]).instantiate("blue")
      assert_true(batch.assignments() == grouped.assignments())
      assert_eq(batch.render(), staged.render())
      assert_eq(batch.render(), grouped.render())
    }
  }
}
