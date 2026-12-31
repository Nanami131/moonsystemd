///|
/// Gregorian UTC instant. Public fields are read-only. Construct with
/// `parse_utc` to check dates before using them as search bounds.
#derive(Eq, Compare)
pub struct UtcTime {
  year : Int32
  month : Int32
  day : Int32
  hour : Int32
  minute : Int32
  second : Int32
  microsecond : Int32
}

///|
fn month_length(year : Int32, month : Int32) -> Int32 {
  match month {
    2 =>
      if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) {
        29
      } else {
        28
      }
    4 | 6 | 9 | 11 => 30
    _ => 31
  }
}

///|
/// 0001-01-01 was a Monday. Counting complete Gregorian cycles keeps
/// weekday arithmetic independent of host time zones and Unix time_t.
fn monday_index(year : Int32, month : Int32, day : Int32) -> Int32 {
  let prior = year - 1
  let mut days = prior * 365 + prior / 4 - prior / 100 + prior / 400
  for m in 1..<month {
    days += month_length(year, m)
  }
  (days + day - 1) % 7
}

///|
/// Return the ISO weekday in UTC, from 1 (Monday) through 7 (Sunday).
pub fn UtcTime::weekday(self : UtcTime) -> Int32 {
  monday_index(self.year, self.month, self.day) + 1
}

///|
fn date_string(y : Int32, m : Int32, d : Int32) -> String {
  pad(y, 4) + "-" + pad(m, 2) + "-" + pad(d, 2)
}

///|
fn second_string(us : Int32, width : Int32) -> String {
  let sec = pad(us / 1000000, width)
  let fraction = us % 1000000
  if fraction == 0 {
    sec
  } else {
    sec + "." + pad(fraction, 6)
  }
}

///|
fn UtcTime::clock(self : UtcTime) -> String {
  pad(self.hour, 2) +
  ":" +
  pad(self.minute, 2) +
  ":" +
  second_string(self.second * 1000000 + self.microsecond, 2)
}

///|
/// RFC 3339 UTC. Exact seconds have no fraction, otherwise six digits.
pub fn UtcTime::iso8601(self : UtcTime) -> String {
  date_string(self.year, self.month, self.day) + "T" + self.clock() + "Z"
}

///|
/// Write the same UTC timestamp as `iso8601()`.
pub impl Show for UtcTime with fn output(self, logger) {
  logger.write_string(self.iso8601())
}

///|
/// Serialize as a UTC timestamp string with a trailing Z.
pub impl @json.ToJson for UtcTime with fn to_json(self) {
  Json::string(self.iso8601())
}

///|
fn[T] time_error(offset : Int32, message : String) -> T raise ParseError {
  raise Invalid({ source: "UTC", line: 1, column: offset + 1, message, })
}

///|
fn utc_digits(
  s : StringView,
  start : Int32,
  length : Int32,
) -> Int32 raise ParseError {
  let mut n = 0
  for i in start..<(start + length) {
    if i >= s.length() || !is_digit(s[i]) {
      time_error(i, "expected decimal digit")
    }
    n = n * 10 + s[i].to_int() - 48
  }
  n
}

///|
/// Accept YYYY-MM-DD and YYYY-MM-DDTHH:MM[:SS[.ffffff]] with Z, +00:00,
/// or no suffix. A space is also accepted in place of T. Always UTC.
pub fn parse_utc(text : String) -> UtcTime raise ParseError {
  let s = text.trim_end(chars=" \r\n\t")
  let s = if s.has_suffix("Z") || s.has_suffix("z") {
    s[:s.length() - 1]
  } else if s.has_suffix("+00:00") {
    s[:s.length() - 6]
  } else if s.has_suffix(" UTC") {
    s[:s.length() - 4]
  } else {
    s
  }
  if s.length() < 10 || s[4] != '-' || s[7] != '-' {
    time_error(0, "expected YYYY-MM-DD or an ISO 8601 UTC timestamp")
  }
  let year = utc_digits(s, 0, 4)
  let month = utc_digits(s, 5, 2)
  let day = utc_digits(s, 8, 2)
  if year < 1 {
    time_error(0, "year must be positive")
  }
  if month < 1 || month > 12 {
    time_error(5, "month must be 01..12")
  }
  if day < 1 || day > month_length(year, month) {
    time_error(8, "day outside month")
  }
  if s.length() == 10 {
    return { year, month, day, hour: 0, minute: 0, second: 0, microsecond: 0, }
  }
  if s.length() < 16 ||
    (s[10] != 'T' && s[10] != 't' && s[10] != ' ') ||
    s[13] != ':' {
    time_error(10, "expected THH:MM:SSZ")
  }
  let hour = utc_digits(s, 11, 2)
  let minute = utc_digits(s, 14, 2)
  if hour > 23 {
    time_error(11, "hour must be 00..23")
  }
  if minute > 59 {
    time_error(14, "minute must be 00..59")
  }
  let second = if s.length() == 16 {
    0
  } else {
    if s[16] != ':' {
      time_error(16, "expected ':' before seconds")
    }
    utc_digits(s, 17, 2)
  }
  if second > 59 {
    time_error(17, "second must be 00..59")
  }
  let mut microsecond = 0
  if s.length() > 19 {
    if s[19] != '.' || s.length() == 20 || s.length() > 26 {
      time_error(19, "expected 1..6 fractional digits and a UTC timestamp")
    }
    microsecond = utc_digits(s, 20, s.length() - 20)
    for _ in s.length()..<26 {
      microsecond *= 10
    }
  }
  { year, month, day, hour, minute, second, microsecond, }
}

///|
/// Calendar @timestamps are bounded by 2199, so this conversion needs at
/// most 230 year subtractions. No host calendar or floating point required.
fn from_epoch_seconds(seconds : UInt64) -> UtcTime {
  let mut days = (seconds / 86400UL).to_int()
  let clock = (seconds % 86400UL).to_int()
  let mut year = 1970
  while days >= 337 + month_length(year, 2) {
    days -= 337 + month_length(year, 2)
    year += 1
  }
  let mut month = 1
  while days >= month_length(year, month) {
    days -= month_length(year, month)
    month += 1
  }
  {
    year,
    month,
    day: days + 1,
    hour: clock / 3600,
    minute: clock / 60 % 60,
    second: clock % 60,
    microsecond: 0,
  }
}
