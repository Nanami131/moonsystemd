///|
/// A unit keeps its source log for replay. The index only contains surviving
/// assignments. Accessors return copies so a caller cannot mutate the index.
pub struct UnitFile {
  name : String
  source : String
  priv headers : Array[String]
  priv log : Array[Assignment]
  priv index : Map[String, Map[String, Array[Assignment]]]
  priv expansion : Specifiers?
}

///|
fn is_timer_trigger(key : String) -> Bool {
  match key {
    "OnActiveSec"
    | "OnBootSec"
    | "OnStartupSec"
    | "OnUnitActiveSec"
    | "OnUnitInactiveSec"
    | "OnCalendar" => true
    _ => false
  }
}

///|
/// Some superficially different directives share a single resettable list.
fn reset_group(section : String, key : String) -> String? {
  match section {
    "Timer" if is_timer_trigger(key) => Some("Timer")
    "Socket" if key.has_prefix("Listen") => Some("Listen")
    "Unit" if key.has_prefix("Condition") => Some("Condition")
    "Unit" if key.has_prefix("Assert") => Some("Assert")
    "Path" if key.has_prefix("Path") || key == "DirectoryNotEmpty" =>
      Some("Path")
    _ => None
  }
}

///|
fn repeats(section : String, key : String) -> Bool {
  if reset_group(section, key) is Some(_) {
    return true
  }
  match key {
    "After"
    | "Before"
    | "Requires"
    | "Requisite"
    | "Wants"
    | "Upholds"
    | "BindsTo"
    | "PartOf"
    | "Conflicts"
    | "OnFailure"
    | "OnSuccess"
    | "RequiresMountsFor"
    | "WantsMountsFor"
    | "Documentation"
    | "PropagatesReloadTo"
    | "ReloadPropagatedFrom"
    | "JoinsNamespaceOf"
    | "PropagatesStopTo"
    | "StopPropagatedFrom"
    | "Alias"
    | "Also"
    | "WantedBy"
    | "RequiredBy"
    | "UpheldBy"
    | "ExecCondition"
    | "ExecStart"
    | "ExecStartPre"
    | "ExecStartPost"
    | "ExecStop"
    | "ExecStopPre"
    | "ExecStopPost"
    | "ExecReload"
    | "Environment"
    | "EnvironmentFile"
    | "PassEnvironment"
    | "UnsetEnvironment"
    | "SupplementaryGroups"
    | "Sockets"
    | "SuccessExitStatus"
    | "RestartPreventExitStatus"
    | "RestartForceExitStatus"
    | "CapabilityBoundingSet"
    | "AmbientCapabilities"
    | "RestrictAddressFamilies"
    | "SystemCallFilter"
    | "SystemCallArchitectures"
    | "SystemCallLog"
    | "ReadWritePaths"
    | "ReadOnlyPaths"
    | "InaccessiblePaths"
    | "ReadWriteDirectories"
    | "ReadOnlyDirectories"
    | "InaccessibleDirectories"
    | "ExecPaths"
    | "NoExecPaths"
    | "BindPaths"
    | "BindReadOnlyPaths"
    | "TemporaryFileSystem"
    | "DeviceAllow"
    | "IPAddressAllow"
    | "IPAddressDeny"
    | "RuntimeDirectory"
    | "StateDirectory"
    | "CacheDirectory"
    | "LogsDirectory"
    | "ConfigurationDirectory"
    | "LoadCredential"
    | "LoadCredentialEncrypted"
    | "SetCredential"
    | "SetCredentialEncrypted"
    | "ImportCredential"
    | "LogExtraFields"
    | "Symlinks"
    | "SocketBindAllow"
    | "SocketBindDeny"
    | "ExtensionImages"
    | "MountImages"
    | "RestrictFileSystems"
    | "ExecSearchPath"
    | "OpenFile" => true
    _ => false
  }
}

///|
fn build_unit(
  name : String,
  source : String,
  headers : Array[String],
  log : Array[Assignment],
  expansion : Specifiers?,
) -> UnitFile raise ParseError {
  let index : Map[String, Map[String, Array[Assignment]]] = Map([])
  for section in headers {
    if !index.contains(section) {
      index[section] = Map([])
    }
  }
  let groups : Map[String, Map[String, Bool]] = Map([])
  for entry in log {
    let section = index[entry.section]
    let key = entry.key
    let current = section.get_or_init(key, fn() { [] })
    if reset_group(entry.section, key) is Some(group) {
      let related = groups.get_or_init(group, fn() { Map([]) })
      if entry.value.is_empty() {
        for sibling in related.keys() {
          section[sibling].clear()
        }
        related.clear()
      } else {
        related[key] = true
      }
    }
    if entry.value.is_empty() {
      current.clear()
    } else {
      if !repeats(entry.section, key) {
        current.clear()
      }
      current.push(entry)
    }
  }
  if expansion is Some(spec) {
    let mut budget = 16777216
    for section in index.values() {
      for survivors in section.values() {
        for i, entry in survivors {
          let value = spec.expand(entry.value, entry.source, entry.line)
          budget -= value.length()
          if budget < 0 {
            unit_error(
              entry.source,
              entry.line,
              entry.column,
              "expanded unit exceeds 16 Mi code units",
            )
          }
          survivors[i] = { ..entry, value, }
        }
      }
    }
  }
  { name, source, headers, log, index, expansion, }
}

///|
/// Return original assignments, including resets, in physical file order.
pub fn UnitFile::assignments(self : UnitFile) -> Array[Assignment] {
  self.log.copy()
}

///|
/// Effective assignments retain their individual source paths and positions.
pub fn UnitFile::entries(
  self : UnitFile,
  section : String,
  key : String,
) -> Array[Assignment] {
  guard self.index.get(section) is Some(keys) && keys.get(key) is Some(entries) else {
    return []
  }
  entries.copy()
}

///|
/// Distinguish an explicit empty assignment (e.g. CapabilityBoundingSet=)
/// from a missing setting.
pub fn UnitFile::has(self : UnitFile, section : String, key : String) -> Bool {
  self.index.get(section) is Some(keys) && keys.contains(key)
}

///|
pub fn UnitFile::values(
  self : UnitFile,
  section : String,
  key : String,
) -> Array[String] {
  self.entries(section, key).map(fn(d) { d.value })
}

///|
/// Last effective value. Cleared and absent directives both return None.
pub fn UnitFile::get(
  self : UnitFile,
  section : String,
  key : String,
) -> String? {
  guard self.index.get(section) is Some(keys) &&
    keys.get(key) is Some(entries) &&
    entries.last() is Some(entry) else {
    return None
  }
  Some(entry.value)
}

///|
pub fn UnitFile::sections(
  self : UnitFile,
) -> Map[String, Map[String, Array[String]]] {
  let result = Map([])
  for name, section in self.index {
    let values = Map([])
    for key, items in section {
      values[key] = items.map(fn(d) { d.value })
    }
    result[name] = values
  }
  result
}

///|
/// Replay the raw assignments of all overlays in the caller's order. The
/// first assignment of an overlay may be a reset that its own index erased.
pub fn merge_dropins(
  base : UnitFile,
  dropins : Array[UnitFile],
) -> UnitFile raise ParseError {
  let headers = base.headers.copy()
  let log = base.log.copy()
  for layer in dropins {
    headers.append(layer.headers)
    log.append(layer.log)
  }
  build_unit(base.name, base.source, headers, log, base.expansion)
}

///|
pub fn UnitFile::with_dropin(
  self : UnitFile,
  text : String,
  source~ : String = "override.conf",
) -> UnitFile raise ParseError {
  merge_dropins(self, [parse_unit(text, name=source)])
}

///|
/// Rebuild from the unexpanded log, so repeated instantiation or merging
/// after expansion cannot turn a literal %%i into an instance name.
pub fn UnitFile::instantiate(
  self : UnitFile,
  instance : String,
) -> UnitFile raise ParseError {
  let spec = specifiers(self.name, Some(instance))
  build_unit(spec.name, self.source, self.headers, self.log, Some(spec))
}

///|
pub impl @json.ToJson for UnitFile with fn to_json(self) {
  let sections = Map([])
  for name, section in self.index {
    let values = Map([])
    for key, entries in section {
      values[key] = if repeats(name, key) {
        Json::array(entries.map(fn(d) { Json::string(d.value) }))
      } else if entries.last() is Some(item) {
        Json::string(item.value)
      } else {
        Json::string("")
      }
    }
    sections[name] = Json::object(values)
  }
  { "name": Json::string(self.name), "sections": Json::object(sections) }
}

///|
/// Render effective values in a compact INI-style view.
pub fn UnitFile::render(self : UnitFile) -> String {
  let lines = []
  for name, section in self.index {
    if !lines.is_empty() {
      lines.push("")
    }
    lines.push("[\{name}]")
    for key, entries in section {
      if entries.is_empty() {
        lines.push(key + "=")
      }
      for item in entries {
        lines.push(key + "=" + item.value)
      }
    }
  }
  lines.join("\n")
}
