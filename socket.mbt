///|
/// systemd 245 accepts C-style integer prefixes for Internet ports.
/// Stop on overflow before multiplying another digit.
fn listen_port(port : StringView) -> Int32? {
  let port = if port.has_prefix("+") { port[1:] } else { port }
  let (base, start) = if port.has_prefix("0x") || port.has_prefix("0X") {
    (16, 2)
  } else if port.has_prefix("0") {
    (8, 0)
  } else {
    (10, 0)
  }
  let mut n = 0
  for i in start..<port.length() {
    let c = port[i]
    if c > 127 {
      return None
    }
    let digit = hex_digit(c.to_int().to_byte())
    if digit < 0 || digit >= base {
      return None
    }
    n = n * base + digit
    if n > 65535 {
      return None
    }
  }
  if n == 0 {
    None
  } else {
    Some(n)
  }
}

///|
/// Two 16-bit words also fit the dotted tail of an IPv6 literal.
fn ipv4_words(host : StringView) -> (Int32, Int32)? {
  guard host.length() <= 15 else { return None }
  let bytes = []
  for part in host.split(".") {
    guard part.length() > 0 &&
      part.length() <= 3 &&
      !(part.length() > 1 && part[0] == '0') else {
      return None
    }
    let mut n = 0
    for i in 0..<part.length() {
      guard is_digit(part[i]) else { return None }
      n = n * 10 + part[i].to_int() - 48
    }
    guard n <= 255 else { return None }
    bytes.push(n)
  }
  guard bytes is [a, b, c, d] else { return None }
  Some((a * 256 + b, c * 256 + d))
}

///|
fn ipv6_part(text : StringView, tail~ : Bool) -> Array[Int32]? {
  let words = []
  if text.is_empty() {
    return Some(words)
  }
  let parts = text.split(":").to_array()
  for i, part in parts {
    if tail && i == parts.length() - 1 && part.contains(".") {
      guard ipv4_words(part) is Some((a, b)) else { return None }
      words.push(a)
      words.push(b)
    } else {
      guard !part.is_empty() && part.length() <= 4 else { return None }
      let mut n = 0
      for i in 0..<part.length() {
        guard part[i] <= 127 else { return None }
        let digit = hex_digit(part[i].to_int().to_byte())
        guard digit >= 0 else { return None }
        n = n * 16 + digit
      }
      words.push(n)
    }
  }
  Some(words)
}

///|
fn ipv6_words(host : StringView) -> Array[Int32]? {
  guard host.length() <= 45 else { return None }
  if host.split_once("::") is Some((left, right)) {
    guard ipv6_part(left, tail=false) is Some(head) &&
      ipv6_part(right, tail=true) is Some(rest) &&
      head.length() + rest.length() < 8 else {
      return None
    }
    while head.length() + rest.length() < 8 {
      head.push(0)
    }
    head.append(rest)
    Some(head)
  } else {
    guard ipv6_part(host, tail=true) is Some(words) && words.length() == 8 else {
      return None
    }
    Some(words)
  }
}

///|
priv enum ListenAddress {
  Path(String)
  Abstract(String)
  IPv4(Int32, Int32, Int32)
  IPv6(Array[Int32], Int32)
}

///|
/// Leave interface names and unresolved specifiers to the target host.
fn listen_address(
  unit : UnitFile,
  entry : Assignment,
  errors : Array[Finding],
) -> ListenAddress? {
  let address = unit.reference(entry.value)
  if address.contains("%") || address.has_prefix("vsock:") {
    return None
  }
  if address.has_prefix("/") {
    let parts = []
    for part in address.split("/") {
      if part == ".." {
        return None
      }
      if !part.is_empty() && part != "." {
        parts.push(part.to_owned())
      }
    }
    // systemd rewrites the historical /var/run prefix before binding.
    if parts is ["var", "run", ..] {
      ignore(parts.remove(0))
    }
    return Some(Path("/" + parts.join("/")))
  }
  if address.has_prefix("@") {
    return Some(Abstract(address))
  }
  if entry.key == "ListenSequentialPacket" {
    errors.push(
      unit.finding(
        "invalid-sequential-packet",
        "error",
        "ListenSequentialPacket= cannot use an Internet port. Use a Unix socket path or ListenStream=.",
        at=entry,
      ),
    )
    return None
  }
  let pair = address.rev_split_once(":")
  let number = match pair {
    Some((_, port)) => port
    None => address[:]
  }
  guard listen_port(number) is Some(port) else {
    errors.push(
      unit.finding(
        "invalid-listen-port",
        "error",
        "\{entry.key}= needs a port in 1..65535 or a socket address",
        at=entry,
      ),
    )
    return None
  }
  guard pair is Some((host, _)) else {
    return Some(IPv6(Array::make(8, 0), port))
  }
  if ipv4_words(host) is Some((a, b)) {
    return Some(IPv4(a, b, port))
  }
  if host.has_prefix("[") &&
    host.has_suffix("]") &&
    ipv6_words(host[1:host.length() - 1]) is Some(words) {
    return Some(IPv6(words, port))
  }
  if host.is_empty() ||
    host.contains(":") ||
    host.has_prefix("[") ||
    (
      host.contains(".") &&
      host.iter().all(fn(c) { c == '.' || (c >= '0' && c <= '9') })
    ) {
    errors.push(
      unit.finding(
        "invalid-listen-address",
        "error",
        "Invalid address \{address}. Use IPv4:port or [IPv6]:port.",
        at=entry,
      ),
    )
  }
  None
}
