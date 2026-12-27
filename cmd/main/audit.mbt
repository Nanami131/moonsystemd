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
fn split_path(path : String) -> (String, String) {
  match path.rev_split_once("/") {
    None => ("", path)
    Some((dir, file)) => (dir.to_owned() + "/", file.to_owned())
  }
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
/// The default String comparator orders by length first. Drop-in precedence
/// uses UTF-8 filename order, which has the same order as Unicode scalars.
fn compare_filenames(a : String, b : String) -> Int32 {
  for pair in a.iter().zip(b.iter()) {
    let (left, right) = pair
    if left != right {
      return left.to_int() - right.to_int()
    }
  }
  a.length() - b.length()
}

///|
fn queue_files(queue : Array[Job], job : Job, names : Array[String]) -> Unit {
  names.sort_by(compare_filenames)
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
  self
  .paths()
  .rev()
  .map(fn(path) { if self is Audit(_) { Inspect(path) } else { Read(path) } })
}

///|
/// Low to high specificity. For identically named drop-ins the most specific
/// directory wins, then remaining files are replayed in lexical filename order.
fn layer_directories(path : String) -> Array[String] {
  let (dir, name) = split_path(path)
  let result = []
  if name.rev_split_once(".") is Some((stem, kind)) {
    result.push(dir + "\{kind}.d/")
    let prefix = match stem.split_once("@") {
      Some((prefix, _)) => prefix
      None => stem
    }
    for i in 0..<prefix.length() {
      if prefix[i] == '-' && i + 1 < prefix.length() {
        result.push(dir + prefix[:i + 1].to_owned() + ".\{kind}.d/")
      }
    }
    if stem.split_once("@") is Some((prefix, id)) && !id.is_empty() {
      result.push(dir + "\{prefix}@.\{kind}.d/")
    }
  }
  result.push(path + ".d/")
  result
}

///|
fn audit_command(opts : Options, files : Array[Input]) -> String {
  let diagnostics = []
  let seen = Map([])
  let bases = []
  let layers : Map[String, Map[String, @sd.UnitFile]] = Map([])
  for input in files {
    if seen.contains(input.path) {
      continue
    }
    seen[input.path] = true
    let (dir, file) = split_path(input.path)
    try {
      let unit = input.parse()
      if dir.has_suffix(".d/") && file.has_suffix(".conf") {
        let group = layers.get_or_init(dir, fn() { Map([]) })
        group[file] = unit
      } else {
        bases.push(unit)
      }
    } catch {
      e => diagnostics.push(e.diagnostic())
    }
  }
  let effective = []
  for base in bases {
    let selected = Map([])
    for dir in layer_directories(base.source) {
      if layers.get(dir) is Some(group) {
        for file, unit in group {
          selected[file] = unit
        }
      }
    }
    let names = selected.keys().to_array()
    names.sort_by(compare_filenames)
    let overlays = names.map(fn(name) { selected[name] })
    effective.push(
      if overlays.is_empty() {
        base
      } else {
        @sd.merge_dropins(base, overlays)
      },
    ) catch {
      e => diagnostics.push(e.diagnostic())
    }
  }
  let report = @sd.audit(effective, diagnostics~)
  match opts.get("--format", "text") {
    "sarif" => report.sarif().stringify()
    "json" => Json::Json(report).stringify()
    _ => report.render()
  }
}
