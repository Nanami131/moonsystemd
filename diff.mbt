///|
/// None means absent. An empty array is an explicit clear. In that case
/// the matching reset field points to the directive that cleared the list.
#derive(@json.ToJson)
pub struct SettingChange {
  section : String
  key : String
  before : Array[Assignment]?
  after : Array[Assignment]?
  before_reset : Assignment?
  after_reset : Assignment?
}

///|
/// A change in one control, in tenths, before the per-service score cap.
#derive(Eq, @json.ToJson)
pub struct FactorChange {
  setting : String
  before : Int32
  after : Int32
}

///|
/// One added, removed or modified unit, matched by name. Scores are present
/// only on sides with a scorable service. Factors compare shared services
/// even when both totals have reached the cap.
#derive(@json.ToJson)
pub struct UnitChange {
  name : String
  kind : String
  settings : Array[SettingChange]
  before_score : Double?
  after_score : Double?
  factors : Array[FactorChange]
}

///|
/// Changes between two closed input sets. Findings are matched as a multiset
/// without their physical locations so moving a file does not reopen an issue.
pub struct AuditDiff {
  changes : Array[UnitChange]
  introduced : Array[Finding]
  resolved : Array[Finding]
}

///|
/// A new warning/error or an increased control cost on a comparable service.
/// Compare each factor even when both displayed scores are capped at ten.
pub fn AuditDiff::has_regression(self : AuditDiff) -> Bool {
  self.introduced.any(fn(f) { f.level == "error" || f.level == "warning" }) ||
  self.changes.any(fn(unit) { unit.factors.any(fn(f) { f.after > f.before }) })
}

///|
/// Include the computed regression flag next to both finding lists.
pub impl @json.ToJson for AuditDiff with fn to_json(self) {
  {
    "changes": Json::Json(self.changes),
    "introduced": Json::Json(self.introduced),
    "resolved": Json::Json(self.resolved),
    "regression": Json::Json(self.has_regression()),
  }
}

///|
fn Finding::identity(self : Finding) -> String {
  // Moving either listener into a drop-in may swap the primary and
  // related locations. The message identifies both units and endpoints.
  if self.rule_id == "socket-listen-conflict" {
    return Json::Json([self.rule_id, self.level, self.message]).stringify()
  }
  Json::Json([self.unit, self.rule_id, self.level, self.message] + self.related).stringify()
}

///|
fn unmatched(
  items : Array[Finding],
  baseline : Array[Finding],
) -> Array[Finding] {
  let counts = Map([])
  for f in baseline {
    let id = f.identity()
    counts[id] = counts.get_or_default(id, 0) + 1
  }
  items.filter(fn(f) {
    let id = f.identity()
    if counts.get(id) is Some(n) && n > 0 {
      counts[id] = n - 1
      false
    } else {
      true
    }
  })
}

///|
fn by_unit_name(
  units : Array[UnitFile],
) -> Map[String, UnitFile] raise ParseError {
  let result = Map([])
  for unit in units {
    if result.contains(unit.name) {
      unit_error(
        unit.source,
        1,
        1,
        "Duplicate unit name in snapshot: \{unit.name}",
      )
    }
    result[unit.name] = unit
  }
  result
}

///|
fn[T] sorted_keys(
  left : Map[String, T],
  right : Map[String, T],
) -> Array[String] {
  let names = left.keys().to_array()
  for name in right.keys() {
    if !left.contains(name) {
      names.push(name)
    }
  }
  names.sort_by(String::lexical_compare)
  names
}

///|
/// Index reset sites in one pass. Calling origin() for every cleared key
/// would scan a long drop-in log repeatedly.
fn reset_sites(unit : UnitFile?) -> Map[(String, String), Assignment] {
  let result = Map([])
  if unit is Some(file) {
    for block in file.blocks {
      for entry in block.entries {
        if entry.value.is_empty() {
          let group = reset_group(entry.section, entry.key)
          let key = if group is Some(g) { "/" + g } else { entry.key }
          result[(entry.section, key)] = entry
        }
      }
    }
  }
  result
}

///|
fn reset_site(
  sites : Map[(String, String), Assignment],
  section : String,
  key : String,
  entries : Array[Assignment]?,
) -> Assignment? {
  guard entries is Some([]) else { return None }
  let group = reset_group(section, key)
  sites.get((section, if group is Some(g) { "/" + g } else { key }))
}

///|
fn compare_settings(
  left : UnitFile?,
  right : UnitFile?,
) -> Array[SettingChange] {
  let a = match left {
    Some(unit) => unit.index
    None => Map([])
  }
  let b = match right {
    Some(unit) => unit.index
    None => Map([])
  }
  let old_sites = reset_sites(left)
  let new_sites = reset_sites(right)
  let changes = []
  for section in sorted_keys(a, b) {
    let old = a.get_or_default(section, Map([]))
    let new = b.get_or_default(section, Map([]))
    for key in sorted_keys(old, new) {
      let before = old.get(key)
      let after = new.get(key)
      if before is Some(x) &&
        after is Some(y) &&
        x.length() == y.length() &&
        x.iter().zip(y.iter()).all(fn(pair) { pair.0.value == pair.1.value }) {
        continue
      }
      changes.push(SettingChange::{
        section,
        key,
        before: before.map(fn(rows) { rows.copy() }),
        after: after.map(fn(rows) { rows.copy() }),
        before_reset: reset_site(old_sites, section, key, before),
        after_reset: reset_site(new_sites, section, key, after),
      })
    }
  }
  changes
}

///|
fn compare_factors(
  left : UnitReport?,
  right : UnitReport?,
) -> Array[FactorChange] {
  guard left is Some(old) &&
    right is Some(new) &&
    old.exposure_score is Some(_) &&
    new.exposure_score is Some(_) else {
    return []
  }
  let a = Map([])
  let b = Map([])
  for f in old.factors {
    a[f.setting] = f.tenths
  }
  for f in new.factors {
    b[f.setting] = f.tenths
  }
  let result = []
  for setting in sorted_keys(a, b) {
    let before = a.get_or_default(setting, 0)
    let after = b.get_or_default(setting, 0)
    if before != after {
      result.push(FactorChange::{ setting, before, after, })
    }
  }
  result
}

///|
/// Compare effective settings by basename, section and directive. List order
/// and explicit resets matter. Comments and assignment locations do not.
/// Duplicate basenames on either side are rejected rather than overwritten.
///
/// ```mbt check
/// test {
///   let base = @moonsystemd.parse_unit("[Service]\nExecStart=/old")
///   let next = base.with_dropin("[Service]\nExecStart=/new", source="90.conf")
///   let delta = @moonsystemd.diff([base], [next])
///   assert_eq(delta.introduced[0].rule_id, "multiple-exec-start")
///   assert_true(delta.has_regression())
/// }
/// ```
pub fn diff(
  before : Array[UnitFile],
  after : Array[UnitFile],
) -> AuditDiff raise ParseError {
  let old = by_unit_name(before)
  let new = by_unit_name(after)
  let a = audit(before)
  let b = audit(after)
  let left = Map([])
  let right = Map([])
  for report in a.units {
    left[report.name] = report
  }
  for report in b.units {
    right[report.name] = report
  }
  let changes = []
  for name in sorted_keys(old, new) {
    let settings = compare_settings(old.get(name), new.get(name))
    let kind = if !old.contains(name) {
      "added"
    } else if !new.contains(name) {
      "removed"
    } else if settings.is_empty() &&
      old[name].blocks.is_empty() == new[name].blocks.is_empty() {
      continue
    } else {
      "modified"
    }
    changes.push(UnitChange::{
      name,
      kind,
      settings,
      before_score: left.get(name).bind(fn(u) { u.exposure_score }),
      after_score: right.get(name).bind(fn(u) { u.exposure_score }),
      factors: compare_factors(left.get(name), right.get(name)),
    })
  }
  {
    changes,
    introduced: unmatched(b.findings, a.findings),
    resolved: unmatched(a.findings, b.findings),
  }
}

///|
fn show_assignments(rows : Array[Assignment]?, reset : Assignment?) -> String {
  match rows {
    None => "<absent>"
    Some([]) =>
      match reset {
        Some(at) => "<cleared by \{at.key}= at \{at.source}:\{at.line}>"
        None => "<cleared>"
      }
    Some(entries) =>
      entries
      .map(fn(at) {
        Json::string(at.value).stringify() + " @ \{at.source}:\{at.line}"
      })
      .join(", ")
  }
}

///|
/// Format effective changes, reset sites and risk deltas for a terminal.
/// A plus marks an introduced finding and a minus marks a resolved one.
pub fn AuditDiff::render(self : AuditDiff) -> String {
  let lines = []
  for unit in self.changes {
    let score = if unit.before_score is Some(a) && unit.after_score is Some(b) {
      "  exposure \{a} -> \{b}"
    } else {
      ""
    }
    lines.push("\{unit.kind} \{unit.name}\{score}")
    for item in unit.settings {
      let old = show_assignments(item.before, item.before_reset)
      let new = show_assignments(item.after, item.after_reset)
      lines.push("  [\{item.section}] \{item.key}: \{old} -> \{new}")
    }
    for factor in unit.factors {
      lines.push(
        "  risk \{factor.setting}: \{factor.before} -> \{factor.after} tenths",
      )
    }
  }
  for (sign, group) in [("+", self.introduced), ("-", self.resolved)] {
    for f in group {
      lines.push(
        "\{sign} \{f.file}:\{f.line}:\{f.column}: \{f.level} [\{f.rule_id}] \{f.message}",
      )
    }
  }
  lines.push(
    "\{self.changes.length()} units changed, \{self.introduced.length()} new findings, \{self.resolved.length()} resolved",
  )
  lines.join("\n")
}
