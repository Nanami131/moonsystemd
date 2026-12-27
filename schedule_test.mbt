///|
fn sequence(
  expression : String,
  start : String,
  expected : Array[String],
  count~ : Int32 = -1,
) -> Unit raise {
  let cal = @moonsystemd.parse_calendar(expression)
  let iterations = if count < 0 { expected.length() } else { count }
  let times = cal.next_utc(start, iterations~)
  assert_eq(times.join(","), expected.join(","))
  let mut bound = @moonsystemd.parse_utc(start)
  for s in times {
    let next = @moonsystemd.parse_utc(s)
    assert_true(next > bound)
    assert_true(cal.next(bound) == Some(next))
    bound = next
  }
}

///|
test "strictly after the base at midnight" {
  sequence("daily", "2024-02-28T00:00:00Z", [
    "2024-02-29T00:00:00Z", "2024-03-01T00:00:00Z",
  ])
}

///|
test "hour rolls over at year end" {
  sequence("hourly", "2026-12-31T23:59:59.999999Z", [
    "2027-01-01T00:00:00Z", "2027-01-01T01:00:00Z",
  ])
}

///|
test "weekly anchors on Monday even from Sunday" {
  sequence("weekly", "2026-12-27T23:59:59Z", [
    "2026-12-28T00:00:00Z", "2027-01-04T00:00:00Z",
  ])
}

///|
test "quarterly skips across year boundary" {
  sequence("quarterly", "2026-09-30T18:00:00Z", [
    "2026-10-01T00:00:00Z", "2027-01-01T00:00:00Z", "2027-04-01T00:00:00Z",
  ])
}

///|
test "Friday the thirteenth requires both predicates" {
  sequence("Fri *-*-13 00:00:00", "2026-12-31T23:59:59Z", [
    "2027-08-13T00:00:00Z", "2028-10-13T00:00:00Z", "2029-04-13T00:00:00Z", "2029-07-13T00:00:00Z",
    "2030-09-13T00:00:00Z",
  ])
}

///|
test "weekday month ends exclude weekend closes instead of moving them" {
  sequence("Mon..Fri *-*~01 18:00:00", "2026-12-31T23:59:59Z", [
    "2027-03-31T18:00:00Z", "2027-04-30T18:00:00Z", "2027-05-31T18:00:00Z", "2027-06-30T18:00:00Z",
    "2027-08-31T18:00:00Z",
  ])
}

///|
test "last day responds to leap years and short months" {
  sequence("*-*~01 18:00", "2024-02-28T23:59:59Z", [
    "2024-02-29T18:00:00Z", "2024-03-31T18:00:00Z", "2024-04-30T18:00:00Z",
  ])
}

///|
test "last Friday uses a seven-day reverse window" {
  sequence("Fri *-*~01..07 18:00", "2026-12-01", [
    "2026-12-25T18:00:00Z", "2027-01-29T18:00:00Z", "2027-02-26T18:00:00Z",
  ])
}

///|
test "end-relative step wraps at each new month" {
  sequence("*-*~7/2", "2026-12-01", [
    "2026-12-25T00:00:00Z", "2026-12-27T00:00:00Z", "2026-12-29T00:00:00Z", "2026-12-31T00:00:00Z",
    "2027-01-25T00:00:00Z",
  ])
}

///|
test "end-relative bounded steps align before reversing" {
  sequence("*-*~1..7/4", "2026-12-01", [
    "2026-12-27T00:00:00Z", "2026-12-31T00:00:00Z", "2027-01-27T00:00:00Z",
  ])
}

///|
test "day 31 skips missing dates" {
  sequence("*-*-31", "2024-02-28T23:59:59Z", [
    "2024-03-31T00:00:00Z", "2024-05-31T00:00:00Z", "2024-07-31T00:00:00Z",
  ])
}

///|
test "2100 is not leap, 2000 is" {
  sequence("*-02-29", "1999-01-01", ["2000-02-29T00:00:00Z"])
  sequence("*-02-29", "2096-03-01", ["2104-02-29T00:00:00Z"])
}

///|
test "distant weekday leap-day intersections" {
  sequence("Mon *-02-29", "2027-01-01", [
    "2044-02-29T00:00:00Z", "2072-02-29T00:00:00Z", "2112-02-29T00:00:00Z",
  ])
}

///|
test "impossible exact dates yield no result" {
  sequence("2027-02-29", "2026-01-01", [], count=5)
  sequence("2026-04-31", "2026-01-01", [], count=5)
}

///|
test "impossible recurring dates terminate" {
  sequence("*-02-30 23:00", "1970-01-01", [], count=100)
}

///|
test "an explicit date does not repeat" {
  sequence("2027-02-28 23:15", "2026-01-01", ["2027-02-28T23:15:00Z"], count=3)
  sequence("2027-02-28 23:15", "2027-02-28T23:15:00Z", [], count=2)
}

///|
test "year step anchored to the first term" {
  sequence("2020/3-01-01", "2025-12-31", [
    "2026-01-01T00:00:00Z", "2029-01-01T00:00:00Z",
  ])
}

///|
test "search horizon stops at the systemd 245 limit" {
  sequence("*:*:*", "2199-12-31T23:59:58Z", ["2199-12-31T23:59:59Z"], count=3)
}

///|
test "hour list and minute step carry in local fields" {
  sequence("08,17:05/20", "2026-10-04T08:25:00Z", [
    "2026-10-04T08:45:00Z", "2026-10-04T17:05:00Z", "2026-10-04T17:25:00Z",
  ])
}

///|
test "overlapping terms do not emit duplicates" {
  sequence("*:0/15,15/15,30", "2026-01-01T00:00:00Z", [
    "2026-01-01T00:15:00Z", "2026-01-01T00:30:00Z", "2026-01-01T00:45:00Z", "2026-01-01T01:00:00Z",
  ])
}

///|
test "retain upper bound behind v245 wildcard display" {
  sequence("0:0:0..2", "2026-12-01", [
    "2026-12-01T00:00:01Z", "2026-12-01T00:00:02Z", "2026-12-02T00:00:00Z",
  ])
}

///|
test "sub-second progression carries across minutes" {
  sequence("*:*:0/0.5", "2026-01-01T23:59:59Z", [
    "2026-01-01T23:59:59.500000Z", "2026-01-02T00:00:00Z", "2026-01-02T00:00:00.500000Z",
  ])
}

///|
test "microsecond step computes next directly" {
  sequence("*:*:0/0.000001", "2027-01-01T00:00:59.999998Z", [
    "2027-01-01T00:00:59.999999Z", "2027-01-01T00:01:00Z",
  ])
}

///|
test "wildcard second means whole seconds" {
  sequence("*:*:*", "2026-01-01T00:00:00.5Z", [
    "2026-01-01T00:00:01Z", "2026-01-01T00:00:02Z",
  ])
}

///|
test "epoch is a single event" {
  sequence("@1710000000", "2024-03-01", ["2024-03-09T16:00:00Z"], count=2)
}

///|
test "zero iterations and excessive counts" {
  sequence("daily", "2026-10-10", [], count=0)
  let daily = @moonsystemd.parse_calendar("daily")
  let failed = try {
    ignore(daily.next_utc("2026-10-10", iterations=100001))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "v245 open minute step carries the overshoot before rechecking" {
  sequence("*:0/7", "2026-12-27T23:59:59Z", [
    "2026-12-28T00:07:00Z", "2026-12-28T00:14:00Z",
  ])
  sequence("*:0..59/7", "2026-12-27T23:59:59Z", [
    "2026-12-28T00:00:00Z", "2026-12-28T00:07:00Z",
  ])
}

///|
test "open hour and month steps can skip their initial anchor" {
  sequence("0/5:00", "2026-12-27T23:59:59Z", [
    "2026-12-28T05:00:00Z", "2026-12-28T10:00:00Z",
  ])
  sequence("*-01/5-01", "2026-12-27T23:59:59Z", [
    "2027-06-01T00:00:00Z", "2027-11-01T00:00:00Z", "2028-06-01T00:00:00Z",
  ])
}

///|
test "re-evaluate all predicates after a short-month carry" {
  sequence("*-*-01,31", "2024-02-28", [
    "2024-03-31T00:00:00Z", "2024-04-01T00:00:00Z",
  ])
  sequence("*-*-01..31/5", "2096-02-29", [
    "2096-03-06T00:00:00Z", "2096-03-11T00:00:00Z",
  ])
}

///|
test "sub-second carry retains the fractional part" {
  sequence("*:*:0/15.5", "2026-12-27T23:59:59Z", [
    "2026-12-28T00:00:15.500000Z", "2026-12-28T00:00:31Z", "2026-12-28T00:00:46.500000Z",
    "2026-12-28T00:01:15.500000Z",
  ])
}

///|
test "epoch integer syntax includes a positive sign and signed zero" {
  canonical("@ +1", "1970-01-01 00:00:01 UTC")
  canonical("@-0", "1970-01-01 00:00:00 UTC")
  bad_calendar("@-2")
  bad_calendar("@+")
}
