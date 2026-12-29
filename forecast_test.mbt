///|
test "merge simultaneous calendar rules once per timer with a global limit" {
  let a = triggered(
    "alpha.timer", "[Timer]\nOnCalendar=hourly\nOnCalendar=daily",
  )
  let b = triggered("b.timer", "[Timer]\nOnCalendar=daily")
  let plan = @moonsystemd.forecast([b, a], "2027-01-01T23:59:59Z", iterations=3)
  assert_eq(plan.events.length(), 3)
  assert_eq(plan.events[0].timer, "alpha.timer")
  assert_eq(plan.events[0].matches, 2)
  assert_eq(plan.events[0].line, 2)
  assert_eq(plan.events[1].timer, "b.timer")
  assert_eq(plan.events[1].utc.iso8601(), "2027-01-02T00:00:00Z")
  assert_eq(plan.events[2].utc.iso8601(), "2027-01-02T01:00:00Z")
  assert_eq(plan.events[2].matches, 1)
  assert_true(plan.render().contains("(2 matches)"))
  assert_true(
    plan == @moonsystemd.forecast([a, b], "2027-01-01T23:59:59Z", iterations=3),
  )
}

///|
test "timer reset removes stale rules and preserves the new origin" {
  let base = triggered(
    "cache@green.timer", "[Timer]\nUnit=load@%i.service\nOnCalendar=broken",
  )
  let file = base.with_dropin(
    "[Timer]\nOnBootSec=\n  OnCalendar=daily",
    source="50.conf",
  )
  let plan = @moonsystemd.forecast([file], "2026-01-01")
  assert_eq(plan.events[0].target, "load@green.service")
  assert_eq(plan.events[0].source, "50.conf")
  assert_eq(plan.events[0].line, 3)
  assert_eq(plan.events[0].column, 3)
  assert_true(plan.non_calendar.is_empty())
}

///|
test "only the surviving invalid calendar raises a source diagnostic" {
  let timer = triggered("a.timer", "[Timer]\nOnCalendar=hourly").with_dropin(
    "[Timer]\n  OnCalendar=25:00",
    source="invalid.conf",
  )
  try {
    ignore(@moonsystemd.forecast([timer], "2027-01-01"))
    fail("invalid calendar accepted")
  } catch {
    @moonsystemd.Invalid(d) => {
      assert_eq(d.source, "invalid.conf")
      assert_eq(d.line, 2)
      assert_eq(d.column, 3)
      assert_true(d.message.contains("OnCalendar="))
    }
    e => fail(e.to_string())
  }
}

///|
test "no simulated boot or clock events" {
  let timer = triggered(
    "a.timer", "[Timer]\nOnBootSec=1min\nOnUnitActiveSec=1h",
  )
  let clock = triggered(
    "b.timer", "[Timer]\nOnClockChange=yes\nOnCalendar=2027-02-29",
  )
  let mixed = triggered(
    "c.timer", "[Timer]\nOnTimezoneChange=yes\nOnCalendar=weekly",
  )
  let plan = @moonsystemd.forecast([clock, mixed, timer], "2027-01-01")
  assert_eq(plan.events[0].timer, "c.timer")
  assert_eq(plan.non_calendar.join(","), "a.timer,b.timer,c.timer")
  let empty = @moonsystemd.forecast([timer], "2027-01-01")
  assert_true(empty.events.is_empty())
  assert_true(empty.render().contains("non-calendar triggers omitted"))
}

///|
test "a finite calendar is removed from the merge at exhaustion" {
  let timer = triggered("a.timer", "[Timer]\nOnCalendar=2027-01-02 12:30:00")
  let plan = @moonsystemd.forecast([timer], "2027-01-01", iterations=5)
  assert_eq(plan.events.length(), 1)
  assert_eq(plan.events[0].target, "a.service")
  assert_true(
    @moonsystemd.forecast([timer], plan.events[0].utc.iso8601()).events.is_empty(),
  )
  assert_true(
    @moonsystemd.forecast([timer], "2027-01-01", iterations=0).events.is_empty(),
  )
}

///|
test "timer forecast validates both bounds and iteration count" {
  for (start, n) in [("bad", 1), ("2027-01-01", -1), ("2027-01-01", 100001)] {
    let rejected = try {
      ignore(@moonsystemd.forecast([], start, iterations=n))
      false
    } catch {
      _ => true
    }
    assert_true(rejected)
  }
}

///|
test "merged calendar events agree with a minute-by-minute scan" {
  let units = []
  for step in 1..<=12 {
    units.push(
      triggered(
        "job-\{step}.timer",
        "[Timer]\nOnCalendar=*:0..59/\{step}\nOnCalendar=*:00",
      ),
    )
  }
  let events = @moonsystemd.forecast(
      units,
      "2026-12-31T23:59:59Z",
      iterations=1000,
    ).events
  let mut seen = 0
  for minute in 0..<360 {
    let names = []
    for step in 1..<=12 {
      if minute % 60 % step == 0 {
        names.push("job-\{step}.timer")
      }
    }
    names.sort_by(String::lexical_compare)
    for name in names {
      if seen == 1000 {
        break
      }
      let event = events[seen]
      assert_eq(event.timer, name)
      assert_eq(event.utc.hour, minute / 60)
      assert_eq(event.utc.minute, minute % 60)
      assert_eq(event.matches, if minute % 60 == 0 { 2 } else { 1 })
      seen += 1
    }
  }
  assert_eq(seen, 1000)
}
