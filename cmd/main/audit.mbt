///|
let unit_types : ReadOnlyArray[String] = [
  "service", "timer", "socket", "target", "mount", "automount", "swap", "path", "slice",
  "scope", "device",
]

///|
fn is_unit_name(name : String) -> Bool {
  name.rev_split_once(".") is Some((stem, kind)) &&
  !stem.is_empty() &&
  unit_types.contains(kind.to_owned())
}

///|
/// Scan the unit directory and its drop-in directories only. In particular,
/// do not follow *.wants or *.requires alias farms as additional units.
priv enum Job {
  Inspect(String)
  Dropins(String)
  Read(String)
}

///|
fn Job::path(self : Job) -> String {
  match self {
    Inspect(path) | Dropins(path) | Read(path) => path
  }
}

///|
fn queue_files(queue : Array[Job], job : Job, names : Array[String]) -> Unit {
  names.sort_by(@sd.compare_filenames)
  let dir = job.path().trim_end(chars="/").to_owned() + "/"
  for name in names.rev_iter() {
    if name.has_prefix(".") || name.contains("/") {
      continue
    }
    if job is Dropins(_) {
      if name.has_suffix(".conf") {
        queue.push(Read(dir + name))
      }
    } else if is_unit_name(name) {
      queue.push(Read(dir + name))
    } else if name.strip_suffix(".d") is Some(stem) &&
      (is_unit_name(stem.to_owned()) || unit_types.contains(stem.to_owned())) {
      queue.push(Dropins(dir + name))
    }
  }
}

///|
fn Command::jobs(self : Command) -> Array[Job] {
  match self {
    Diff(opts) => [Inspect(opts.positional[1])]
    Audit(opts) | Timers(opts) =>
      opts.positional.rev().map(fn(path) { Inspect(path) })
    _ => self.paths().rev().map(fn(path) { Read(path) })
  }
}

///|
fn Command::previous(self : Command) -> Array[Job] {
  match self {
    Diff(opts) => [Inspect(opts.positional[0])]
    _ => []
  }
}

///|
fn audit_command(opts : Options, files : Array[Input]) -> Output {
  let set = @sd.resolve_units(files, layered=opts.values.contains("--layered"))
  let report = set.audit()
  let text = match opts.get("--format", "text") {
    "sarif" => report.sarif().stringify()
    "json" => Json::Json(report).stringify()
    _ => report.render()
  }
  let rejected = match opts.get("--fail-on", "never") {
    "error" => report.errors > 0
    "warning" => report.errors > 0 || report.warnings > 0
    _ => false
  }
  { text, rejected, }
}

///|
fn snapshot(
  files : Array[Input],
  layered~ : Bool = false,
) -> Array[@sd.UnitFile] raise @sd.ParseError {
  let { units, diagnostics, .. } = @sd.resolve_units(files, layered~)
  if diagnostics.get(0) is Some(d) {
    raise @sd.Invalid(d)
  }
  units
}

///|
fn diff_command(
  opts : Options,
  previous : Array[Input],
  files : Array[Input],
) -> Output raise @sd.ParseError {
  let delta = @sd.diff(snapshot(previous), snapshot(files))
  let text = if opts.get("--format", "text") == "json" {
    Json::Json(delta).stringify()
  } else {
    delta.render()
  }
  let rejected = match opts.get("--fail-on", "never") {
    "regression" => delta.has_regression()
    "change" =>
      !delta.changes.is_empty() ||
      !delta.introduced.is_empty() ||
      !delta.resolved.is_empty()
    _ => false
  }
  { text, rejected, }
}
