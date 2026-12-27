///|
/// Least matching value in [lower, upper]. Rounding up the distance to
/// each progression skips whole gaps, including fractional-second gaps.
fn Field::at_least(
  self : Field,
  lower : Int32,
  upper : Int32,
  quantum~ : Int32 = 1,
) -> Int32? {
  if lower > upper {
    return None
  }
  if self.terms.is_empty() {
    let candidate = (lower + quantum - 1) / quantum * quantum
    return if candidate <= upper { Some(candidate) } else { None }
  }
  let mut best = upper + 1
  for term in self.terms {
    if term.start >= best {
      break
    }
    if term.end >= 0 && term.end < lower {
      continue
    }
    let mut candidate = term.start
    if candidate < lower {
      if term.stride == 0 {
        continue
      }
      let jumps = (lower - candidate + term.stride - 1) / term.stride
      candidate += jumps * term.stride
    }
    if candidate < best && (term.end < 0 || candidate <= term.end) {
      best = candidate
    }
  }
  if best <= upper {
    Some(best)
  } else {
    None
  }
}

///|
/// In "~07/2" the anchor is seven days *before* the end (inclusive)
/// and the progression then moves forwards in real time.
fn Calendar::matches_day(self : Calendar, day : Int32, length : Int32) -> Bool {
  if !self.from_end {
    return self.day.at_least(day, day) is Some(_)
  }
  let distance = length - day + 1
  for term in self.day.terms {
    if term.end >= 0 {
      if distance >= term.start &&
        distance <= term.end &&
        (distance - term.start) % term.stride == 0 {
        return true
      }
    } else if distance == term.start ||
      (
        distance < term.start &&
        term.stride > 0 &&
        (term.start - distance) % term.stride == 0
      ) {
      return true
    }
  }
  false
}

///|
fn Calendar::next_clock(
  self : Calendar,
  after : UtcTime,
  same_day : Bool,
) -> (Int32, Int32, Int32)? {
  let mut h = if same_day { after.hour } else { 0 }
  while self.hour.at_least(h, 23) is Some(hour) {
    let same_hour = same_day && hour == after.hour
    let mut m = if same_hour { after.minute } else { 0 }
    while self.minute.at_least(m, 59) is Some(minute) {
      let lower = if same_hour && minute == after.minute {
        after.second * 1000000 + after.microsecond + 1
      } else {
        0
      }
      if self.second.at_least(lower, 59999999, quantum=1000000) is Some(us) {
        return Some((hour, minute, us))
      }
      m = minute + 1
    }
    h = hour + 1
  }
  None
}

///|
/// Return the first occurrence strictly later than `after`. A calendar
/// that cannot match a real date through 2199 returns None. Intersect the
/// weekday with actual days in each permitted month, never normalize an
/// impossible date into the following month.
pub fn Calendar::next(self : Calendar, after : UtcTime) -> UtcTime? {
  let mut y = if after.year < 1970 { 1970 } else { after.year }
  while self.year.at_least(y, 2199) is Some(year) {
    let mut m = if year == after.year { after.month } else { 1 }
    while self.month.at_least(m, 12) is Some(month) {
      let same_month = year == after.year && month == after.month
      let first = if same_month { after.day } else { 1 }
      let length = month_length(year, month)
      let weekday = monday_index(year, month, 1)
      for day in first..<(length + 1) {
        if (self.weekdays & (1 << ((weekday + day - 1) % 7))) == 0 ||
          !self.matches_day(day, length) {
          continue
        }
        if self.next_clock(after, same_month && day == after.day)
          is Some((hour, minute, us)) {
          return Some({
            year,
            month,
            day,
            hour,
            minute,
            second: us / 1000000,
            microsecond: us % 1000000,
          })
        }
      }
      m = month + 1
    }
    y = year + 1
  }
  None
}

///|
/// Enumerate UTC instants from an ISO 8601 bound. Stop at exhaustion even
/// if fewer than the requested number of instants exist.
pub fn Calendar::next_utc(
  self : Calendar,
  from : String,
  iterations~ : Int32 = 1,
) -> Array[String] raise ParseError {
  if iterations < 0 || iterations > 100000 {
    calendar_error(0, "iterations must be between 0 and 100000")
  }
  let mut cursor = parse_utc(from)
  let result = []
  while result.length() < iterations {
    guard self.next(cursor) is Some(instant) else { break }
    result.push(instant.iso8601())
    cursor = instant
  }
  result
}
