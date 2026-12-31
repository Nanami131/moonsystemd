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
/// Convert a reverse window into a forward progression within this month.
/// "~07/2" starts on the seventh day from the end and moves forward by two.
fn Calendar::day_at_least(
  self : Calendar,
  day : Int32,
  length : Int32,
) -> Int32? {
  if !self.from_end {
    return self.day.at_least(day, 61)
  }
  let mut best = 62
  for term in self.day.terms {
    let anchor = length + 1 - term.start
    let first = if term.end < 0 { anchor } else { length + 1 - term.end }
    let mut candidate = first
    if candidate < day {
      if term.stride == 0 {
        continue
      }
      candidate += (day - first + term.stride - 1) / term.stride * term.stride
    }
    if candidate < best && (term.end < 0 || candidate <= anchor) {
      best = candidate
    }
  }
  if best == 62 {
    None
  } else {
    Some(best)
  }
}

///|
/// Mutable only for the duration of one search. Each pass either returns or
/// raises the candidate, so even impossible schedules stop by the year bound.
priv struct Cursor {
  mut year : Int32
  mut month : Int32
  mut day : Int32
  mut hour : Int32
  mut minute : Int32
  mut us : Int32
}

///|
fn Cursor::clock(
  self : Cursor,
  hour : Int32,
  minute : Int32,
  us : Int32,
) -> Unit {
  self.hour = hour
  self.minute = minute
  self.us = us
}

///|
fn Cursor::date(
  self : Cursor,
  year : Int32,
  month : Int32,
  day : Int32,
) -> Unit {
  self.year = year
  self.month = month
  self.day = day
  self.clock(0, 0, 0)
}

///|
/// Carry, then recheck *all* fields. An open progression may overshoot a
/// field (e.g. 0/7 reaches minute 63), whereas an exhausted bounded range
/// restarts at the next field boundary. v245 distinguishes the two cases.
fn Cursor::carry(self : Cursor) -> Unit {
  self.minute += self.us / 60000000
  self.us = self.us % 60000000
  self.hour += self.minute / 60
  self.minute = self.minute % 60
  self.day += self.hour / 24
  self.hour = self.hour % 24
  while true {
    if self.month > 12 {
      self.year += 1
      self.month -= 12
    }
    let length = month_length(self.year, self.month)
    if self.day <= length {
      break
    }
    self.day -= length
    self.month += 1
  }
}

///|
/// Return the first occurrence strictly later than `after`. After each
/// carry the year, month, day and weekday must all still match. A fixed
/// February 29 in a non-leap year can therefore never turn into March 1.
fn Calendar::next_wall(self : Calendar, after : UtcTime) -> UtcTime? {
  let c : Cursor = {
    year: after.year,
    month: after.month,
    day: after.day,
    hour: after.hour,
    minute: after.minute,
    us: after.second * 1000000 + after.microsecond + 1,
  }
  if c.year < 1970 {
    c.date(1970, 1, 1)
  }
  while true {
    c.carry()
    guard self.year.at_least(c.year, 2199) is Some(y) else { return None }
    if y != c.year {
      // v245 normalizes an explicit year jump via Jan 1 at midnight.
      // A transition that removes that instant (Kathmandu, 1986)
      // exhausts the jump. An ordinary day carry is handled separately.
      if self.zone.skips_year_start(y) {
        return None
      }
      c.date(y, 1, 1)
    }
    guard self.month.at_least(c.month, 23) is Some(m) else {
      c.date(y + 1, 1, 1)
      continue
    }
    if m != c.month {
      c.date(y, m, 1)
    }
    if m > 12 {
      continue
    }
    let length = month_length(y, m)
    guard self.day_at_least(c.day, length) is Some(d) else {
      c.date(y, m + 1, 1)
      continue
    }
    if d != c.day {
      c.date(y, m, d)
    }
    if d > length {
      continue
    }
    if (self.weekdays & (1 << monday_index(y, m, d))) == 0 {
      c.date(y, m, d + 1)
      continue
    }
    guard self.hour.at_least(c.hour, 47) is Some(h) else {
      c.date(y, m, d + 1)
      continue
    }
    if h != c.hour {
      c.clock(h, 0, 0)
    }
    if h >= 24 {
      continue
    }
    guard self.minute.at_least(c.minute, 119) is Some(minute) else {
      c.clock(h + 1, 0, 0)
      continue
    }
    if minute != c.minute {
      c.clock(h, minute, 0)
    }
    if minute >= 60 {
      continue
    }
    guard self.second.at_least(c.us, 119999999, quantum=1000000) is Some(us) else {
      c.clock(h, minute + 1, 0)
      continue
    }
    if us >= 60000000 {
      c.us = us
      continue
    }
    return Some({
      year: y,
      month: m,
      day: d,
      hour: h,
      minute,
      second: us / 1000000,
      microsecond: us % 1000000,
    })
  }
  None
}

///|
/// Enumerate UTC instants from an ISO 8601 bound. Stop at exhaustion even
/// if fewer than the requested number of instants exist.
/// The lower bound is exclusive. Request 0 to 100000 occurrences (default 1).
///
/// ```mbt check
/// test {
///   let cal = @moonsystemd.parse_calendar("Mon..Fri 09:00")
///   let times = cal.next_utc("2027-01-01T09:00:00Z")
///   assert_eq(times[0], "2027-01-04T09:00:00Z")
/// }
/// ```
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
