///|
/// A unit keeps its source log for replay. The index only contains surviving
/// assignments. Accessors return copies so a caller cannot mutate the index.
pub struct UnitFile {
  name : String
  source : String
  priv blocks : Array[SectionBlock]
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
/// In systemd 245 the first nonempty Timer/Path Unit= binds the trigger.
/// A later assignment cannot redirect it, even in a drop-in.
fn binds_trigger(section : String, key : String) -> Bool {
  (section == "Timer" || section == "Path") && key == "Unit"
}

///|
fn is_listener(key : String) -> Bool {
  match key {
    "ListenStream"
    | "ListenDatagram"
    | "ListenSequentialPacket"
    | "ListenFIFO"
    | "ListenSpecial"
    | "ListenNetlink"
    | "ListenMessageQueue"
    | "ListenUSBFunction" => true
    _ => false
  }
}

///|
fn is_watch(key : String) -> Bool {
  match key {
    "PathExists"
    | "PathExistsGlob"
    | "PathChanged"
    | "PathModified"
    | "DirectoryNotEmpty" => true
    _ => false
  }
}

///|
/// Dependency directives add edges. An empty list cannot remove existing ones.
fn is_dependency(section : String, key : String) -> Bool {
  if section != "Unit" {
    return false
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
    | "PropagatesReloadTo"
    | "ReloadPropagatedFrom"
    | "JoinsNamespaceOf"
    | "PropagatesStopTo"
    | "StopPropagatedFrom" => true
    _ => false
  }
}

///|
/// Some superficially different directives share a single resettable list.
fn reset_group(section : String, key : String) -> String? {
  match section {
    "Timer" if is_timer_trigger(key) => Some("Timer")
    "Socket" if is_listener(key) => Some("Listen")
    "Unit" if key.has_prefix("Condition") => Some("Condition")
    "Unit" if key.has_prefix("Assert") => Some("Assert")
    "Path" if is_watch(key) => Some("Path")
    _ => None
  }
}

///|
fn repeats(section : String, key : String) -> Bool {
  if reset_group(section, key) is Some(_) || is_dependency(section, key) {
    return true
  }
  match key {
    "RequiresMountsFor"
    | "WantsMountsFor"
    | "Documentation"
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
  blocks : Array[SectionBlock],
  expansion : Specifiers?,
) -> UnitFile raise ParseError {
  let index : Map[String, Map[String, Array[Assignment]]] = Map([])
  let groups : Map[String, Map[String, Bool]] = Map([])
  for block in blocks {
    let section = index.get_or_init(block.name, fn() { Map([]) })
    for entry in block.entries {
      let key = entry.key
      let current = section.get_or_init(key, fn() { [] })
      if binds_trigger(entry.section, key) && !current.is_empty() {
        continue
      }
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
        if !is_dependency(entry.section, key) {
          current.clear()
        }
      } else {
        if !repeats(entry.section, key) {
          current.clear()
        }
        current.push(entry)
      }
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
  { name, source, blocks, index, expansion, }
}

///|
/// Return original assignments, including resets, in physical file order.
pub fn UnitFile::assignments(self : UnitFile) -> Array[Assignment] {
  let result = []
  for block in self.blocks {
    result.append(block.entries)
  }
  result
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
/// Copy the surviving values of one directive in application order.
/// An empty array covers both missing and cleared settings. Call `has` to
/// distinguish them or `origin` to locate a reset.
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
/// Copy the effective settings, keyed by section and directive. Scalars
/// also use arrays. Explicitly cleared directives have empty arrays.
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
  if dropins.is_empty() {
    return base
  }
  let blocks = base.blocks.copy()
  for layer in dropins {
    blocks.append(layer.blocks)
  }
  build_unit(base.name, base.source, blocks, base.expansion)
}

///|
/// Apply one in-memory overlay and return a new unit. Pass the path as
/// `source` to keep diagnostics and resets traceable. A syntax error
/// leaves the original unit unchanged.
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
  build_unit(spec.name, self.source, self.blocks, Some(spec))
}

///|
/// Encode the unit name and effective sections. Lists stay arrays.
/// A cleared scalar becomes an empty string. Use `entries` for locations.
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
    }
    // An empty member can reset sibling directives (e.g. timer triggers).
    // Emit clears before the values they must leave in place.
    for key, entries in section {
      for item in entries {
        lines.push(key + "=" + item.value)
      }
    }
  }
  lines.join("\n")
}

///|
/// Locate the raw directive that determines this setting, even if a reset
/// removed its last effective value. Includes shared list resets.
pub fn UnitFile::origin(
  self : UnitFile,
  section : String,
  key : String,
) -> Assignment? {
  if binds_trigger(section, key) {
    for block in self.blocks {
      if block.name != section {
        continue
      }
      for entry in block.entries {
        if entry.key == key && !entry.value.is_empty() {
          return Some(entry)
        }
      }
    }
  }
  let additive = is_dependency(section, key) &&
    self.get(section, key) is Some(_)
  let group = reset_group(section, key)
  for block in self.blocks.rev_iter() {
    if block.name != section {
      continue
    }
    for entry in block.entries.rev_iter() {
      if (entry.key == key && !(additive && entry.value.is_empty())) ||
        (
          entry.value.is_empty() &&
          group is Some(_) &&
          reset_group(section, entry.key) == group
        ) {
        return Some(entry)
      }
    }
  }
  None
}
