///|
/// A term is a point (stride = 0), an open repetition (end = -1) or a
/// bounded arithmetic progression. The second field counts microseconds.
/// Keeping progressions compact matters for steps as small as 0.000001 s.
#derive(Eq, Compare)
priv struct Term {
  start : Int32
  end : Int32
  stride : Int32
}

///|
priv struct Field {
  terms : Array[Term] // empty means wildcard
}

///|
fn[T] calendar_error(offset : Int32, message : String) -> T raise ParseError {
  raise Invalid({ source: "OnCalendar", line: 1, column: offset + 1, message, })
}

///|
fn field_number(
  token : StringView,
  offset : Int32,
  seconds~ : Bool,
  year~ : Bool,
) -> Int32 raise ParseError {
  if token.is_empty() || !is_digit(token[0]) {
    calendar_error(offset, "expected a decimal value")
  }
  let mut value = 0
  let mut i = 0
  while i < token.length() && is_digit(token[i]) {
    if value > 10000 {
      calendar_error(offset, "value too large")
    }
    value = value * 10 + token[i].to_int() - 48
    i += 1
  }
  if seconds {
    if value > 1000 {
      calendar_error(offset, "seconds out of range")
    }
    value *= 1000000
    if i < token.length() && token[i] == '.' {
      i += 1
      if i == token.length() {
        calendar_error(offset + i, "empty fractional seconds")
      }
      let mut unit = 100000
      let mut round = false
      while i < token.length() && is_digit(token[i]) {
        let digit = token[i].to_int() - 48
        if unit > 0 {
          value += digit * unit
          unit = unit / 10
        } else if !round {
          // OnCalendar rounds to nearest microsecond, unlike TimeSpan.
          if digit >= 5 {
            value += 1
          }
          round = true
        }
        i += 1
      }
    }
  }
  if i < token.length() {
    calendar_error(offset + i, "unexpected character in number")
  }
  if year && value < 100 {
    value += if value < 70 { 2000 } else { 1900 }
  }
  value
}

///|
fn parse_term(
  text : StringView,
  offset : Int32,
  low : Int32,
  high : Int32,
  seconds~ : Bool,
  reverse~ : Bool,
) -> Term raise ParseError {
  let year = low == 1970
  let (interval, repeat) = match text.split_once("/") {
    None => (text, 0)
    Some((before, after)) => {
      let pos = offset + before.length() + 1
      let step = field_number(after, pos, seconds~, year=false)
      if step == 0 {
        calendar_error(pos, "step must be positive")
      }
      (before, step)
    }
  }
  let (left, right) = match interval.split_once("..") {
    None => (interval, None)
    Some((a, b)) => (a, Some(b))
  }
  let start = field_number(left, offset, seconds~, year~)
  if start < low || start > high {
    calendar_error(
      offset,
      if seconds {
        "second must be less than 60"
      } else {
        "value must be in \{low}..\{high}"
      },
    )
  }
  guard right is Some(last) else {
    if (reverse && start - repeat < low) || (!reverse && repeat > high - start) {
      calendar_error(offset, "repetition would leave the field")
    }
    return { start, end: -1, stride: repeat, }
  }
  let pos = offset + left.length() + 2
  let limit = field_number(last, pos, seconds~, year~)
  let stride = if repeat != 0 { repeat } else if seconds { 1000000 } else { 1 }
  if limit - start < stride {
    calendar_error(pos, "range must include at least two increasing values")
  }
  let end = limit - (limit - start) % stride
  if end > high {
    calendar_error(pos, "range exceeds the field")
  }
  { start, end, stride, }
}

///|
fn parse_field(
  text : StringView,
  offset : Int32,
  low : Int32,
  high : Int32,
  seconds~ : Bool = false,
  reverse~ : Bool = false,
) -> Field raise ParseError {
  if text == "*" {
    return { terms: [], }
  }
  let terms : Array[Term] = []
  let mut pos = offset
  for part in text.split(",") {
    if terms.length() == 256 {
      calendar_error(pos, "too many list entries")
    }
    terms.push(parse_term(part, pos, low, high, seconds~, reverse~))
    pos += part.length() + 1
  }
  terms.sort()
  let unique : Array[Term] = []
  for term in terms {
    if unique.last() != Some(term) {
      // systemd 245 applies the February adjustment cumulatively to
      // sorted, distinct end-of-month terms. For example ~28 is valid,
      // ~1,28 is not, and ~1..28,2..25 is valid (bounds 28, 25).
      if reverse {
        let limit = high - 3 * unique.length()
        if term.start > limit || term.end > limit {
          calendar_error(
            offset,
            "month-end list term exceeds systemd 245 limit of \{limit}",
          )
        }
      }
      unique.push(term)
    }
  }
  { terms: unique, }
}

///|
fn Field::render(self : Field, seconds~ : Bool = false) -> String {
  if self.terms.is_empty() {
    return "*"
  }
  fn number(n : Int32) -> String {
    if seconds {
      second_string(n, 2)
    } else {
      pad(n, 2)
    }
  }
  let parts = []
  for i, term in self.terms {
    // v245 prints a trailing 00/1 (even a bounded one) as '*'.
    // Never reparse that display string to compute occurrences.
    if seconds &&
      term.start == 0 &&
      term.stride == 1000000 &&
      i + 1 == self.terms.length() {
      parts.push("*")
      continue
    }
    let mut part = number(term.start)
    if term.end >= 0 {
      part += ".." + number(term.end)
    }
    let unit = if seconds { 1000000 } else { 1 }
    if term.stride > 0 && (term.end < 0 || term.stride != unit) {
      part += "/" +
        (if seconds {
          second_string(term.stride, 1)
        } else {
          term.stride.to_string()
        })
    }
    parts.push(part)
  }
  parts.join(",")
}
