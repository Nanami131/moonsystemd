///|
fn duration(s : String, expected : UInt64, human : String) -> Unit raise {
  let value = @moonsystemd.parse_timespan(s)
  assert_true(value.microseconds() == Some(expected))
  assert_eq(value.normalized(), human)
  assert_true(@moonsystemd.parse_timespan(human) == value)
}

///|
fn bad_span(s : String) -> Unit raise {
  let result = Ok(@moonsystemd.parse_timespan(s)) catch { e => Err(e) }
  match result {
    Ok(v) => fail("unexpected duration \{v} for \{s}")
    Err(e) => assert_true(e.diagnostic().column >= 1)
  }
}

///|
test "average year is 365 days and six hours" {
  duration("1 year", 31557600000000UL, "1y")
  duration("365d 6hr", 31557600000000UL, "1y")
}

///|
test "a month is one twelfth of a Julian year" {
  duration("1month", 2629800000000UL, "1month")
  duration("12 months", 31557600000000UL, "1y")
}

///|
test "case distinguishes minutes from months" {
  duration("1M 1m", 2629860000000UL, "1month 1min")
}

///|
test "adjacent compound terms" {
  duration("2w3d4h5min6sec7ms8us", 1483506007008UL, "2w 3d 4h 5min 6.007008s")
}

///|
test "bare seconds and leading zeroes are decimal" {
  duration("010", 10000000UL, "10s")
  duration("1 2 3", 6000000UL, "6s")
}

///|
test "positive signs only before digits" {
  duration("+01s+2s", 3000000UL, "3s")
  bad_span("+.5s")
  bad_span("1+2")
}

///|
test "space between number and unit" {
  duration("  2  hours\t1 min\n3  seconds  ", 7263000000UL, "2h 1min 3s")
}

///|
test "a term without a suffix after an explicit unit defaults to seconds" {
  duration("1ms1", 1001000UL, "1.001000s")
}

///|
test "leading decimal point" {
  duration(".5min", 30000000UL, "30s")
  duration("1s.5s", 1500000UL, "1.500000s")
}

///|
test "fractional milliseconds" {
  duration("0.125ms", 125UL, "125us")
  duration("123.5msec", 123500UL, "123.500ms")
}

///|
test "sub-microsecond terms are truncated independently" {
  duration("0.9us 0.9us", 0UL, "0")
  duration("1.123456789s", 1123456UL, "1.123456s")
}

///|
test "fraction of minutes uses integer digit weights" {
  duration("1.99999999min", 119999994UL, "1min 59.999994s")
}

///|
test "very small year fraction" {
  duration("0.0000000000001y", 3UL, "3us")
}

///|
test "fractional month conversion" {
  duration("0.123456789months", 324666663705UL, "3d 18h 11min 6.663705s")
}

///|
test "fractional hour truncation" {
  duration("1.99999999999999h", 7199999991UL, "1h 59min 59.999991s")
}

///|
test "fractional weeks" {
  duration("1.09w", 659232000000UL, "1w 15h 7min 12s")
}

///|
test "compound fractions" {
  duration("1.1h 2.2m 3.3s", 4095300000UL, "1h 8min 15.300000s")
}

///|
test "micro sign is distinct from Greek mu" {
  duration("1µs 2usec 3us", 6UL, "6us")
  bad_span("1μs")
}

///|
test "no leap to a larger fractional unit for exact minutes" {
  duration("1min 1ms 20us", 60001020UL, "1min 1.020ms")
}

///|
test "zero has no suffix" {
  duration("0.0000009", 0UL, "0")
}

///|
test "infinity is a distinct variant" {
  let value = @moonsystemd.parse_timespan(" infinity ")
  assert_true(value.microseconds() == None)
  assert_eq(value.normalized(), "infinity")
  assert_eq(
    Json::Json(value).stringify(),
    "{\"microseconds\":\"infinity\",\"normalized\":\"infinity\"}",
  )
}

///|
test "infinity cannot participate in a sum" {
  bad_span("1 infinity")
  bad_span("infinity 0")
  bad_span("Infinity")
}

///|
test "microseconds larger than the JS exact-integer range keep every digit" {
  let value = @moonsystemd.parse_timespan("9007199254740993us")
  assert_true(Json::Json(value).stringify().contains("9007199254740993"))
}

///|
test "largest signed coefficient passes" {
  duration(
    "9223372036854775807us", 9223372036854775807UL, "292271y 1w 1d 10h 54.775807s",
  )
}

///|
test "sum can cross the Int64 boundary" {
  duration(
    "9223372036854775807us 1us", 9223372036854775808UL, "292271y 1w 1d 10h 54.775808s",
  )
}

///|
test "reserved UInt64 infinity cannot be reached by addition" {
  // v245 emits 584542y but rejects that coefficient as a single term.
  let value = @moonsystemd.parse_timespan("18446744073708s 1551614us")
  assert_true(value.microseconds() == Some(18446744073709551614UL))
  assert_eq(value.normalized(), "584542y 2w 2d 20h 1min 49.551614s")
  bad_span(value.normalized())
  bad_span("18446744073708s 1551615us")
  bad_span("18446744073708s 2s")
}

///|
test "overflow in coefficients and multipliers" {
  bad_span("9223372036854775808us")
  bad_span("18446744073709s")
  bad_span("1000000y")
  bad_span("9".repeat(10000))
}

///|
test "negative zero and signed subterms" {
  bad_span("-0")
  bad_span("1h -2m")
  bad_span("-1.25s")
}

///|
test "empty and whitespace only" {
  bad_span("")
  bad_span("\t \n")
}

///|
test "malformed decimal points" {
  bad_span("1.s")
  bad_span(".")
  bad_span("1.2.3s")
}

///|
test "unsupported suffixes are not partially accepted" {
  for
    s in [
      "1mo", "1ns", "1msecs", "1mins", "1H", "1milliseconds", "1secs", "1hrx",
    ] {
    bad_span(s)
  }
}

///|
test "reject non-duration number formats" {
  bad_span("0x10")
  bad_span("1e9s")
  bad_span("01:30:00")
}
