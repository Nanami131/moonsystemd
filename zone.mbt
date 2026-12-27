///|
/// A bounded, deterministic set of zone rules. No access to the host TZ,
/// zoneinfo database, locale, or clock. Offsets are minutes east of UTC.
priv enum Season {
  Fixed
  China
  NorthAmerica
  Canada
  Britain
  Europe(Int32)
  HongKong
  Taiwan
  Korea
  Singapore
  Nepal
  Sydney
  Brisbane
}

///|
priv struct Zone {
  name : String
  standard : Int32
  season : Season
}

///|
fn utc_zone(name : String) -> Zone {
  { name, standard: 0, season: Fixed, }
}

///|
fn lookup_zone(label : StringView) -> Zone? {
  if label.to_lower() == "utc" {
    return Some(utc_zone("UTC"))
  }
  let (standard, season) = match label {
    "GMT"
    | "GMT0"
    | "GMT+0"
    | "GMT-0"
    | "UCT"
    | "Universal"
    | "Zulu"
    | "Etc/UTC"
    | "Etc/GMT"
    | "Etc/GMT0"
    | "Etc/UCT"
    | "Greenwich"
    | "Etc/Greenwich"
    | "Etc/GMT+0"
    | "Etc/GMT-0"
    | "Etc/Universal"
    | "Etc/Zulu" => (0, Fixed)
    "EST" => (-300, Fixed)
    "MST" | "America/Phoenix" => (-420, Fixed)
    "HST" | "Pacific/Honolulu" => (-600, Fixed)
    "Asia/Tokyo" | "Japan" => (540, Fixed)
    "Asia/Kolkata" | "Asia/Calcutta" => (330, Fixed)
    "Asia/Dubai" => (240, Fixed)
    "Asia/Bangkok" => (420, Fixed)
    "Asia/Shanghai" | "PRC" => (480, China)
    "Asia/Hong_Kong" | "Hongkong" => (480, HongKong)
    "Asia/Taipei" | "ROC" => (480, Taiwan)
    "Asia/Seoul" | "ROK" => (540, Korea)
    "Asia/Singapore" | "Singapore" => (450, Singapore)
    "Asia/Kathmandu" | "Asia/Katmandu" => (330, Nepal)
    "Australia/Sydney" | "Australia/NSW" => (600, Sydney)
    "Australia/Brisbane" | "Australia/Queensland" => (600, Brisbane)
    "Europe/Berlin" => (60, Europe(1980))
    "Europe/Paris" => (60, Europe(1976))
    "Europe/Zurich" => (60, Europe(1981))
    "CET" | "Europe/Amsterdam" => (60, Europe(1977))
    "EET" => (120, Europe(1977))
    "WET" => (0, Europe(1977))
    "America/Toronto" | "Canada/Eastern" => (-300, Canada)
    "Europe/London" | "GB" => (0, Britain)
    "America/New_York" | "US/Eastern" | "EST5EDT" => (-300, NorthAmerica)
    "America/Chicago" | "US/Central" | "CST6CDT" => (-360, NorthAmerica)
    "America/Denver" | "US/Mountain" | "MST7MDT" => (-420, NorthAmerica)
    "America/Los_Angeles" | "US/Pacific" | "PST8PDT" => (-480, NorthAmerica)
    _ => {
      // The IANA Etc/GMT names use the POSIX convention: +8 means UTC-8.
      guard label.strip_prefix("Etc/GMT") is Some(s) &&
        s.length() >= 2 &&
        s.length() <= 3 &&
        (s[0] == '+' || s[0] == '-') else {
        return None
      }
      if s.length() == 3 && s[1] == '0' {
        return None
      }
      let mut h = 0
      for i in 1..<s.length() {
        if !is_digit(s[i]) {
          return None
        }
        h = h * 10 + s[i].to_int() - 48
      }
      if h > 14 || (s[0] == '+' && h > 12) {
        return None
      }
      (if s[0] == '+' { -60 * h } else { 60 * h }, Fixed)
    }
  }
  Some({ name: label.to_owned(), standard, season, })
}

///|
/// All supported offsets fit within one day.
fn UtcTime::shift(self : UtcTime, minutes : Int32) -> UtcTime {
  if minutes == 0 {
    return self
  }
  let mut year = self.year
  let mut month = self.month
  let mut day = self.day
  let mut time = self.hour * 60 + self.minute + minutes
  if time < 0 {
    time += 1440
    day -= 1
    if day == 0 {
      month -= 1
      if month == 0 {
        month = 12
        year -= 1
      }
      day = month_length(year, month)
    }
  } else if time >= 1440 {
    time -= 1440
    day += 1
    if day > month_length(year, month) {
      day = 1
      month += 1
      if month > 12 {
        month = 1
        year += 1
      }
    }
  }
  { ..self, year, month, day, hour: time / 60, minute: time % 60, }
}

///|
fn sunday_on_or_after(y : Int32, m : Int32, d : Int32) -> Int32 {
  d + 6 - monday_index(y, m, d)
}

///|
fn last_sunday(y : Int32, m : Int32) -> Int32 {
  sunday_on_or_after(y, m, month_length(y, m) - 6)
}

///|
/// A southern summer crosses New Year. Select its start year from the
/// current half-year so the solver still sees one increasing interval.
fn australian_summer(civil : UtcTime, queensland : Bool) -> (UtcTime, UtcTime)? {
  let y = if civil.month < 7 { civil.year - 1 } else { civil.year }
  if y < 1971 || (queensland && y != 1971 && (y < 1989 || y > 1991)) {
    return None
  }
  fn at(year : Int32, month : Int32, day : Int32) -> UtcTime {
    { year, month, day, hour: 2, minute: 0, second: 0, microsecond: 0, }
  }
  let spring = match y {
    1986 => at(y, 10, 19)
    2000 => at(y, 8, 27)
    _ if y >= 2008 => at(y, 10, sunday_on_or_after(y, 10, 1))
    _ => at(y, 10, last_sunday(y, 10))
  }
  let end_year = y + 1
  let autumn = match end_year {
    1972 => at(1972, 2, 27)
    1982 | 2006 => at(end_year, 4, sunday_on_or_after(end_year, 4, 1))
    _ if end_year >= 2008 => at(end_year, 4, sunday_on_or_after(end_year, 4, 1))
    _ if end_year >= 1996 => at(end_year, 3, last_sunday(end_year, 3))
    _ if end_year >= 1986 && end_year <= 1989 =>
      at(end_year, 3, sunday_on_or_after(end_year, 3, 15))
    _ => at(end_year, 3, sunday_on_or_after(end_year, 3, 1))
  }
  Some((spring, autumn))
}

///|
/// Transition bounds use standard local time, including at the autumn
/// transition. A permanent offset change has no return before the horizon.
fn Zone::bounds(self : Zone, civil : UtcTime) -> (UtcTime, UtcTime)? {
  let year = civil.year
  fn at(month : Int32, day : Int32, hour : Int32) -> UtcTime {
    { year, month, day, hour, minute: 0, second: 0, microsecond: 0, }
  }
  match self.season {
    Fixed => None
    Sydney => australian_summer(civil, false)
    Brisbane => australian_summer(civil, true)
    Singapore | Nepal => {
      let start = if self.season is Singapore {
        { ..at(12, 31, 23), year: 1981, minute: 30, }
      } else {
        { ..at(1, 1, 0), year: 1986, }
      }
      Some((start, { ..at(1, 1, 0), year: 2201, }))
    }
    Korea if year == 1987 || year == 1988 =>
      Some(
        (
          at(5, sunday_on_or_after(year, 5, 8), 2),
          at(10, sunday_on_or_after(year, 10, 8), 2),
        ),
      )
    Taiwan if year == 1974 || year == 1975 || year == 1979 =>
      Some((at(if year == 1979 { 7 } else { 4 }, 1, 0), at(9, 30, 23)))
    Korea | Taiwan => None
    HongKong => {
      if (year == 1973 && civil.month == 12) || year == 1974 {
        return Some(
          (
            { ..at(12, 30, 3), year: 1973, minute: 30, },
            { ..at(10, 20, 2), year: 1974, minute: 30, },
          ),
        )
      }
      let spring = match year {
        1970..<=1973 | 1975 | 1976 => at(4, sunday_on_or_after(year, 4, 16), 3)
        1979 => at(5, 13, 3)
        _ => return None
      }
      Some(
        (
          { ..spring, minute: 30, },
          { ..at(10, sunday_on_or_after(year, 10, 16), 2), minute: 30, },
        ),
      )
    }
    China => {
      if year < 1986 || year > 1991 {
        return None
      }
      let spring = if year == 1986 {
        at(5, 4, 2)
      } else {
        at(4, sunday_on_or_after(year, 4, 11), 2)
      }
      Some((spring, at(9, sunday_on_or_after(year, 9, 11), 1)))
    }
    NorthAmerica | Canada => {
      let spring = if year >= 2007 {
        at(3, sunday_on_or_after(year, 3, 8), 2)
      } else if year >= 1987 {
        at(4, sunday_on_or_after(year, 4, 1), 2)
      } else if year == 1974 && self.season is NorthAmerica {
        at(1, 6, 2)
      } else if year == 1975 && self.season is NorthAmerica {
        at(2, 23, 2)
      } else {
        at(4, last_sunday(year, 4), 2)
      }
      let autumn = if year >= 2007 {
        at(11, sunday_on_or_after(year, 11, 1), 1)
      } else {
        at(10, last_sunday(year, 10), 1)
      }
      Some((spring, autumn))
    }
    Britain => {
      if year <= 1971 {
        // The British Standard Time trial spanned both winters.
        return Some(
          ({ ..at(1, 1, 0), year: 1968, }, { ..at(10, 31, 2), year: 1971, }),
        )
      }
      let spring = if year < 1981 {
        at(3, sunday_on_or_after(year, 3, 16), 2)
      } else {
        at(3, last_sunday(year, 3), 1)
      }
      let day = if year >= 1996 {
        last_sunday(year, 10)
      } else if year >= 1990 {
        sunday_on_or_after(year, 10, 22)
      } else {
        sunday_on_or_after(year, 10, 23)
      }
      Some((spring, at(10, day, if year < 1981 { 2 } else { 1 })))
    }
    Europe(first_year) => {
      if year < first_year {
        return None
      }
      if year == 1976 {
        return Some((at(3, 28, 1), at(9, 26, 0)))
      }
      let hour = 1 + self.standard / 60
      let spring = if year <= 1980 {
        at(4, sunday_on_or_after(year, 4, 1), hour)
      } else {
        at(3, last_sunday(year, 3), hour)
      }
      let autumn = if year == 1978 {
        at(10, 1, hour)
      } else if year < 1996 {
        at(9, last_sunday(year, 9), hour)
      } else {
        at(10, last_sunday(year, 10), hour)
      }
      Some((spring, autumn))
    }
  }
}

///|
fn Zone::skips_year_start(self : Zone, year : Int32) -> Bool {
  if self.season is Fixed {
    return false
  }
  let first : UtcTime = {
    year,
    month: 1,
    day: 1,
    hour: 0,
    minute: 0,
    second: 0,
    microsecond: 0,
  }
  self.bounds(first) is Some((spring, _)) && spring == first
}

///|
/// Search the calendar on the local clock, returning UTC. Skip the entire
/// spring gap in one operation, even for a microsecond schedule. During a
/// fold, prefer the first occurrence still ahead of the UTC bound.
pub fn Calendar::next(self : Calendar, after : UtcTime) -> UtcTime? {
  let zone = self.zone
  if zone.season is Fixed && zone.standard == 0 {
    return self.next_wall(after)
  }
  let delta = match zone.season {
    Singapore => 30
    Nepal => 15
    _ => 60
  }
  let std = after.shift(zone.standard)
  let mut wall = if zone.bounds(std) is Some((spring, autumn)) &&
    std >= spring &&
    std < autumn {
    std.shift(delta)
  } else {
    std
  }
  while self.next_wall(wall) is Some(candidate) {
    if zone.bounds(candidate) is Some((spring, autumn)) {
      if candidate >= spring && candidate < spring.shift(delta) {
        wall = { ..spring.shift(delta - 1), second: 59, microsecond: 999999, }
        continue
      }
      if candidate >= spring && candidate < autumn.shift(delta) {
        let daylight = candidate.shift(-zone.standard - delta)
        if daylight > after {
          return Some(daylight)
        }
      }
    }
    return Some(candidate.shift(-zone.standard))
  }
  None
}
