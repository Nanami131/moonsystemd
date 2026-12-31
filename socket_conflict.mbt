///|
/// A bare port is an IPv6 wildcard. Its IPv4 footprint depends on
/// BindIPv6Only= and, in default mode, the host's bindv6only sysctl.
priv enum Stack {
  SingleFamily
  Both
  HostDefault
}

///|
fn bind_mode(mode : String) -> Stack? {
  match mode {
    "ipv6-only" => Some(SingleFamily)
    "both" => Some(Both)
    "default" => Some(HostDefault)
    _ if yes(mode) => Some(SingleFamily)
    _ =>
      match mode.to_lower() {
        "0" | "no" | "off" | "false" | "n" | "f" => Some(Both)
        _ => None
      }
  }
}

///|
priv struct Binding {
  unit : UnitFile
  entry : Assignment
  space : String
  host : String
  device : String
  reuse : Bool
  stack : Stack
}

///|
fn ipv4_key(a : Int32, b : Int32) -> String {
  if a == 0 && b == 0 {
    ""
  } else {
    "\{a}:\{b}"
  }
}

///|
fn bindings(
  unit : UnitFile,
  entry : Assignment,
  address : ListenAddress,
  errors : Array[Finding],
) -> Array[Binding] {
  let base : Binding = {
    unit,
    entry,
    space: "",
    host: "",
    device: "",
    reuse: false,
    stack: SingleFamily,
  }
  let device = unit.reference(unit.get("Socket", "BindToDevice").unwrap_or(""))
  let reuse = yes(unit.get("Socket", "ReusePort").unwrap_or(""))
  let net = { ..base, device, reuse, }
  let protocol = if entry.key == "ListenStream" { "tcp" } else { "udp" }
  match address {
    Path(path) => [{ ..base, space: "unix", host: path, }]
    Abstract(name) => [{ ..base, space: entry.key, host: name, }]
    _ if device.contains("%") || unit.get("Socket", "SocketProtocol") is Some(_) =>
      []
    IPv4(a, b, port) =>
      [{ ..net, space: "\{protocol}4:\{port}", host: ipv4_key(a, b), }]
    IPv6(words, port) => {
      let mode = unit.get("Socket", "BindIPv6Only").unwrap_or("default")
      let stack = bind_mode(mode).unwrap_or(HostDefault)
      let v4 = { ..net, space: "\{protocol}4:\{port}", stack, }
      if words is [0, 0, 0, 0, 0, 65535, a, b] {
        if stack is SingleFamily {
          errors.push(
            unit.finding(
              "ipv4-mapped-v6-only",
              "error",
              "IPv4-mapped address \{entry.value} cannot bind with BindIPv6Only=ipv6-only.",
              at=entry,
              evidence=[
                unit
                .last("Socket", "BindIPv6Only")
                .unwrap()
                .evidence("IPv6-only socket"),
              ],
            ),
          )
          return []
        }
        return [{ ..v4, host: ipv4_key(a, b), }]
      }
      let v6 = { ..net, space: "\{protocol}6:\{port}", }
      if words.all(fn(n) { n == 0 }) {
        if stack is SingleFamily {
          [v6]
        } else {
          [v6, v4]
        }
      } else {
        [{ ..v6, host: words.map(fn(n) { n.to_string() }).join(":"), }]
      }
    }
  }
}

///|
/// None indexes all values in a dimension. Some("") indexes only wildcards.
/// This lets either a concrete or wildcard listener arrive first.
#derive(Hash, Eq)
priv struct BindKey {
  space : String
  host : String?
  device : String?
  reuse : Bool
}

///|
fn overlaps(value : String) -> Array[String?] {
  if value.is_empty() {
    [None]
  } else {
    [Some(value), Some("")]
  }
}

///|
/// Keep one witness per key, preferring a definite overlap. Even many
/// identical directives produce linear output instead of every pair.
fn Binding::record(self : Binding, index : Map[BindKey, Binding]) -> Unit {
  for host in [Some(self.host), None] {
    for device in [Some(self.device), None] {
      let key = BindKey::{ space: self.space, host, device, reuse: self.reuse, }
      if !index.contains(key) ||
        (index[key].stack is HostDefault && !(self.stack is HostDefault)) {
        index[key] = self
      }
    }
  }
}

///|
fn Binding::peer(self : Binding, index : Map[BindKey, Binding]) -> Binding? {
  let mut possible = None
  for host in overlaps(self.host) {
    for device in overlaps(self.device) {
      for reuse in [false, true] {
        if reuse && self.reuse {
          continue
        }
        let key = BindKey::{ space: self.space, host, device, reuse, }
        if index.get(key) is Some(other) {
          if other.stack is HostDefault {
            possible = Some(other)
          } else {
            return Some(other)
          }
        }
      }
    }
  }
  possible
}

///|
fn collision(a : Binding, b : Binding) -> Finding {
  // Prefer the overlay over a base file as the primary location.
  let (here, peer) = if a.entry.source == a.unit.source &&
    b.entry.source != b.unit.source {
    (b, a)
  } else {
    (a, b)
  }
  let evidence = [
    peer.entry.evidence(
      "\{peer.unit.name}: \{peer.entry.key}=\{peer.entry.value}",
    ),
  ]
  for binding in [here, peer] {
    if !(binding.stack is SingleFamily) &&
      binding.unit.last("Socket", "BindIPv6Only") is Some(mode) {
      evidence.push(
        mode.evidence("\{binding.unit.name}: BindIPv6Only=\{mode.value}"),
      )
    }
  }
  let (level, reason) = if a.stack is HostDefault || b.stack is HostDefault {
    (
      "warning", "IPv4 overlaps when net.ipv6.bindv6only=0. Check BindIPv6Only= and the IPv4 address.",
    )
  } else if a.space.has_prefix("udp") {
    (
      "warning", "Overlapping UDP listeners can divert datagrams. Check the intended recipient.",
    )
  } else if a.space == "unix" {
    ("error", "The second bind can replace the Unix socket path.")
  } else if a.stack is Both || b.stack is Both {
    (
      "error", "The IPv6 listener also binds IPv4. Separate the addresses or change BindIPv6Only=.",
    )
  } else {
    ("error", "Choose distinct endpoints or remove the duplicate listener.")
  }
  here.unit.finding(
    "socket-listen-conflict",
    level,
    "\{a.unit.name} \{a.entry.key}=\{a.entry.value} overlaps \{b.unit.name} \{b.entry.key}=\{b.entry.value}. \{reason}",
    at=here.entry,
    related=[peer.unit.name],
    evidence~,
  )
}

///|
fn inspect_listeners(
  units : Array[UnitFile],
  errors : Array[Finding],
) -> Array[Finding] {
  // Index wildcards first. A late wildcard must not hide a new conflict
  // between an existing wildcard and a second, distinct local address.
  let broad = []
  let specific = []
  for unit in units {
    guard unit.name.has_suffix(".socket") else { continue }
    for key in ["ListenStream", "ListenDatagram", "ListenSequentialPacket"] {
      for entry in unit.entries("Socket", key) {
        guard listen_address(unit, entry, errors) is Some(address) &&
          !unit.name.has_suffix("@.socket") else {
          continue
        }
        let scopes = bindings(unit, entry, address, errors)
        if scopes.is_empty() {
          continue
        }
        if scopes[0].host.is_empty() {
          broad.push(scopes)
        } else {
          specific.push(scopes)
        }
      }
    }
  }
  let index = Map([])
  let conflicts = []
  for group in [broad, specific] {
    for scopes in group {
      // Both address families can refer to one physical listener.
      for scope in scopes {
        if scope.peer(index) is Some(peer) {
          conflicts.push(collision(scope, peer))
          break
        }
      }
      for scope in scopes {
        scope.record(index)
      }
    }
  }
  conflicts
}

///|
/// Compare effective socket listeners as if active together on one host.
/// Wildcards are indexed first. Each subsequent overlapping declaration
/// yields one finding with a peer location in `evidence`. UDP sharing and
/// host-dependent dual stack are warnings. Use `audit` for invalid addresses
/// and missing services as well. No interfaces or sysctls are read.
///
/// ```mbt check
/// test {
///   let set = @moonsystemd.resolve_units([
///     { path: "a.socket", text: "[Socket]\nListenStream=0.0.0.0:8000", },
///     { path: "b.socket", text: "[Socket]\nListenStream=127.0.0.1:8000", },
///   ])
///   let hit = @moonsystemd.socket_conflicts(set.units)[0]
///   assert_eq(hit.level, "error")
///   assert_eq(hit.evidence[0].source, "a.socket")
/// }
/// ```
pub fn socket_conflicts(units : Array[UnitFile]) -> Array[Finding] {
  inspect_listeners(units, [])
}
