///|
/// One nominal calendar expiry, before timer slack or randomization.
/// When several rules of one timer coincide, cite the first matching rule.
#derive(Eq, @json.ToJson)
pub struct TimerEvent {
  utc : UtcTime
  timer : String
  target : String
  source : String
  line : Int32
  column : Int32
  matches : Int32
}

///|
/// Timers with monotonic or clock-change triggers are listed separately.
/// Calendar rules on those timers are still included in events.
#derive(Eq, @json.ToJson)
pub struct TimerForecast {
  events : Array[TimerEvent]
  non_calendar : Array[String]
}

///|
priv struct CalendarStream {
  timer : String
  target : String
  entry : Assignment
  calendar : Calendar
}

///|
fn UnitFile::has_relative_trigger(self : UnitFile) -> Bool {
  for
    key in [
      "OnBootSec", "OnActiveSec", "OnStartupSec", "OnUnitActiveSec", "OnUnitInactiveSec",
    ] {
    if self.get("Timer", key) is Some(_) {
      return true
    }
  }
  yes(self.get("Timer", "OnClockChange").unwrap_or("")) ||
  yes(self.get("Timer", "OnTimezoneChange").unwrap_or(""))
}

///|
/// Merge effective OnCalendar rules across a snapshot, strictly after from.
/// The event count is global. Equal UTC instants are ordered by timer name.
/// A malformed rule raises ParseError at its source assignment.
pub fn forecast(
  units : Array[UnitFile],
  from : String,
  iterations~ : Int32 = 1,
) -> TimerForecast raise ParseError {
  if iterations < 0 || iterations > 100000 {
    calendar_error(0, "iterations must be between 0 and 100000")
  }
  let start = parse_utc(from)
  let files = by_unit_name(units)
  let names = files.keys().to_array()
  names.sort_by(String::lexical_compare)
  let index = catalog(units, [])
  let streams : Array[CalendarStream] = []
  let queue : @priority_queue.PriorityQueue[@cmp.Reverse[(UtcTime, Int32)]] = Default::default()
  let non_calendar = []
  for name in names {
    let unit = files[name]
    guard name.has_suffix(".timer") && unit.activation(index) is Some(edge) else {
      continue
    }
    if unit.has_relative_trigger() {
      non_calendar.push(name)
    }
    for entry in unit.entries("Timer", "OnCalendar") {
      let calendar = parse_calendar(entry.value) catch {
        e =>
          unit_error(
            entry.source,
            entry.line,
            entry.column,
            "Invalid OnCalendar=: " + e.diagnostic().message,
          )
      }
      if calendar.next(start) is Some(first) {
        queue.push(@cmp.Reverse((first, streams.length())))
        streams.push({ timer: name, target: edge.target, entry, calendar, })
      }
    }
  }
  // Keep one head per rule. Advancing only the rules that just fired
  // avoids materializing iterations times the number of calendars.
  let events = []
  while events.length() < iterations {
    guard queue.pop() is Some(@cmp.Reverse((utc, i))) else { break }
    let head = streams[i]
    let mut cursor = i
    let mut matches = 0
    while true {
      matches += 1
      if streams[cursor].calendar.next(utc) is Some(next) {
        queue.push(@cmp.Reverse((next, cursor)))
      }
      guard queue.peek() is Some(@cmp.Reverse((time, j))) &&
        time == utc &&
        streams[j].timer == head.timer else {
        break
      }
      ignore(queue.pop())
      cursor = j
    }
    events.push(TimerEvent::{
      utc,
      timer: head.timer,
      target: head.target,
      source: head.entry.source,
      line: head.entry.line,
      column: head.entry.column,
      matches,
    })
  }
  { events, non_calendar, }
}

///|
/// List nominal expiries in UTC with their source lines, followed by timers
/// whose non-calendar triggers could not be placed on the timeline.
pub fn TimerForecast::render(self : TimerForecast) -> String {
  let lines = []
  for event in self.events {
    let extra = if event.matches > 1 {
      " (\{event.matches} matches)"
    } else {
      ""
    }
    lines.push(
      "\{event.utc}  \{event.timer} -> \{event.target}  \{event.source}:\{event.line}\{extra}",
    )
  }
  if self.events.is_empty() {
    lines.push("No calendar events in the requested range")
  }
  for name in self.non_calendar {
    lines.push("\{name}  non-calendar triggers omitted")
  }
  lines.join("\n")
}
