///|
/// A trigger and the unit it requests. The requested instance can differ
/// from the supplied definition (a template or an Install alias).
/// Resolution is exact, template, alias, missing, empty, ambiguous, invalid
/// or unresolved (expansion needs information unavailable offline).
#derive(Eq, @json.ToJson)
pub struct Activation {
  trigger : String
  target : String
  definition : String?
  resolution : String
  via : String
  origin : Assignment?
}

///|
priv struct Catalog {
  files : Map[String, UnitFile]
  aliases : Map[String, String]
}

///|
fn catalog(units : Array[UnitFile], findings : Array[Finding]) -> Catalog {
  let files = Map([])
  let aliases = Map([])
  for unit in units {
    if files.contains(unit.name) {
      findings.push(
        unit.finding(
          "duplicate-unit",
          "error",
          "Duplicate unit name \{unit.name}",
        ),
      )
    }
    files[unit.name] = unit
    for entry in unit.entries("Install", "Alias") {
      for alternate in unit_words(unit.reference(entry.value)) {
        if aliases.get(alternate) is Some(other) && other != unit.name {
          aliases[alternate] = ""
        } else {
          aliases[alternate] = unit.name
        }
      }
    }
  }
  { files, aliases, }
}

///|
fn Catalog::resolve(self : Catalog, name : String) -> (String, String?) {
  for candidate in [Some(name), template_name(name)] {
    guard candidate is Some(key) else { continue }
    if self.files.get(key) is Some(unit) {
      let kind = if unit.blocks.is_empty() {
        "empty"
      } else if name == key {
        "exact"
      } else {
        "template"
      }
      return (kind, Some(key))
    }
    if self.aliases.get(key) is Some(alternate) {
      return if alternate.is_empty() {
        ("ambiguous", None)
      } else {
        ("alias", Some(alternate))
      }
    }
  }
  ("missing", None)
}

///|
fn valid_target(target : String, section : String) -> Bool {
  guard target.rev_split_once(".") is Some((stem, kind)) &&
    !stem.is_empty() &&
    !stem.has_prefix("@") &&
    @utf8.encode(target).length() <= 255 else {
    return false
  }
  for c in stem {
    match c {
      'a'..<='z'
      | 'A'..<='Z'
      | '0'..<='9'
      | ':'
      | '_'
      | '.'
      | '-'
      | '\\'
      | '@' => ()
      _ => return false
    }
  }
  match (section, kind) {
    ("Socket", "service") => true
    ("Socket", _) | ("Timer", "timer") | ("Path", "path") => false
    (
      _,
      "service"
      | "target"
      | "socket"
      | "path"
      | "timer"
      | "mount"
      | "automount"
      | "swap"
      | "device"
      | "scope"
      | "slice",
    ) => true
    _ => false
  }
}

///|
fn UnitFile::activation(self : UnitFile, index : Catalog) -> Activation? {
  guard !self.blocks.is_empty() &&
    self.name.rev_split_once(".") is Some((stem, kind)) else {
    return None
  }
  let (section, key) = match kind {
    "timer" => ("Timer", "Unit")
    "path" => ("Path", "Unit")
    "socket" => ("Socket", "Service")
    _ => return None
  }
  let accept = section == "Socket" &&
    yes(self.get(section, "Accept").unwrap_or(""))
  let explicit = if section == "Socket" {
    self.origin(section, key)
  } else {
    self.last(section, key)
  }
  let (target, via, origin) = if explicit is Some(item) {
    let value = self.get(section, key).unwrap_or("")
    (self.reference(value), key, Some(item))
  } else if accept {
    ("\{stem}@.service", "Accept", self.last(section, "Accept"))
  } else {
    ("\{stem}.service", "default", self.origin(section, key))
  }
  let (resolution, definition) = if accept && explicit is Some(_) {
    ("invalid", None)
  } else if target.contains("%") {
    ("unresolved", None)
  } else if !valid_target(target, section) ||
    (
      target.rev_split_once(".") is Some((prefix, _)) &&
      prefix.has_suffix("@") &&
      !accept &&
      !stem.has_suffix("@")
    ) {
    ("invalid", None)
  } else {
    index.resolve(target)
  }
  Some({ trigger: self.name, target, via, origin, definition, resolution, })
}

///|
/// Resolve Timer/Path Unit= and Socket Service= without loading host units.
/// A missing target means only that the input set has no matching definition.
pub fn activations(units : Array[UnitFile]) -> Array[Activation] {
  let index = catalog(units, [])
  units.filter_map(fn(unit) { unit.activation(index) })
}

///|
fn check_activation(
  unit : UnitFile,
  edge : Activation,
  index : Catalog,
  findings : Array[Finding],
) -> Unit {
  let kind = unit.name.rev_split_once(".").unwrap().1.to_owned()
  let target = edge.target
  if kind == "timer" || kind == "path" {
    let section = if kind == "timer" { "Timer" } else { "Path" }
    let mut bound = false
    for block in unit.blocks {
      if block.name != section {
        continue
      }
      for item in block.entries {
        if item.key != "Unit" {
          continue
        }
        if bound {
          findings.push(
            unit.finding(
              "ignored-activation-target",
              "warning",
              "Unit= is already bound to \{target}. Edit the first declaration to redirect it.",
              at=item,
              related=[target],
              evidence=[unit.location("First Unit= binding", at?=edge.origin)],
            ),
          )
        } else if !item.value.is_empty() {
          bound = true
        }
      }
    }
  }
  let (id, level, message) = match edge.resolution {
    "invalid" => {
      let why = if kind == "socket" && target.is_empty() {
        "Empty Service= is invalid. Omit it to use the default socket service."
      } else if kind == "socket" &&
        edge.via == "Service" &&
        yes(unit.get("Socket", "Accept").unwrap_or("")) {
        "Accept=yes requires a matching service template. Remove Service=."
      } else {
        "Invalid activation target \{target} for \{unit.name}"
      }
      ("invalid-\{kind}-target", "error", why)
    }
    "unresolved" =>
      (
        "unresolved-activation-target",
        "warning",
        "Target \{target} contains a specifier that cannot be resolved offline",
      )
    "missing" =>
      (
        "orphan-\{kind}",
        "warning",
        "Orphan \{kind} \{unit.name}: target \{target} is missing from the supplied units",
      )
    "empty" =>
      (
        "empty-activation-target",
        "error",
        "\{unit.name} activates \{target}, but its definition has no sections",
      )
    "ambiguous" =>
      (
        "ambiguous-activation-target",
        "error",
        "More than one supplied unit declares Alias=\{target}",
      )
    _ => {
      if kind == "timer" &&
        edge.definition is Some(name) &&
        name.has_suffix(".service") {
        let service = index.files[name]
        if service.enabled("RemainAfterExit") &&
          unit.repeating_timer() is Some(trigger) {
          findings.push(
            service.finding(
              "persistent-timer-service",
              "warning",
              "\{unit.name} can fire repeatedly, but \{target} stays active after exit. A later expiry will not restart an active unit.",
              at?=service.last("Service", "RemainAfterExit"),
              related=[unit.name],
              evidence=[trigger.evidence("Recurring trigger in \{unit.name}")],
            ),
          )
        }
      }
      return
    }
  }
  findings.push(
    unit.finding(id, level, message, at?=edge.origin, related=[target]),
  )
}

///|
fn UnitFile::repeating_timer(self : UnitFile) -> Assignment? {
  for key in ["OnUnitActiveSec", "OnUnitInactiveSec"] {
    for entry in self.entries("Timer", key) {
      let delay = parse_timespan(entry.value) catch { _ => continue }
      if delay is Finite(_) {
        return Some(entry)
      }
    }
  }
  for entry in self.entries("Timer", "OnCalendar") {
    let cal = parse_calendar(entry.value) catch { _ => continue }
    if cal.next(before_epoch) is Some(t) && cal.next(t) is Some(_) {
      return Some(entry)
    }
  }
  None
}

///|
fn check_sources(unit : UnitFile, findings : Array[Finding]) -> Unit {
  let socket = unit.name.has_suffix(".socket")
  let section = if socket { "Socket" } else { "Path" }
  let accept = socket && yes(unit.get(section, "Accept").unwrap_or(""))
  if accept &&
    unit.last(section, "MaxConnections") is Some(entry) &&
    entry.value.trim(chars="0").is_empty() {
    findings.push(
      unit.finding(
        "zero-max-connections",
        "error",
        "Accept=yes requires a positive MaxConnections= limit",
        at=entry,
      ),
    )
  }
  let mut found = false
  if unit.index.get(section) is Some(settings) {
    for key, entries in settings {
      if (socket && !is_listener(key)) || (!socket && !is_watch(key)) {
        continue
      }
      for entry in entries {
        found = true
        if accept && key != "ListenStream" && key != "ListenSequentialPacket" {
          findings.push(
            unit.finding(
              "incompatible-accept",
              "error",
              "Accept=yes requires a connection-oriented listener. Review \{key}= or use Accept=no.",
              at=entry,
            ),
          )
        }
        let path = unit.reference(entry.value)
        if socket &&
          (
            key == "ListenStream" ||
            key == "ListenDatagram" ||
            key == "ListenSequentialPacket"
          ) {
          check_address(unit, entry, path, findings)
        }
        if (
            !socket ||
            key == "ListenFIFO" ||
            key == "ListenSpecial" ||
            key == "ListenUSBFunction" ||
            key == "ListenMessageQueue"
          ) &&
          !path.has_prefix("/") &&
          !path.has_prefix("%") {
          findings.push(
            unit.finding(
              "relative-activation-path",
              "error",
              "\{key}= requires an absolute path",
              at=entry,
            ),
          )
        }
      }
    }
  }
  if !found {
    if socket {
      findings.push(
        unit.finding(
          "missing-socket-listener",
          "error",
          "Socket has no effective Listen*= address",
          at?=unit.origin(section, "ListenStream"),
        ),
      )
    } else {
      findings.push(
        unit.finding(
          "missing-path-watch",
          "error",
          "Path has no effective watch. Set PathExists=, PathChanged= or another watch.",
          at?=unit.origin(section, "PathExists"),
        ),
      )
    }
  }
}
