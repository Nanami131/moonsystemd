///|
/// A start-order edge, normalized so `before` must start before `after`.
/// The referenced directive can live in either unit or one of its drop-ins.
#derive(@json.ToJson)
pub struct OrderingEdge {
  before : String
  after : String
  owner : String
  assignment : Assignment
}

///|
fn UnitFile::reference(self : UnitFile, value : String) -> String {
  if self.expansion is Some(_) || !value.contains("%") {
    return value
  }
  expand_specifiers(value, self.name) catch {
    _ => value
  }
}

///|
/// Keep dependencies outside the input visible to callers. Only edges with
/// two known endpoints participate in cycle detection.
pub fn ordering_edges(units : Array[UnitFile]) -> Array[OrderingEdge] {
  let edges = []
  let seen : Map[(String, String), Bool] = Map([])
  for unit in units {
    for key in ["After", "Before"] {
      for assignment in unit.entries("Unit", key) {
        for name in unit_words(unit.reference(assignment.value)) {
          let (before, after) = if key == "After" {
            (name, unit.name)
          } else {
            (unit.name, name)
          }
          if seen.contains((before, after)) {
            continue
          }
          seen[(before, after)] = true
          edges.push(OrderingEdge::{
            before,
            after,
            owner: unit.name,
            assignment,
          })
        }
      }
    }
  }
  edges
}

///|
/// First Kosaraju pass with explicit stack frames (node and next edge).
/// This is also safe on long generated dependency chains on JavaScript.
fn finishing_order(
  names : Array[String],
  out : Map[String, Array[OrderingEdge]],
) -> Array[String] {
  let seen = Map([])
  let order = []
  for root in names {
    if seen.contains(root) {
      continue
    }
    seen[root] = true
    let stack = [(root, 0)]
    while stack.pop() is Some((node, i)) {
      let neighbors = out[node]
      if i == neighbors.length() {
        order.push(node)
      } else {
        stack.push((node, i + 1))
        let next = neighbors[i].after
        if !seen.contains(next) {
          seen[next] = true
          stack.push((next, 0))
        }
      }
    }
  }
  order
}

///|
/// An SCC may have multiple cycles. Find one actual shortest return path
/// through its lexicographically first unit instead of printing a sorted set
/// of nodes as though it were a traversal.
fn cycle_witness(
  start : String,
  component : Map[String, Bool],
  out : Map[String, Array[OrderingEdge]],
) -> (Array[String], OrderingEdge)? {
  let parent = Map([])
  let queue = [start]
  let mut i = 0
  while i < queue.length() {
    let node = queue[i]
    i += 1
    for edge in out[node] {
      let next = edge.after
      if !component.contains(next) {
        continue
      }
      if next == start {
        let path = [start, node]
        let mut cursor = node
        while cursor != start {
          cursor = parent[cursor]
          path.push(cursor)
        }
        path.rev_in_place()
        return Some((path, edge))
      }
      if !parent.contains(next) {
        parent[next] = node
        queue.push(next)
      }
    }
  }
  None
}

///|
fn check_cycles(
  by_name : Map[String, UnitFile],
  findings : Array[Finding],
) -> Unit {
  let names = by_name.keys().to_array()
  names.sort_by(String::lexical_compare)
  let out : Map[String, Array[OrderingEdge]] = Map([])
  let incoming : Map[String, Array[String]] = Map([])
  for n in names {
    out[n] = []
    incoming[n] = []
  }
  for edge in ordering_edges(names.map(fn(n) { by_name[n] })) {
    if by_name.contains(edge.before) && by_name.contains(edge.after) {
      out[edge.before].push(edge)
      incoming[edge.after].push(edge.before)
    }
  }
  let seen = Map([])
  for root in finishing_order(names, out).rev_iter() {
    if seen.contains(root) {
      continue
    }
    let component = Map([])
    let stack = [root]
    let mut first = root
    seen[root] = true
    while stack.pop() is Some(node) {
      component[node] = true
      if node.lexical_compare(first) < 0 {
        first = node
      }
      for prev in incoming[node] {
        if !seen.contains(prev) {
          seen[prev] = true
          stack.push(prev)
        }
      }
    }
    if component.length() == 1 &&
      !out[first].any(fn(edge) { edge.after == first }) {
      continue
    }
    if cycle_witness(first, component, out) is Some((path, closing)) {
      findings.push(
        by_name[closing.owner].finding(
          "ordering-cycle",
          "error",
          "After=/Before= ordering cycle: " + path.join(" -> "),
          at=closing.assignment,
          related=path,
        ),
      )
    }
  }
}

///|
fn check_conflicts(units : Array[UnitFile], findings : Array[Finding]) -> Unit {
  // Conflicts= is symmetric, Requires= is directed and does not imply After=.
  let conflicts : Map[(String, String), Bool] = Map([])
  for unit in units {
    for entry in unit.entries("Unit", "Conflicts") {
      for name in unit_words(unit.reference(entry.value)) {
        conflicts[(unit.name, name)] = true
        conflicts[(name, unit.name)] = true
      }
    }
  }
  let reported = Map([])
  for unit in units {
    for entry in unit.entries("Unit", "Requires") {
      for name in unit_words(unit.reference(entry.value)) {
        let key = (unit.name, name)
        if conflicts.contains(key) && !reported.contains(key) {
          reported[key] = true
          findings.push(
            unit.finding(
              "requires-conflicts",
              "error",
              "Requires= and Conflicts= contradict each other for \{unit.name} and \{name}",
              at=entry,
              related=[name],
            ),
          )
        }
      }
    }
  }
}

///|
fn template_name(name : String) -> String? {
  guard name.rev_split_once(".") is Some((stem, suffix)) &&
    stem.split_once("@") is Some((prefix, id)) &&
    !id.is_empty() else {
    return None
  }
  Some("\{prefix}@.\{suffix}")
}

///|
fn check_timer_target(
  timer : UnitFile,
  known : Map[String, Bool],
  findings : Array[Finding],
) -> Unit {
  let entry = timer.last("Timer", "Unit")
  let target = if entry is Some(item) {
    timer.reference(item.value)
  } else {
    timer.name[:timer.name.length() - 6].to_owned() + ".service"
  }
  if target.has_suffix(".timer") {
    findings.push(
      timer.finding(
        "invalid-timer-target",
        "error",
        "Timer Unit= cannot activate another timer: \{target}",
        at?=entry,
        related=[target],
      ),
    )
  } else if !known.contains(target) &&
    !(template_name(target) is Some(template) && known.contains(template)) {
    findings.push(
      timer.finding(
        "orphan-timer",
        "warning",
        "Orphan timer \{timer.name}: target \{target} is missing from the supplied units",
        at?=entry,
        related=[target],
      ),
    )
  }
}

///|
/// Check effective service and timer settings plus the closed portion of
/// the dependency graph. Missing timer targets refer only to the input set.
pub fn check_units(units : Array[UnitFile]) -> Array[Finding] {
  let findings = []
  let by_name = Map([])
  let known = Map([])
  for unit in units {
    if by_name.contains(unit.name) {
      findings.push(
        unit.finding(
          "duplicate-unit",
          "error",
          "Duplicate unit name \{unit.name}",
        ),
      )
    }
    by_name[unit.name] = unit
    known[unit.name] = true
    for entry in unit.entries("Install", "Alias") {
      for alternate in unit_words(unit.reference(entry.value)) {
        known[alternate] = true
      }
    }
  }
  for unit in units {
    // A zero-length file (including a mask) starts no process.
    if unit.blocks.is_empty() {
      continue
    }
    if unit.name.has_suffix(".service") {
      check_service(unit, findings)
    }
    if unit.name.has_suffix(".timer") {
      check_timer_target(unit, known, findings)
    }
    check_settings(unit, findings)
  }
  check_conflicts(units, findings)
  check_cycles(by_name, findings)
  findings
}
