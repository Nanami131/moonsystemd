///|
/// Parsed calendar. Use the original object for scheduling: systemd's
/// normalized display form can omit bounds on second ranges.
struct Calendar {
  weekdays : Int32
  year : Field
  month : Field
  day : Field
  from_end : Bool
  hour : Field
  minute : Field
  second : Field
  zone : Zone
}

///|
fn weekday_number(name : StringView, offset : Int32) -> Int32 raise ParseError {
  match name.to_lower() {
    "mon" | "monday" => 0
    "tue" | "tuesday" => 1
    "wed" | "wednesday" => 2
    "thu" | "thursday" => 3
    "fri" | "friday" => 4
    "sat" | "saturday" => 5
    "sun" | "sunday" => 6
    _ => calendar_error(offset, "unknown weekday or calendar alias")
  }
}

///|
fn parse_weekdays(text : StringView) -> Int32 raise ParseError {
  let mut mask = 0
  let mut pos = 0
  for part in text.split(",") {
    if pos == text.length() {
      break
    }
    let pair = match part.split_once("..") {
      Some(both) => Some(both)
      None => part.split_once("-")
    }
    match pair {
      None => mask = mask | (1 << weekday_number(part, pos))
      Some((start, end)) => {
        let first = weekday_number(start, pos)
        let last = weekday_number(end, pos + part.length() - end.length())
        if last < first {
          calendar_error(
            pos, "weekday range must run forward from Monday to Sunday",
          )
        }
        for day in first..<(last + 1) {
          mask = mask | (1 << day)
        }
      }
    }
    pos += part.length() + 1
  }
  mask
}

///|
fn weekday_string(mask : Int32) -> String {
  if mask == 127 {
    return ""
  }
  let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
  let parts = []
  let mut i = 0
  while i < 7 {
    if (mask & (1 << i)) == 0 {
      i += 1
      continue
    }
    let first = i
    while i < 7 && (mask & (1 << i)) != 0 {
      i += 1
    }
    if i - first >= 3 {
      parts.push(names[first] + ".." + names[i - 1])
    } else {
      for j in first..<i {
        parts.push(names[j])
      }
    }
  }
  parts.join(",") + " "
}

///|
fn alias_spec(text : StringView) -> StringView {
  match text.to_lower() {
    "minutely" => "*:*:00"
    "hourly" => "*:00:00"
    "daily" => "00:00:00"
    "weekly" => "Mon"
    "monthly" => "*-*-01"
    "quarterly" => "*-01,04,07,10-01"
    "biannually" | "bi-annually" | "semiannually" | "semi-annually" =>
      "*-01,07-01"
    "yearly" | "annually" => "*-01-01"
    _ => text
  }
}

///|
fn epoch_spec(text : StringView) -> String raise ParseError {
  if text.length() == 1 {
    calendar_error(1, "empty Unix timestamp")
  }
  let mut start = 1
  while start < text.length() && is_space(text[start]) {
    start += 1
  }
  let negative = start < text.length() && text[start] == '-'
  if negative || (start < text.length() && text[start] == '+') {
    start += 1
  }
  if start == text.length() {
    calendar_error(start, "expected whole seconds since 1970")
  }
  let mut seconds = 0UL
  for i in start..<text.length() {
    if !is_digit(text[i]) {
      calendar_error(i, "expected whole seconds since 1970")
    }
    seconds = seconds * 10UL + (text[i].to_int() - 48).to_uint64()
    if seconds >= 7258118400UL {
      calendar_error(i, "Unix timestamp exceeds year 2199")
    }
  }
  if negative && seconds != 0UL {
    calendar_error(start, "timestamp precedes 1970")
  }
  let instant = from_epoch_seconds(seconds)
  date_string(instant.year, instant.month, instant.day) + " " + instant.clock()
}

///|
fn parse_date_fields(
  date : StringView,
  pos : Int32,
) -> (Field, Field, Field, Bool) raise ParseError {
  let reverse = date.contains("~")
  let parts = if reverse {
    guard date.split_once("~") is Some((_, tail)) &&
      !tail.contains("-") &&
      !tail.contains("~") else {
      calendar_error(pos, "'~' must separate month and day")
    }
    date.to_owned().replace(old="~", new="-").split("-").to_array()
  } else {
    date.split("-").to_array()
  }
  let (years, months, days, month_pos) = match parts {
    [y, m, d] => (y, m, d, pos + y.length() + 1)
    [m, d] => ("*", m, d, pos)
    _ => calendar_error(pos, "expected [year-]month-day or [year-]month~day")
  }
  let year = parse_field(years, pos, 1970, 2199)
  let month = parse_field(months, month_pos, 1, 12)
  let day = parse_field(
    days,
    month_pos + months.length() + 1,
    1,
    if reverse {
      28
    } else {
      31
    },
    reverse~,
  )
  (year, month, day, reverse && !day.terms.is_empty())
}

///|
fn parse_clock_fields(
  clock : StringView,
  pos : Int32,
) -> (Field, Field, Field) raise ParseError {
  let (h, m, s) = match clock.split(":").to_array() {
    [h, m] => (h, m, "00"[:])
    [h, m, s] => (h, m, s)
    _ => calendar_error(pos, "expected hour:minute[:second]")
  }
  let hour = parse_field(h, pos, 0, 23)
  let minute = parse_field(m, pos + h.length() + 1, 0, 59)
  let second = parse_field(
    s,
    pos + h.length() + m.length() + 2,
    0,
    59999999,
    seconds=true,
  )
  (hour, minute, second)
}

///|
fn first_word(text : StringView) -> (StringView, StringView) {
  match text.split_once(" ") {
    Some((first, rest)) => (first, rest.trim_start(chars=" "))
    None => (text, "")
  }
}

///|
/// Parse systemd 245 calendar syntax with UTC as the default zone. Out-of-range fields are
/// errors. A valid set of fields with no real date is an empty schedule.
pub fn parse_calendar(expr : String) -> Calendar raise ParseError {
  if expr.length() > 65536 {
    calendar_error(0, "calendar expression exceeds 64 Ki code units")
  }
  let (body, zone) = match expr.rev_split_once(" ") {
    Some((prefix, z)) if lookup_zone(z) is Some(zone) => (prefix, zone)
    _ => (expr[:], utc_zone(""))
  }
  let (spec, zone) = if body.has_prefix("@") {
    (epoch_spec(body)[:], utc_zone("UTC"))
  } else {
    (alias_spec(body), zone)
  }
  if spec.is_empty() || spec[0] == ' ' {
    calendar_error(0, "expected a calendar expression")
  }
  let (weekdays, tail) = if !is_digit(spec[0]) && spec[0] != '*' {
    let (weekdays, rest) = first_word(spec)
    (parse_weekdays(weekdays), rest)
  } else {
    (127, spec)
  }
  let pos = spec.length() - tail.length()
  let (date, clock) = if tail.is_empty() {
    ("*-*-*"[:], ""[:])
  } else {
    let (part, rest) = first_word(tail)
    if part.contains(":") {
      ("*-*-*"[:], tail)
    } else {
      (part, rest)
    }
  }
  let (year, month, day, from_end) = parse_date_fields(date, pos)
  let (hour, minute, second) = parse_clock_fields(
    if clock.is_empty() {
      "00:00:00"
    } else {
      clock
    },
    spec.length() - clock.length(),
  )
  { weekdays, year, month, day, from_end, hour, minute, second, zone, }
}

///|
/// Format with sorted fields, compressed weekdays and explicit defaults.
pub fn Calendar::normalized(self : Calendar) -> String {
  let sep = if self.from_end { "~" } else { "-" }
  let date = self.year.render() +
    "-" +
    self.month.render() +
    sep +
    self.day.render()
  let clock = self.hour.render() +
    ":" +
    self.minute.render() +
    ":" +
    self.second.render(seconds=true)
  let zone = if self.zone.name.is_empty() { "" } else { " " + self.zone.name }
  weekday_string(self.weekdays) + date + " " + clock + zone
}

///|
/// Write the normalized calendar expression for display.
pub impl Show for Calendar with fn output(self, logger) {
  logger.write_string(self.normalized())
}
