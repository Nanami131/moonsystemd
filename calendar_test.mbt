///|
fn canonical(input : String, expected : String) -> Unit raise {
  let actual = @moonsystemd.parse_calendar(input).normalized()
  assert_eq(actual, expected)
  assert_eq(@moonsystemd.parse_calendar(actual).normalized(), actual)
}

///|
fn bad_calendar(input : String) -> Unit raise {
  let err = try {
    ignore(@moonsystemd.parse_calendar(input))
    None
  } catch {
    e => Some(e.diagnostic())
  }
  guard err is Some(d) else { fail("accepted invalid OnCalendar: \{input}") }
  assert_eq(d.source, "OnCalendar")
  assert_true(d.column > 0 && !d.message.is_empty())
}

///|
test "aliases up to a day" {
  canonical("minutely", "*-*-* *:*:00")
  canonical("hourly", "*-*-* *:00:00")
  canonical("DaIlY", "*-*-* 00:00:00")
}

///|
test "weekly and monthly have calendar anchors" {
  canonical("weekly", "Mon *-*-* 00:00:00")
  canonical("monthly", "*-*-01 00:00:00")
}

///|
test "quarterly expands to month list" {
  canonical("quarterly", "*-01,04,07,10-01 00:00:00")
}

///|
test "all spellings of the half-year alias" {
  for s in ["semi-annually", "semiannually", "bi-annually", "biannually"] {
    canonical(s, "*-01,07-01 00:00:00")
  }
}

///|
test "calendar year aliases" {
  canonical("yearly", "*-01-01 00:00:00")
  canonical("annually utc", "*-01-01 00:00:00 UTC")
}

///|
test "weekday names support legacy hyphens" {
  canonical("monday-Friday 8:3", "Mon..Fri *-*-* 08:03:00")
}

///|
test "two adjacent weekdays render as a list" {
  canonical("Sat..Sun", "Sat,Sun *-*-* 00:00:00")
}

///|
test "weekday ranges combine, sort and deduplicate" {
  canonical(
    "fri,Wednesday,mon..wed,sun,Fri 18:00", "Mon..Wed,Fri,Sun *-*-* 18:00:00",
  )
}

///|
test "week starts on Monday" {
  canonical("Sun,Mon", "Mon,Sun *-*-* 00:00:00")
  bad_calendar("Sun..Mon")
}

///|
test "complete week omits weekday prefix" {
  canonical("Mon..Sun 12:00", "*-*-* 12:00:00")
}

///|
test "weekday, date and hour compose" {
  canonical("Fri  *-*-13  0:0", "Fri *-*-13 00:00:00")
}

///|
test "month day without year" {
  canonical("2-29", "*-02-29 00:00:00")
  canonical("*-31 8:09", "*-*-31 08:09:00")
}

///|
test "two-digit year pivot" {
  canonical("69-1-2", "2069-01-02 00:00:00")
  canonical("70-1-2", "1970-01-02 00:00:00")
  canonical("98..02-1-2", "1998..2002-01-02 00:00:00")
}

///|
test "Gregorian holes are syntactically accepted" {
  canonical("2027-2-29", "2027-02-29 00:00:00")
  canonical("2026-4-31", "2026-04-31 00:00:00")
}

///|
test "numeric lists sort and remove duplicates" {
  canonical(
    "2028,2027,2028-11,2-3,1 23,12:30,15,15", "2027,2028-02,11-01,03 12,23:15,30:00",
  )
}

///|
test "same start with different bounds stays distinct" {
  canonical("*:2..5,2..3,2/1,2,2/2", "*-*-* *:02,02/1,02/2,02..03,02..05:00")
}

///|
test "bounded steps shorten the upper bound" {
  canonical("0..23/2:0..59/10:5..11/4", "*-*-* 00..22/2:00..50/10:05..09/4")
}

///|
test "explicit unit step is redundant only on a bounded interval" {
  canonical("1..5/1:0/1:1/1", "*-*-* 01..05:00/1:01/1")
}

///|
test "seconds wildcard normalization is display only" {
  canonical("0:0:0..2", "*-*-* 00:00:*")
  canonical("0:0:0/1", "*-*-* 00:00:*")
}

///|
test "integer field steps require an anchor" {
  canonical("0/2:0/15", "*-*-* 00/2:00/15:00")
  bad_calendar("*/2:00")
  bad_calendar("*:*/15")
}

///|
test "last seven days of the month" {
  canonical("Mon..Fri *-*~1..7 18:00:00", "Mon..Fri *-*~01..07 18:00:00")
  canonical("*~5", "*-*~05 00:00:00")
}

///|
test "end-relative steps run towards month end" {
  canonical("*-*~7/2", "*-*~07/2 00:00:00")
  bad_calendar("*-*~1/2")
}

///|
test "last-day offsets must fit February" {
  canonical("*-*~28", "*-*~28 00:00:00")
  bad_calendar("*-*~29")
  bad_calendar("*-*~0")
  bad_calendar("*-*-~1")
}

///|
test "fractional seconds round to microseconds" {
  canonical("0:0:0.1234567", "*-*-* 00:00:00.123457")
  canonical("0:0:1.9999999", "*-*-* 00:00:02")
  bad_calendar("0:0:59.9999999")
}

///|
test "fractional repetitions retain six decimal places" {
  canonical("0:0:5..30/2.5", "*-*-* 00:00:05..30/2.500000")
  canonical("*:*:0/0.000001", "*-*-* *:*:00/0.000001")
}

///|
test "fractional range bounds align to the start" {
  canonical("1:2:1.1..2.8", "*-*-* 01:02:01.100000..02.100000")
}

///|
test "Unix epoch forces UTC" {
  canonical("@0", "1970-01-01 00:00:00 UTC")
  canonical("@1710000000", "2024-03-09 16:00:00 UTC")
  canonical("@7258118399", "2199-12-31 23:59:59 UTC")
}

///|
test "invalid epochs" {
  for s in ["@", "@-1", "@1710000000.5", "@7258118400"] {
    bad_calendar(s)
  }
}

///|
test "calendar year limits" {
  bad_calendar("1969-1-1")
  bad_calendar("2200-1-1")
  canonical("2199-12-31", "2199-12-31 00:00:00")
}

///|
test "month and day limits" {
  for s in ["*-13-1", "*-0-1", "*-1-0", "*-1-32", "*-*-0/2"] {
    bad_calendar(s)
  }
}

///|
test "reject incomplete and impossible times" {
  for s in ["12", ":00", "12:", "12:30:", "24:00", "23:60", "0:0:60", "1:2:3:4"] {
    bad_calendar(s)
  }
}

///|
test "repetition must have a second point" {
  for s in ["0/24:0", "*:59/1", "0:0:0/60", "*:10/0", "00:00:1/0.0000001"] {
    bad_calendar(s)
  }
}

///|
test "degenerate and reversed ranges" {
  for s in ["1..1:0", "*:10..5", "0..1/2:0", "*-*~05..01", "0:0:2..2.5"] {
    bad_calendar(s)
  }
}

///|
test "list syntax rejects dangling delimiters and wildcards" {
  for s in ["*:00,", "1,,3:00", "*,2:00", "12:*,1", "*:1..*"] {
    bad_calendar(s)
  }
}

///|
test "reject trailing garbage, empty input and unknown aliases" {
  for
    s in [
      "", " ", "*", "secondly", "noon", "tomorrow", "daily junk", "Mon 00:00Z", "Mon Tue",
    ] {
    bad_calendar(s)
  }
}

///|
test "ISO instant supports date and minute precision" {
  assert_eq(
    @moonsystemd.parse_utc("2024-02-29").iso8601(),
    "2024-02-29T00:00:00Z",
  )
  assert_eq(
    @moonsystemd.parse_utc("2024-02-29 12:30+00:00").iso8601(),
    "2024-02-29T12:30:00Z",
  )
}

///|
test "UTC instant validates leap days and time ranges" {
  for
    s in [
      "2027-02-29", "2100-02-29", "2024-04-31", "2024-01-01T24:00:00Z", "2024-01-01T10:00:00+01:00",
    ] {
    let ok = try {
      ignore(@moonsystemd.parse_utc(s))
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "weekday anchors straddling century boundaries" {
  assert_eq(@moonsystemd.parse_utc("1970-01-01").weekday(), 4)
  assert_eq(@moonsystemd.parse_utc("2000-01-01").weekday(), 6)
  assert_eq(@moonsystemd.parse_utc("2100-03-01").weekday(), 1)
}

///|
test "timestamps retain fractional precision" {
  let time = @moonsystemd.parse_utc("2000-02-29T12:34:56.51Z")
  assert_eq(time.iso8601(), "2000-02-29T12:34:56.510000Z")
  assert_eq(time.microsecond, 510000)
}

///|
test "month-end list limits follow sorted distinct terms on v245" {
  canonical("*-*~25,25,1", "*-*~01,25 00:00:00")
  canonical("*-*~1..28,02..25,03..22", "*-*~01..28,02..25,03..22 00:00:00")
  bad_calendar("*-*~28,1")
  bad_calendar("*-*~1,26/24")
  bad_calendar("*-*~1..28,2..25,3..23")
}

///|
test "a low starting offset may have a high end before a later point" {
  canonical("*-*~25,6..26", "*-*~06..26,25 00:00:00")
  bad_calendar("*-*~25,6..26,8")
  bad_calendar("*-*~1,2,3,4,5,6,7,8")
}
