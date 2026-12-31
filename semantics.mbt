///|
/// A diagnostic tied to the effective assignment (including a drop-in).
/// Level uses SARIF vocabulary: error, warning, note.
#derive(@json.ToJson)
pub struct Finding {
  rule_id : String
  level : String
  unit : String
  file : String
  line : Int32
  column : Int32
  message : String
  related : Array[String]
  evidence : Array[Diagnostic]
}

///|
fn UnitFile::finding(
  self : UnitFile,
  rule_id : String,
  level : String,
  message : String,
  at? : Assignment,
  related~ : Array[String] = [],
  evidence~ : Array[Diagnostic] = [],
) -> Finding {
  let (file, line, column) = match at {
    Some(entry) => (entry.source, entry.line, entry.column)
    None => (self.source, 1, 1)
  }
  {
    rule_id,
    level,
    unit: self.name,
    file,
    line,
    column,
    message,
    related,
    evidence,
  }
}

///|
fn Assignment::evidence(self : Assignment, message : String) -> Diagnostic {
  { source: self.source, line: self.line, column: self.column, message, }
}

///|
fn UnitFile::location(
  self : UnitFile,
  message : String,
  at? : Assignment,
) -> Diagnostic {
  match at {
    Some(entry) => entry.evidence(message)
    None => { source: self.source, line: 1, column: 1, message, }
  }
}

///|
fn UnitFile::last(
  self : UnitFile,
  section : String,
  key : String,
) -> Assignment? {
  guard self.index.get(section) is Some(keys) && keys.get(key) is Some(entries) else {
    return None
  }
  entries.last()
}

///|
/// Split lists without treating shell metacharacters or $variables as code.
/// Keep unit-name escapes such as \x2d intact for dependency resolution.
fn unit_words(value : String) -> Array[String] {
  let words = []
  let buf = StringBuilder()
  let mut quote = None
  let mut escape = false
  for ch in value {
    if escape {
      if ch != '\\' && ch != '\'' && ch != '"' && !ch.is_ascii_whitespace() {
        buf.write_char('\\')
      }
      buf.write_char(ch)
      escape = false
    } else if ch == '\\' {
      escape = true
    } else if quote is Some(end) {
      if ch == end {
        quote = None
      } else {
        buf.write_char(ch)
      }
    } else if ch == '\'' || ch == '"' {
      quote = Some(ch)
    } else if ch.is_ascii_whitespace() {
      if !buf.is_empty() {
        words.push(buf.to_string())
        buf.reset()
      }
    } else {
      buf.write_char(ch)
    }
  }
  if escape {
    buf.write_char('\\')
  }
  if !buf.is_empty() {
    words.push(buf.to_string())
  }
  words
}

///|
/// Resolve explicit Environment= assignments, with later values winning.
/// Does not read EnvironmentFile= or inspect the host environment.
pub fn UnitFile::environment(self : UnitFile) -> Map[String, String] {
  let result = Map([])
  for entry in self.entries("Service", "Environment") {
    for word in unit_words(entry.value) {
      if word.split_once("=") is Some((k, v)) && !k.is_empty() {
        result[k.to_owned()] = v.to_owned()
      }
    }
  }
  for entry in self.entries("Service", "UnsetEnvironment") {
    for word in unit_words(entry.value) {
      if word.split_once("=") is Some((k, v)) {
        if result.get(k.to_owned()) == Some(v.to_owned()) {
          result.remove(k.to_owned())
        }
      } else {
        result.remove(word)
      }
    }
  }
  result
}

///|
fn yes(value : String) -> Bool {
  match value.to_lower() {
    "1" | "yes" | "true" | "on" | "y" | "t" => true
    _ => false
  }
}

///|
fn UnitFile::enabled(self : UnitFile, key : String) -> Bool {
  yes(self.get("Service", key).unwrap_or(""))
}

///|
/// systemd recognizes a standalone, unquoted semicolon as a command
/// separator. Quoted arguments, shell snippets and \; stay within one command.
fn command_count(value : String) -> Int32 {
  let mut quoted : UInt16? = None
  let mut escape = false
  let mut count = 1
  for i in 0..<value.length() {
    let c = value[i]
    if escape {
      escape = false
      continue
    }
    if c == '\\' {
      escape = true
      continue
    }
    if quoted is Some(end) {
      if c == end {
        quoted = None
      }
    } else if c == '"' || c == '\'' {
      quoted = Some(c)
    } else if c == ';' &&
      i > 0 &&
      i + 1 < value.length() &&
      is_space(value[i - 1]) &&
      is_space(value[i + 1]) {
      count += 1
    }
  }
  count
}

///|
/// A manager action such as systemd-reboot.service may have no process.
fn UnitFile::action_only(self : UnitFile) -> Bool {
  if self.get("Service", "ExecStart") is Some(_) ||
    self.get("Service", "ExecStop") is Some(_) {
    return false
  }
  match self.get("Unit", "SuccessAction").unwrap_or("") {
    "reboot"
    | "reboot-force"
    | "reboot-immediate"
    | "poweroff"
    | "poweroff-force"
    | "poweroff-immediate"
    | "exit"
    | "exit-force"
    | "halt"
    | "halt-force"
    | "halt-immediate"
    | "kexec"
    | "kexec-force"
    | "kexec-immediate" => true
    _ => false
  }
}

///|
fn check_service(unit : UnitFile, findings : Array[Finding]) -> Unit {
  let starts = unit.entries("Service", "ExecStart")
  let default_type = if starts.is_empty() {
    "oneshot"
  } else if unit.has("Service", "BusName") {
    "dbus"
  } else {
    "simple"
  }
  let kind = unit.get("Service", "Type").unwrap_or(default_type)
  match kind {
    "simple"
    | "forking"
    | "oneshot"
    | "dbus"
    | "notify"
    | "notify-reload"
    | "idle"
    | "exec" => ()
    _ =>
      findings.push(
        unit.finding(
          "invalid-service-type",
          "error",
          "Unknown service Type=\{kind}",
          at?=unit.last("Service", "Type"),
        ),
      )
  }
  if starts.is_empty() &&
    !unit.action_only() &&
    !(kind == "oneshot" &&
    unit.enabled("RemainAfterExit") &&
    unit.get("Service", "ExecStop") is Some(_)) {
    findings.push(
      unit.finding(
        "missing-exec-start",
        "error",
        "Service has no effective ExecStart= command",
        at?=unit.origin("Service", "ExecStart"),
      ),
    )
  }
  if kind != "oneshot" {
    let mut count = 0
    for start in starts {
      count += command_count(start.value)
      if count > 1 {
        findings.push(
          unit.finding(
            "multiple-exec-start",
            "error",
            "Multiple ExecStart= commands for Type=\{kind}. Only Type=oneshot allows more than one. Clear ExecStart= before replacing it in a drop-in.",
            at=start,
            evidence=if start == starts[0] {
              []
            } else {
              [starts[0].evidence("First effective ExecStart= command")]
            },
          ),
        )
        break
      }
    }
  } else if unit.get("Service", "Restart")
    is Some("always" | "on-success" as mode) {
    findings.push(
      unit.finding(
        "oneshot-restart",
        "error",
        "Type=oneshot cannot use Restart=\{mode}",
        at?=unit.last("Service", "Restart"),
      ),
    )
  }
  if kind == "dbus" && unit.get("Service", "BusName") is None {
    findings.push(
      unit.finding(
        "missing-bus-name",
        "error",
        "Type=dbus requires BusName=",
        at?=unit.last("Service", "Type"),
      ),
    )
  }
  if unit.last("Service", "Restart") is Some(entry) {
    match entry.value {
      "no"
      | "on-success"
      | "on-failure"
      | "on-abnormal"
      | "on-watchdog"
      | "on-abort"
      | "always" => ()
      _ =>
        findings.push(
          unit.finding(
            "invalid-restart",
            "error",
            "Invalid Restart= policy",
            at=entry,
          ),
        )
    }
  }
}

///|
fn duration_key(key : String) -> Bool {
  match key {
    "OnActiveSec"
    | "OnBootSec"
    | "OnStartupSec"
    | "OnUnitActiveSec"
    | "OnUnitInactiveSec"
    | "AccuracySec"
    | "RandomizedDelaySec"
    | "RandomizedOffsetSec"
    | "RestartSec"
    | "RestartMaxDelaySec"
    | "TimeoutSec"
    | "TimeoutStartSec"
    | "TimeoutStopSec"
    | "TimeoutAbortSec"
    | "RuntimeMaxSec"
    | "RuntimeRandomizedExtraSec"
    | "WatchdogSec"
    | "StartLimitInterval"
    | "StartLimitIntervalSec"
    | "JobTimeoutSec"
    | "JobRunningTimeoutSec"
    | "KeepAliveTimeSec"
    | "KeepAliveIntervalSec"
    | "DeferAcceptSec"
    | "TriggerLimitIntervalSec"
    | "PollLimitIntervalSec"
    | "TimeoutIdleSec"
    | "LogRateLimitIntervalSec"
    | "ReloadSignalTimeoutSec" => true
    _ => false
  }
}

///|
fn mode_valid(key : String, value : String) -> Bool {
  match key {
    "BindIPv6Only" => bind_mode(value) is Some(_)
    "ReusePort"
    | "PrivateTmp"
    | "ProtectSystem"
    | "ProtectHome"
    | "PrivateDevices"
    | "ProtectKernelTunables"
    | "ProtectKernelLogs"
    | "ProtectKernelModules"
    | "NoNewPrivileges"
    | "LockPersonality"
    | "PrivateNetwork"
    | "DynamicUser"
    | "MemoryDenyWriteExecute"
    | "RestrictRealtime"
    | "RestrictSUIDSGID"
    | "DefaultDependencies"
    | "AllowIsolate"
    | "RemainAfterExit"
    | "MakeDirectory"
    | "Accept"
    | "Persistent"
    | "WakeSystem"
    | "OnClockChange"
    | "OnTimezoneChange" =>
      match value.to_lower() {
        "1"
        | "yes"
        | "on"
        | "true"
        | "y"
        | "t"
        | "0"
        | "no"
        | "off"
        | "false"
        | "n"
        | "f" => true
        "full" | "strict" => key == "ProtectSystem"
        "read-only" | "tmpfs" => key == "ProtectHome"
        "disconnected" => key == "PrivateTmp"
        _ => false
      }
    _ => true
  }
}

///|
let before_epoch : UtcTime = {
  year: 1969,
  month: 12,
  day: 31,
  hour: 23,
  minute: 59,
  second: 59,
  microsecond: 999999,
}

///|
fn check_settings(unit : UnitFile, findings : Array[Finding]) -> Unit {
  let added = Map([])
  for block in unit.blocks {
    if block.name != "Unit" {
      continue
    }
    for item in block.entries {
      if !is_dependency(block.name, item.key) {
        continue
      }
      if !item.value.is_empty() {
        added[item.key] = true
      } else if added.contains(item.key) {
        findings.push(
          unit.finding(
            "ineffective-dependency-reset",
            "warning",
            "Empty \{item.key}= cannot remove dependencies. Replace the full unit to remove an edge.",
            at=item,
          ),
        )
      }
    }
  }
  let mut triggers = 0
  for section, settings in unit.index {
    if section.has_prefix("X-") {
      continue
    }
    for key, entries in settings {
      if entries.last() is Some(item) && !mode_valid(key, item.value) {
        findings.push(
          unit.finding(
            "invalid-setting",
            "error",
            "Invalid boolean or mode for " + key + "=",
            at=item,
          ),
        )
      }
      if section == "Timer" && is_timer_trigger(key) {
        triggers += entries.length()
      }
      if section == "Timer" && key == "OnCalendar" {
        for item in entries {
          try {
            let cal = parse_calendar(item.value)
            if cal.next(before_epoch) is None {
              findings.push(
                unit.finding(
                  "calendar-never",
                  "warning",
                  "OnCalendar= cannot match any date in 1970..2199",
                  at=item,
                ),
              )
            }
          } catch {
            e =>
              findings.push(
                unit.finding(
                  "invalid-on-calendar",
                  "error",
                  "Invalid OnCalendar=: " + e.diagnostic().message,
                  at=item,
                ),
              )
          }
        }
      } else if duration_key(key) {
        for item in entries {
          ignore(parse_timespan(item.value)) catch {
            e =>
              findings.push(
                unit.finding(
                  "invalid-timespan",
                  "error",
                  "Invalid TimeSpan in \{key}=: " + e.diagnostic().message,
                  at=item,
                ),
              )
          }
        }
      }
    }
  }
  if unit.name.has_suffix(".timer") &&
    triggers == 0 &&
    !yes(unit.get("Timer", "OnClockChange").unwrap_or("")) &&
    !yes(unit.get("Timer", "OnTimezoneChange").unwrap_or("")) {
    findings.push(
      unit.finding(
        "missing-timer-trigger",
        "error",
        "Timer has no OnCalendar= or monotonic trigger",
        at?=unit.origin("Timer", "OnCalendar"),
      ),
    )
  }
}
