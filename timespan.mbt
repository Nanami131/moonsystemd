///|
/// A finite duration in microseconds or systemd's reserved infinity value.
#derive(Eq)
pub(all) enum TimeSpan {
  Finite(UInt64)
  Infinity
}

///|
/// Return the exact finite count, including zero, or None for infinity.
/// Use this accessor to avoid a floating-point conversion in JSON readers.
pub fn TimeSpan::microseconds(self : TimeSpan) -> UInt64? {
  match self {
    Finite(n) => Some(n)
    Infinity => None
  }
}

///|
const MAX_USEC : UInt64 = 18446744073709551615UL

///|
const YEAR_USEC : UInt64 = 31557600000000UL

///|
const MONTH_USEC : UInt64 = 2629800000000UL

///|
fn span_unit(name : StringView) -> UInt64? {
  match name {
    "year" | "years" | "y" => Some(YEAR_USEC)
    "month" | "months" | "M" => Some(MONTH_USEC)
    "week" | "weeks" | "w" => Some(604800000000UL)
    "day" | "days" | "d" => Some(86400000000UL)
    "hour" | "hours" | "hr" | "h" => Some(3600000000UL)
    "minute" | "minutes" | "min" | "m" => Some(60000000UL)
    "second" | "seconds" | "sec" | "s" | "" => Some(1000000UL)
    "msec" | "ms" => Some(1000UL)
    "usec" | "us" | "µs" => Some(1UL)
    _ => None
  }
}

///|
fn[T] span_error(offset : Int32, message : String) -> T raise ParseError {
  raise Invalid({ source: "TimeSpan", line: 1, column: offset + 1, message, })
}

///|
/// Parse a systemd 245 duration. Bare terms are seconds. No floating point
/// arithmetic is involved, including for digits smaller than a microsecond.
///
/// ```mbt check
/// test {
///   let delay = @moonsystemd.parse_timespan("1min 250ms")
///   assert_eq(delay.microseconds().unwrap(), 60250000UL)
///   assert_true(@moonsystemd.parse_timespan("infinity").microseconds() is None)
/// }
/// ```
pub fn parse_timespan(s : String) -> TimeSpan raise ParseError {
  let len = s.length()
  let mut i = skip_space(s, 0)
  if i == len {
    span_error(i, "expected a duration")
  }
  if s[i:].trim_end(chars=" \t\n\r") == "infinity" {
    return Infinity
  }
  let mut total = 0UL
  while i < len {
    let start = i
    if s[i] == '-' {
      span_error(i, "negative durations are not allowed")
    }
    if s[i] == '+' {
      i += 1
      if i == len || !is_digit(s[i]) {
        span_error(i, "expected digits after '+'")
      }
    }
    let mut whole = 0UL
    while i < len && is_digit(s[i]) {
      let digit = (s[i].to_int() - 48).to_uint64()
      // systemd reads individual coefficients as signed 64-bit integers.
      if whole > (9223372036854775807UL - digit) / 10UL {
        span_error(i, "duration coefficient overflows Int64")
      }
      whole = whole * 10UL + digit
      i += 1
    }
    let mut fraction = i
    if i < len && s[i] == '.' {
      i += 1
      fraction = i
      while i < len && is_digit(s[i]) {
        i += 1
      }
      if i == fraction {
        span_error(i, "expected a digit after decimal point")
      }
    } else if i == start {
      span_error(i, "expected a number or infinity")
    }
    let stop = i
    i = skip_space(s, i)
    let unit_start = i
    while i < len &&
          (
            (s[i] >= 'a' && s[i] <= 'z') ||
            (s[i] >= 'A' && s[i] <= 'Z') ||
            s[i] == 'µ'
          ) {
      i += 1
    }
    if unit_start == i && stop == i && i < len {
      span_error(i, "expected a time unit or whitespace")
    }
    guard span_unit(s[unit_start:i]) is Some(scale) else {
      span_error(unit_start, "unknown duration unit")
    }
    if whole >= MAX_USEC / scale {
      span_error(start, "duration overflows microseconds")
    }
    let mut part = whole * scale
    // Divide the scale once per digit, just as parse_time() does. Truncating
    // only after multiplying the entire fraction differs for minutes and up.
    let mut place = scale
    for j in fraction..<stop {
      place = place / 10UL
      if place == 0UL {
        break
      }
      part += (s[j].to_int() - 48).to_uint64() * place
    }
    if part >= MAX_USEC - total {
      span_error(start, "duration sum overflows microseconds")
    }
    total += part
    i = skip_space(s, i)
  }
  Finite(total)
}

///|
let span_scales : Array[(UInt64, String)] = [
  (YEAR_USEC, "y"),
  (MONTH_USEC, "month"),
  (604800000000UL, "w"),
  (86400000000UL, "d"),
  (3600000000UL, "h"),
  (60000000UL, "min"),
  (1000000UL, "s"),
  (1000UL, "ms"),
  (1UL, "us"),
]

///|
/// Human-readable decomposition using the same average month and year as
/// the parser. Seconds and milliseconds use fixed-width fractional digits.
pub fn TimeSpan::normalized(self : TimeSpan) -> String {
  guard self is Finite(value) else { return "infinity" }
  if value == 0UL {
    return "0"
  }
  let mut rest = value
  let parts = []
  for pair in span_scales {
    let (scale, name) = pair
    if rest < scale {
      continue
    }
    let count = rest / scale
    rest = rest % scale
    if rest != 0UL && (name == "s" || name == "ms") {
      let fraction = pad(rest.to_int(), if name == "s" { 6 } else { 3 })
      parts.push("\{count}.\{fraction}\{name}")
      break
    }
    parts.push("\{count}\{name}")
  }
  parts.join(" ")
}

///|
/// Write a normalized duration or the literal `infinity`.
pub impl Show for TimeSpan with fn output(self, logger) {
  logger.write_string(self.normalized())
}

///|
/// Encode the normalized duration and microseconds. Finite counts are
/// decimal JSON integers and infinity is the string `"infinity"`.
pub impl @json.ToJson for TimeSpan with fn to_json(self) {
  let us = match self {
    Infinity => Json::string("infinity")
    Finite(value) => Json::number(value.to_double(), repr=value.to_string())
  }
  { "microseconds": us, "normalized": Json::string(self.normalized()) }
}
