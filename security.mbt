///|
/// Exposure is a transparent offline estimate in tenths, not a PID 1 query.
/// Factors record unmet controls and explicit risk modifiers before capping.
#derive(@json.ToJson)
pub struct ExposureFactor {
  setting : String
  tenths : Int32
  reason : String
}

///|
/// Static exposure on a 0–10 scale, with lower scores indicating fewer
/// unmet controls. Sum the factors in tenths before applying the cap.
/// Two equal scores can still have different contributing settings.
#derive(@json.ToJson)
pub struct Exposure {
  exposure_score : Double
  factors : Array[ExposureFactor]
}

///|
fn UnitFile::service_value(self : UnitFile, key : String) -> String {
  self.get("Service", key).unwrap_or("")
}

///|
fn UnitFile::service_words(self : UnitFile, key : String) -> Array[String] {
  let result = []
  for entry in self.entries("Service", key) {
    result.append(unit_words(entry.value))
  }
  result
}

///|
fn UnitFile::runs_as_root(self : UnitFile) -> Bool {
  match self.service_value("User") {
    "" => !self.enabled("DynamicUser")
    "root" | "0" => true
    value => value.trim(chars="0").is_empty()
  }
}

///|
fn root_write(unit : UnitFile) -> Assignment? {
  for key in ["ReadWritePaths", "ReadWriteDirectories"] {
    for entry in unit.entries("Service", key) {
      for path in unit_words(entry.value) {
        let raw = path.trim_start(chars="-+")
        if raw.has_prefix("/") &&
          raw.split("/").all(fn(piece) { piece.is_empty() || piece == "." }) {
          return Some(entry)
        }
      }
    }
  }
  None
}

///|
fn bypass_command(unit : UnitFile) -> Assignment? {
  for
    key in [
      "ExecCondition", "ExecStartPre", "ExecStart", "ExecStartPost", "ExecStop",
      "ExecStopPost", "ExecReload",
    ] {
    for entry in unit.entries("Service", key) {
      if entry.value.trim_start(chars="-:@|").has_prefix("+") {
        return Some(entry)
      }
    }
  }
  None
}

///|
fn sensitive_capability(name : String) -> Bool {
  match name {
    "CAP_SYS_ADMIN"
    | "CAP_SYS_PTRACE"
    | "CAP_SYS_MODULE"
    | "CAP_DAC_OVERRIDE"
    | "CAP_DAC_READ_SEARCH"
    | "CAP_NET_ADMIN"
    | "CAP_SETUID"
    | "CAP_SETGID"
    | "CAP_SYS_RAWIO"
    | "CAP_SYS_BOOT"
    | "CAP_SYS_TIME"
    | "CAP_NET_RAW"
    | "CAP_SYS_CHROOT"
    | "CAP_SYSLOG"
    | "CAP_BPF"
    | "CAP_SETPCAP" => true
    _ => false
  }
}

///|
fn capability_cost(unit : UnitFile) -> Int32 {
  if !unit.has("Service", "CapabilityBoundingSet") {
    return 12
  }
  let entries = unit.entries("Service", "CapabilityBoundingSet")
  if entries.is_empty() {
    return 0
  }
  let blocked = Map([])
  let granted = Map([])
  for entry in entries {
    let inverted = entry.value.has_prefix("~")
    if entry.value == "~" {
      return 12
    }
    for cap in unit_words(entry.value.trim_start(chars="~").to_owned()) {
      if inverted {
        blocked[cap] = true
      } else {
        granted[cap] = true
      }
    }
  }
  if !blocked.is_empty() {
    // A deny-list still leaves every unmentioned capability available.
    return if blocked.contains("CAP_SYS_ADMIN") &&
      !granted.contains("CAP_SYS_ADMIN") {
      9
    } else {
      11
    }
  }
  if granted.contains("CAP_SYS_ADMIN") {
    return 10
  }
  if granted.keys().any(sensitive_capability) {
    return 7
  }
  2
}

///|
fn address_family_cost(unit : UnitFile) -> Int32 {
  let words = unit.service_words("RestrictAddressFamilies")
  if words.is_empty() {
    return 2
  }
  if words.any(fn(w) { w.has_prefix("~") }) {
    return 1
  }
  if words.any(fn(w) { w == "AF_INET" || w == "AF_INET6" || w == "AF_PACKET" }) {
    return 1
  }
  0
}

///|
fn network_cost(unit : UnitFile) -> Int32 {
  if unit.enabled("PrivateNetwork") {
    return 0
  }
  let denied = unit.service_words("IPAddressDeny")
  if denied.contains("any") ||
    (denied.contains("0.0.0.0/0") && denied.contains("::/0")) {
    let allowed = unit.service_words("IPAddressAllow")
    if allowed.contains("any") {
      return 4
    }
    return if allowed.is_empty() { 0 } else { 1 }
  }
  4
}

///|
fn syscall_cost(unit : UnitFile) -> Int32 {
  let filters = unit.service_words("SystemCallFilter")
  if filters.is_empty() {
    return 3
  }
  if filters[0].has_prefix("~") {
    return 2
  }
  if filters.contains("@privileged") || filters.contains("@mount") {
    return 1
  }
  0
}

///|
/// Baseline weights sum to 100 tenths. Each tuple is an independent
/// boolean sandbox control with a short explanation of the remaining risk.
let boolean_controls : Array[(String, Int32, String)] = [
  ("PrivateTmp", 4, "Temporary directories are shared"),
  ("PrivateDevices", 5, "Host devices may be visible"),
  ("ProtectKernelTunables", 4, "Kernel settings are not isolated"),
  ("ProtectKernelModules", 4, "Kernel module operations are not isolated"),
  ("ProtectControlGroups", 4, "The cgroup hierarchy is not protected"),
  ("ProtectKernelLogs", 2, "Kernel logs are not isolated"),
  ("RestrictSUIDSGID", 2, "Set-ID file creation is not restricted"),
  ("LockPersonality", 2, "The execution personality is not locked"),
  ("MemoryDenyWriteExecute", 3, "Writable executable memory is not restricted"),
  ("RestrictRealtime", 2, "Real-time scheduling is not restricted"),
]

///|
/// Score a system service using only its effective configuration. A lower
/// number means fewer exposed controls. The estimate omits kernel
/// capabilities, manager defaults or the effective identity of a running PID.
pub fn assess_security(unit : UnitFile) -> Exposure {
  let factors = []
  fn add(setting : String, tenths : Int32, reason : String) -> Unit {
    if tenths > 0 {
      factors.push(ExposureFactor::{ setting, tenths, reason, })
    }
  }
  let dynamic = unit.enabled("DynamicUser")
  if unit.runs_as_root() {
    add("User", 18, "Service defaults to or explicitly selects root")
  }
  if !dynamic && !unit.enabled("NoNewPrivileges") {
    add(
      "NoNewPrivileges", 10, "Privilege gains through exec are not explicitly blocked",
    )
  }
  add(
    "CapabilityBoundingSet",
    capability_cost(unit),
    "Capability bounding set is not empty or is unrestricted",
  )
  let system = match unit.service_value("ProtectSystem").to_lower() {
    "strict" => 0
    "full" => 3
    other => if dynamic { 0 } else if yes(other) { 5 } else { 10 }
  }
  add("ProtectSystem", system, "System paths are not fully read-only")
  let home = match unit.service_value("ProtectHome").to_lower() {
    "tmpfs" => 0
    "read-only" => 2
    other => if yes(other) { 0 } else if dynamic { 2 } else { 5 }
  }
  add("ProtectHome", home, "Home directories may be accessible")
  for control in boolean_controls {
    let (key, points, reason) = control
    if dynamic && (key == "PrivateTmp" || key == "RestrictSUIDSGID") {
      continue
    }
    if key == "PrivateTmp" && unit.service_value(key) == "disconnected" {
      continue
    }
    if !unit.enabled(key) {
      add(key, points, reason)
    }
  }
  let namespaces = unit.service_value("RestrictNamespaces")
  if !yes(namespaces) {
    add(
      "RestrictNamespaces",
      if namespaces.is_empty() ||
        ["no", "false", "0", "off"].contains(namespaces) {
        3
      } else {
        1
      },
      "Namespace creation may be available",
    )
  }
  add(
    "PrivateNetwork",
    network_cost(unit),
    "Host networking is not isolated or fully denied",
  )
  add(
    "RestrictAddressFamilies",
    address_family_cost(unit),
    "Socket families are unrestricted or include network access",
  )
  add(
    "SystemCallFilter",
    syscall_cost(unit),
    "System call allow-list is missing or broad",
  )
  if unit.service_words("SystemCallArchitectures") != ["native"] {
    add("SystemCallArchitectures", 1, "Other system call ABIs may be available")
  }
  if root_write(unit) is Some(_) {
    add("ReadWritePaths", 15, "An explicit exception allows writes at /")
  }
  if unit.service_words("AmbientCapabilities").any(sensitive_capability) {
    add(
      "AmbientCapabilities", 8, "Sensitive ambient capabilities are requested",
    )
  }
  if bypass_command(unit) is Some(_) {
    add(
      "ExecStart", 12, "A '+' command bypasses configured privilege restrictions",
    )
  }
  let total = factors.fold(init=0, fn(n, f) { n + f.tenths })
  {
    exposure_score: if total >= 100 {
      10.0
    } else {
      total.to_double() / 10.0
    },
    factors,
  }
}

///|
fn security_findings(unit : UnitFile, findings : Array[Finding]) -> Unit {
  if unit.runs_as_root() {
    findings.push(
      unit.finding(
        "root-user",
        "warning",
        "Service runs as root. Use User= or DynamicUser=yes when possible.",
        at?=unit.origin("Service", "User"),
      ),
    )
  }
  if root_write(unit) is Some(at) {
    findings.push(
      unit.finding(
        "writable-root",
        "error",
        "ReadWritePaths=/ allows writes across the root filesystem. Limit the exception to the service's data directory.",
        at~,
      ),
    )
  }
  if bypass_command(unit) is Some(at) {
    findings.push(
      unit.finding(
        "privileged-command",
        "warning",
        "The '+' prefix on \{at.key}= bypasses User= and capability restrictions.",
        at~,
      ),
    )
  }
  if !unit.enabled("DynamicUser") && !unit.enabled("NoNewPrivileges") {
    findings.push(
      unit.finding(
        "no-new-privileges",
        "warning",
        "NoNewPrivileges=yes is not set. Review whether exec may gain privileges.",
        at?=unit.origin("Service", "NoNewPrivileges"),
      ),
    )
  }
  if capability_cost(unit) >= 10 {
    findings.push(
      unit.finding(
        "broad-capabilities",
        "warning",
        "CapabilityBoundingSet= is unrestricted or permits CAP_SYS_ADMIN. Retain only required capabilities.",
        at?=unit.origin("Service", "CapabilityBoundingSet"),
      ),
    )
  }
  for item in unit.entries("Service", "AmbientCapabilities") {
    if unit_words(item.value).any(sensitive_capability) {
      findings.push(
        unit.finding(
          "ambient-capabilities",
          "warning",
          "Sensitive AmbientCapabilities= are passed to child programs.",
          at=item,
        ),
      )
    }
  }
}
