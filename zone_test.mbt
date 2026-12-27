///|
test "omitted zone and explicit UTC share an instant but differ in display" {
  canonical("weekly", "Mon *-*-* 00:00:00")
  canonical("weekly UTC", "Mon *-*-* 00:00:00 UTC")
  for expr in ["weekly", "weekly utc", "weekly GMT", "weekly Etc/UTC"] {
    sequence(expr, "2026-09-01", ["2026-09-07T00:00:00Z"])
  }
}

///|
test "Shanghai Monday midnight is Sunday afternoon UTC" {
  sequence("weekly Asia/Shanghai", "2026-09-01", [
    "2026-09-06T16:00:00Z", "2026-09-13T16:00:00Z",
  ])
}

///|
test "half-hour offset preserves minute precision" {
  sequence("daily Asia/Kolkata", "2026-12-31T18:29:59.9Z", [
    "2026-12-31T18:30:00Z", "2027-01-01T18:30:00Z",
  ])
}

///|
test "month end is selected in local time before UTC conversion" {
  sequence("*-*~01 23:00 America/New_York", "2026-12-01", [
    "2026-12-01T04:00:00Z", "2027-01-01T04:00:00Z", "2027-02-01T04:00:00Z",
  ])
}

///|
test "Etc/GMT offset follows POSIX sign convention" {
  sequence("daily Etc/GMT+8", "2026-12-01", ["2026-12-01T08:00:00Z"])
  sequence("daily Etc/GMT-8", "2026-12-01", ["2026-12-01T16:00:00Z"])
  bad_calendar("daily Etc/GMT+14")
  bad_calendar("daily Etc/GMT-08")
}

///|
test "unknown zones never fall back to host local time" {
  bad_calendar("daily Not/A_Zone")
  bad_calendar("hourly UTC+08:00")
  bad_calendar("weekly Z")
}

///|
test "Berlin spring-forward skips a missing wall hour" {
  sequence("02:30 Europe/Berlin", "2026-03-28T01:00:00Z", [
    "2026-03-28T01:30:00Z", "2026-03-30T00:30:00Z", "2026-03-31T00:30:00Z",
  ])
  sequence("2026-03-29 02:30 Europe/Berlin", "2026-01-01", [], count=1)
}

///|
test "Berlin autumn schedules the local time once per wall day" {
  sequence("02:30 Europe/Berlin", "2026-10-25T00:00:00Z", [
    "2026-10-25T00:30:00Z", "2026-10-26T01:30:00Z",
  ])
  sequence("02:30 Europe/Berlin", "2026-10-25T01:00:00Z", [
    "2026-10-25T01:30:00Z",
  ])
}

///|
test "New York spring gap and autumn fold" {
  sequence("02:30 America/New_York", "2026-03-08T05:00:00Z", [
    "2026-03-09T06:30:00Z",
  ])
  sequence("01:30 America/New_York", "2026-11-01T04:00:00Z", [
    "2026-11-01T05:30:00Z", "2026-11-02T06:30:00Z",
  ])
  sequence("01:30 America/New_York", "2026-11-01T06:00:00Z", [
    "2026-11-01T06:30:00Z",
  ])
}

///|
test "US daylight rules changed in 2007" {
  sequence("12:00 America/Los_Angeles", "2006-03-20", ["2006-03-20T20:00:00Z"])
  sequence("12:00 America/Los_Angeles", "2007-03-20", ["2007-03-20T19:00:00Z"])
}

///|
test "China historical summer time ended in 1991" {
  sequence("12:00 Asia/Shanghai", "1991-06-01", ["1991-06-01T03:00:00Z"])
  sequence("12:00 Asia/Shanghai", "1992-06-01", ["1992-06-01T04:00:00Z"])
}

///|
test "hourly across the London spring gap" {
  sequence("hourly Europe/London", "2026-03-29T00:59:59Z", [
    "2026-03-29T01:00:00Z", "2026-03-29T02:00:00Z",
  ])
}

///|
test "a microsecond progression skips an entire DST gap in one jump" {
  sequence("2:*:0/0.000001 Europe/Paris", "2026-03-29T00:59:59.999999Z", [
    "2026-03-30T00:00:00Z", "2026-03-30T00:00:00.000001Z",
  ])
}

///|
test "southern summer continues through January but not July" {
  sequence("12:00 Australia/Sydney", "2026-01-01", ["2026-01-01T01:00:00Z"])
  sequence("12:00 Australia/Sydney", "2026-07-01", ["2026-07-01T02:00:00Z"])
  sequence("12:00 Australia/Brisbane", "2026-01-01", ["2026-01-01T02:00:00Z"])
}

///|
test "Sydney forward transition follows its local Sunday" {
  sequence("02:30 Australia/Sydney", "2026-10-02T23:00:00Z", [
    "2026-10-04T15:30:00Z",
  ])
  sequence("02:30 Australia/Sydney", "2000-08-26T15:00:00Z", [
    "2000-08-27T15:30:00Z",
  ])
}

///|
test "a half-hour realignment can skip the last local minute of the year" {
  sequence("23:45 Asia/Singapore", "1981-12-30T00:00:00Z", [
    "1981-12-30T16:15:00Z", "1982-01-01T15:45:00Z",
  ])
}

///|
test "Kathmandu quarter-hour change affects the local civil bound" {
  sequence("12:00 Asia/Kathmandu", "1985-12-31", [
    "1985-12-31T06:30:00Z", "1986-01-01T06:15:00Z",
  ])
  sequence("1986-01-01 12:00 Asia/Kathmandu", "1985-12-31", [], count=1)
  sequence("1986-01-01 12:00 Asia/Kathmandu", "1985-12-31T18:30:00Z", [
    "1986-01-01T06:15:00Z",
  ])
}

///|
test "Hong Kong historically changed clocks on the half-hour" {
  sequence("03:30 Asia/Hong_Kong", "1970-04-18T18:00:00Z", [
    "1970-04-19T18:30:00Z",
  ])
  sequence("12:00 Asia/Hong_Kong", "1974-01-01", ["1974-01-01T03:00:00Z"])
}

///|
test "historical Taipei and Seoul offsets are not modern fixed offsets" {
  sequence("12:00 Asia/Taipei", "1979-07-01", ["1979-07-01T03:00:00Z"])
  sequence("12:00 Asia/Seoul", "1987-06-01", ["1987-06-01T02:00:00Z"])
  sequence("12:00 Asia/Seoul", "2026-06-01", ["2026-06-01T03:00:00Z"])
}

///|
test "American and Canadian eastern rules diverged in the 1970s" {
  sequence("12:00 America/New_York", "1974-02-01", ["1974-02-01T16:00:00Z"])
  sequence("12:00 America/Toronto", "1974-02-01", ["1974-02-01T17:00:00Z"])
}

///|
test "European zone names share transitions but not standard offsets" {
  sequence("08:00 WET", "2026-07-01", ["2026-07-01T07:00:00Z"])
  sequence("08:00 CET", "2026-07-01", ["2026-07-01T06:00:00Z"])
  sequence("08:00 EET", "2026-07-01", ["2026-07-01T05:00:00Z"])
  sequence("08:00 Europe/Zurich", "1980-07-01", ["1980-07-01T07:00:00Z"])
}
