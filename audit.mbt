///|
/// Exposure is present only for service units. Factor weights are tenths
/// of a point before the 0..10 cap.
#derive(@json.ToJson)
pub struct UnitReport {
  name : String
  file : String
  exposure_score : Double?
  factors : Array[ExposureFactor]
}

///|
/// The aggregate score is the highest service exposure in this input.
/// Non-service collections have no score.
#derive(@json.ToJson)
pub struct AuditReport {
  units : Array[UnitReport]
  layers : Array[UnitLayers]
  activations : Array[Activation]
  findings : Array[Finding]
  exposure_score : Double?
  errors : Int32
  warnings : Int32
}

///|
/// Audit the supplied effective units as one closed input set. Optional
/// diagnostics let batch callers report syntax failures beside valid files.
///
/// ```mbt check
/// test {
///   let timer = @moonsystemd.parse_unit(
///     "[Timer]\nOnCalendar=daily",
///     name="sync.timer",
///   )
///   let report = @moonsystemd.audit([timer])
///   assert_eq(report.activations[0].target, "sync.service")
///   assert_eq(report.findings[0].rule_id, "orphan-timer")
/// }
/// ```
pub fn audit(
  units : Array[UnitFile],
  diagnostics~ : Array[Diagnostic] = [],
) -> AuditReport {
  let ordered = units.copy()
  ordered.sort_by(fn(a, b) {
    let order = a.name.lexical_compare(b.name)
    if order == 0 {
      a.source.lexical_compare(b.source)
    } else {
      order
    }
  })
  let (findings, activations) = analyze(ordered)
  for d in diagnostics {
    findings.push({
      rule_id: "unit-syntax",
      level: "error",
      unit: basename(d.source),
      file: d.source,
      line: d.line,
      column: d.column,
      message: d.message,
      related: [],
      evidence: [],
    })
  }
  let reports = []
  let mut highest : Double? = None
  for unit in ordered {
    let (score, factors) = if unit.name.has_suffix(".service") &&
      !unit.blocks.is_empty() &&
      !unit.action_only() {
      let exposure = assess_security(unit)
      security_findings(unit, findings)
      let value = exposure.exposure_score
      if value > highest.unwrap_or(-1.0) {
        highest = Some(value)
      }
      (Some(value), exposure.factors)
    } else {
      (None, [])
    }
    reports.push(UnitReport::{
      name: unit.name,
      file: unit.source,
      exposure_score: score,
      factors,
    })
  }
  findings.sort_by(fn(a, b) {
    let path = a.file.lexical_compare(b.file)
    if path != 0 {
      return path
    }
    if a.line != b.line {
      return a.line.compare(b.line)
    }
    if a.column != b.column {
      return a.column.compare(b.column)
    }
    let rule = a.rule_id.lexical_compare(b.rule_id)
    if rule != 0 {
      return rule
    }
    a.message.lexical_compare(b.message)
  })
  let mut errors = 0
  let mut warnings = 0
  for f in findings {
    if f.level == "error" {
      errors += 1
    }
    if f.level == "warning" {
      warnings += 1
    }
  }
  {
    units: reports,
    layers: [],
    activations,
    findings,
    exposure_score: highest,
    errors,
    warnings,
  }
}

///|
/// Format service scores, overlay decisions, activation edges and findings
/// as a terminal report. Use `sarif()` to retain all related locations.
pub fn AuditReport::render(self : AuditReport) -> String {
  let lines = []
  for entry in self.units {
    if entry.exposure_score is Some(value) {
      lines.push("\{entry.name}  exposure_score=\{value}/10")
    }
  }
  for layer in self.layers {
    if layer.masked {
      lines.push("\{layer.name}  masked by \{layer.base}")
    }
    for file in layer.dropins {
      lines.push("\{layer.name}  apply \{file}")
    }
    for file in layer.shadowed {
      lines.push("\{layer.name}  skip \{file}")
    }
  }
  for edge in self.activations {
    let via = match edge.definition {
      Some(name) if name != edge.target => " " + name
      _ => ""
    }
    lines.push("\{edge.trigger} -> \{edge.target} [\{edge.resolution}\{via}]")
  }
  for f in self.findings {
    lines.push(
      "\{f.file}:\{f.line}:\{f.column}: \{f.level} [\{f.rule_id}] \{f.message}",
    )
  }
  lines.push(
    "\{self.units.length()} units, \{self.errors} errors, \{self.warnings} warnings",
  )
  lines.join("\n")
}

///|
fn artifact_uri(path : String) -> String {
  // A backslash inside a Unix unit name can be a literal \xNN escape.
  let path = if path.length() >= 3 && path[1] == ':' && path[2] == '\\' {
    path.replace_all(old="\\", new="/")
  } else {
    path
  }
  let uri = path
    .split("/")
    .map(fn(part) { @percent.encode(part) })
    .to_array()
    .join("/")
  if path.has_prefix("/") {
    "file://" + uri
  } else if path.length() >= 3 && path[1] == ':' && path[2] == '/' {
    let drive = path[:1].to_owned()
    let suffix = path[3:]
      .split("/")
      .map(fn(part) { @percent.encode(part) })
      .to_array()
      .join("/")
    "file:///" + drive + ":/" + suffix
  } else {
    uri
  }
}

///|
fn physical_location(file : String, line : Int32, column : Int32) -> Json {
  {
    "artifactLocation": { "uri": Json::string(artifact_uri(file)) },
    "region": {
      "startLine": Json::Json(line),
      "startColumn": Json::Json(column),
    },
  }
}

///|
/// Produce SARIF 2.1.0 with a stable rule catalog and source locations.
/// Relative paths are kept relative, absolute paths become file URIs.
pub fn AuditReport::sarif(self : AuditReport) -> Json {
  let rules : Array[Json] = []
  let indices = Map([])
  let results : Array[Json] = []
  for item in self.findings {
    let index = indices.get_or_init(item.rule_id, fn() {
      let index = rules.length()
      let title = item.rule_id.replace_all(old="-", new=" ")
      rules.push({
        "id": Json::string(item.rule_id),
        "shortDescription": { "text": Json::string(title) },
      })
      index
    })
    let location : Json = {
      "physicalLocation": physical_location(item.file, item.line, item.column),
    }
    let related : Array[Json] = []
    for i, d in item.evidence {
      related.push({
        "id": Json::Json(i + 1),
        "message": { "text": Json::string(d.message) },
        "physicalLocation": physical_location(d.source, d.line, d.column),
      })
    }
    results.push({
      "ruleId": Json::string(item.rule_id),
      "ruleIndex": Json::Json(index),
      "level": Json::string(item.level),
      "message": { "text": Json::string(item.message) },
      "locations": [location],
      "relatedLocations": Json::array(related),
      "properties": {
        "unit": Json::string(item.unit),
        "relatedUnits": Json::Json(item.related),
      },
    })
  }
  let driver : Json = {
    "name": "moonsystemd",
    "version": "0.1.0",
    "rules": Json::array(rules),
  }
  let run : Json = {
    "tool": { "driver": driver },
    "columnKind": "utf16CodeUnits",
    "results": Json::array(results),
    "properties": {
      "units": Json::Json(self.units),
      "activations": Json::Json(self.activations),
      "layers": Json::Json(self.layers),
    },
  }
  {
    "$schema": "https://json.schemastore.org/sarif-2.1.0.json",
    "version": "2.1.0",
    "runs": [run],
  }
}
