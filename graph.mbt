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
priv struct Arc {
  before : String
  after : String
  owner : String
  at : Assignment?
  implicit : Bool
}

///|
/// First Kosaraju pass with explicit stack frames (node and next edge).
/// This is also safe on long generated dependency chains on JavaScript.
fn finishing_order(
  names : Array[String],
  out : Map[String, Array[Arc]],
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
  out : Map[String, Array[Arc]],
) -> Array[Arc]? {
  let parent : Map[String, Arc] = Map([])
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
        let path = [edge]
        let mut cursor = node
        while cursor != start {
          let step = parent[cursor]
          path.push(step)
          cursor = step.before
        }
        path.rev_in_place()
        return Some(path)
      }
      if !parent.contains(next) {
        parent[next] = edge
        queue.push(next)
      }
    }
  }
  None
}

///|
fn check_cycles(
  by_name : Map[String, UnitFile],
  links : Array[Activation],
  findings : Array[Finding],
) -> Unit {
  let names = by_name.keys().to_array()
  names.sort_by(String::lexical_compare)
  let out : Map[String, Array[Arc]] = Map([])
  let incoming : Map[String, Array[String]] = Map([])
  for n in names {
    out[n] = []
    incoming[n] = []
  }
  for edge in ordering_edges(names.map(fn(n) { by_name[n] })) {
    if by_name.contains(edge.before) && by_name.contains(edge.after) {
      out[edge.before].push({
        before: edge.before,
        after: edge.after,
        owner: edge.owner,
        at: Some(edge.assignment),
        implicit: false,
      })
      incoming[edge.after].push(edge.before)
    }
  }
  // Do not collapse distinct requested instances into the same template.
  for link in links {
    if (link.resolution == "exact" || link.resolution == "alias") &&
      link.definition is Some(name) {
      out[link.trigger].push({
        before: link.trigger,
        after: name,
        owner: link.trigger,
        at: link.origin,
        implicit: true,
      })
      incoming[name].push(link.trigger)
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
    if cycle_witness(first, component, out) is Some(arcs) {
      let path = [first]
      let mut implicit = false
      let mut primary = arcs.length() - 1
      for i, arc in arcs {
        path.push(arc.after)
        if arc.implicit {
          implicit = true
        } else {
          primary = i
        }
      }
      let closing = arcs[primary]
      let evidence = []
      for i, arc in arcs {
        if i == primary {
          continue
        }
        let via = if arc.implicit { "activation" } else { "explicit order" }
        evidence.push(
          by_name[arc.owner].location(
            "\{arc.before} before \{arc.after} (\{via})",
            at?=arc.at,
          ),
        )
      }
      let label = if implicit {
        "Ordering cycle including an implicit activation dependency: "
      } else {
        "After=/Before= ordering cycle: "
      }
      findings.push(
        by_name[closing.owner].finding(
          "ordering-cycle",
          "error",
          label + path.join(" -> "),
          at?=closing.at,
          related=path,
          evidence~,
        ),
      )
    }
  }
}

///|
fn check_conflicts(units : Array[UnitFile], findings : Array[Finding]) -> Unit {
  // Conflicts= is symmetric, Requires= is directed and does not imply After=.
  let conflicts : Map[(String, String), Assignment] = Map([])
  for unit in units {
    for entry in unit.entries("Unit", "Conflicts") {
      for name in unit_words(unit.reference(entry.value)) {
        conflicts[(unit.name, name)] = entry
        conflicts[(name, unit.name)] = entry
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
              evidence=[conflicts[key].evidence("Conflicts= declared here")],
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
/// Check effective settings and the closed portion of the dependency graph.
/// Includes socket overlaps and activation errors. For exposure warnings,
/// stable sorting and batch syntax diagnostics, use `audit`.
pub fn check_units(units : Array[UnitFile]) -> Array[Finding] {
  analyze(units).0
}

///|
fn analyze(units : Array[UnitFile]) -> (Array[Finding], Array[Activation]) {
  let findings = []
  let index = catalog(units, findings)
  let links = []
  for unit in units {
    if unit.blocks.is_empty() {
      continue
    }
    if unit.name.has_suffix(".service") {
      check_service(unit, findings)
    }
    if unit.name.has_suffix(".path") || unit.name.has_suffix(".socket") {
      check_sources(unit, findings)
    }
    if unit.activation(index) is Some(edge) {
      links.push(edge)
      check_activation(unit, edge, index, findings)
    }
    check_settings(unit, findings)
  }
  findings.append(inspect_listeners(units, findings))
  check_conflicts(units, findings)
  check_cycles(index.files, links, findings)
  (findings, links)
}
