///|
/// File content supplied by the caller. Use slash-separated paths so that
/// drop-ins can be matched to their unit without any filesystem queries.
#derive(Eq)
pub(all) struct UnitSource {
  path : String
  text : String
}

///|
/// Parse one in-memory file. Its basename identifies the unit and its
/// full path appears in diagnostics. Use `resolve_units` to apply overlays.
pub fn UnitSource::parse(self : UnitSource) -> UnitFile raise ParseError {
  parse_unit(self.text, name=self.path)
}

///|
/// Selected base and overlays in replay order, plus superseded files.
/// A zero-byte base shadows all matching overlays.
#derive(Eq, @json.ToJson)
pub struct UnitLayers {
  name : String
  base : String
  dropins : Array[String]
  shadowed : Array[String]
  masked : Bool
}

///|
/// A malformed selected fragment excludes its unit from the effective set.
/// Diagnostics are retained for reporting even when no unit could be loaded.
pub struct UnitSet {
  units : Array[UnitFile]
  diagnostics : Array[Diagnostic]
  layers : Array[UnitLayers]
}

///|
/// Check all successfully resolved units together and include parse
/// failures and layer choices. Inspect `errors` before accepting a batch.
pub fn UnitSet::audit(self : UnitSet) -> AuditReport {
  let report = audit(self.units, diagnostics=self.diagnostics)
  { ..report, layers: self.layers.copy(), }
}

///|
fn split_path(path : String) -> (String, String) {
  match path.rev_split_once("/") {
    None => ("", path)
    Some((dir, file)) => (dir.to_owned() + "/", file.to_owned())
  }
}

///|
/// The default String comparator orders by length first. Drop-in precedence
/// uses UTF-8 filename order, which has the same order as Unicode scalars.
pub fn compare_filenames(a : String, b : String) -> Int32 {
  for pair in a.iter().zip(b.iter()) {
    let (left, right) = pair
    if left != right {
      return left.to_int() - right.to_int()
    }
  }
  a.length() - b.length()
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
priv struct Sources {
  roots : Array[String]
  bases : Map[String, Array[UnitSource]]
  overlays : Map[String, Map[String, UnitSource]]
}

///|
fn group_sources(inputs : Array[UnitSource], layered : Bool) -> Sources {
  let seen = Map([])
  let roots = Map([])
  let bases = Map([])
  let overlays : Map[String, Map[String, UnitSource]] = Map([])
  for input in inputs {
    if seen.contains(input.path) {
      continue
    }
    seen[input.path] = true
    let (dir, file) = split_path(input.path)
    if dir.has_suffix(".d/") && file.has_suffix(".conf") {
      let (root, _) = split_path(dir[:dir.length() - 1].to_owned())
      if layered {
        roots[root] = true
      }
      let group = overlays.get_or_init(dir, fn() { Map([]) })
      group[file] = input
    } else {
      if layered {
        roots[dir] = true
      }
      let key = if layered { file } else { input.path }
      bases.get_or_init(key, fn() { [] }).push(input)
    }
  }
  {
    roots: if layered {
      roots.keys().to_array()
    } else {
      [""]
    },
    bases,
    overlays,
  }
}

///|
/// systemd 245 searches all name-specific directories within a root before
/// moving to the next root. Type-wide settings form a separate, final pass.
fn Sources::search_order(self : Sources, key : String) -> Array[String] {
  let dirs = layer_directories(key)
  let order = []
  for root in self.roots {
    for i = dirs.length() - 1; i > 0; i = i - 1 {
      order.push(root + dirs[i])
    }
  }
  for root in self.roots {
    order.push(root + dirs[0])
  }
  order
}

///|
fn Sources::select(
  self : Sources,
  key : String,
) -> (UnitLayers, Array[UnitSource]) {
  let bases = self.bases[key]
  let base = bases[0]
  let masked = base.text.is_empty()
  let shadowed = bases[1:].map(fn(item) { item.path })
  let selected = Map([])
  for dir in self.search_order(key) {
    if self.overlays.get(dir) is Some(group) {
      for name, input in group {
        if masked || selected.contains(name) {
          shadowed.push(input.path)
        } else {
          selected[name] = input
        }
      }
    }
  }
  let names = selected.keys().to_array()
  names.sort_by(compare_filenames)
  shadowed.sort_by(compare_filenames)
  let files = names.map(fn(name) { selected[name] })
  let layer : UnitLayers = {
    name: basename(base.path),
    base: base.path,
    masked,
    shadowed,
    dropins: files.map(fn(file) { file.path }),
  }
  (layer, files)
}

///|
/// Resolve a batch of files in memory. By default each parent directory is
/// independent. With layered=true, supply roots in descending priority.
/// Within each root the most specific name wins. Type-wide overlays
/// are searched only after all the name-specific directories.
/// The selected drop-ins are replayed in UTF-8 filename order.
pub fn resolve_units(
  inputs : Array[UnitSource],
  layered~ : Bool = false,
) -> UnitSet {
  let sources = group_sources(inputs, layered)
  let diagnostics = []
  let units = []
  let layers = []
  let cache : Map[String, UnitFile?] = Map([])
  let keys = sources.bases.keys().to_array()
  keys.sort_by(compare_filenames)
  for key in keys {
    let (layer, files) = sources.select(key)
    layers.push(layer)
    let base = sources.bases[key][0].parse() catch {
      e => {
        diagnostics.push(e.diagnostic())
        continue
      }
    }
    let overlays = []
    for input in files {
      let parsed = cache.get_or_init(input.path, fn() {
        Some(input.parse()) catch {
          e => {
            diagnostics.push(e.diagnostic())
            None
          }
        }
      })
      if parsed is Some(unit) {
        overlays.push(unit)
      }
    }
    if files.length() == overlays.length() {
      units.push(merge_dropins(base, overlays)) catch {
        e => diagnostics.push(e.diagnostic())
      }
    }
  }
  { units, diagnostics, layers, }
}
