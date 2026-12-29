///|
/// systemd 245 accepts C-style integer prefixes for Internet ports.
/// Stop on overflow before multiplying another digit.
fn valid_port(port : StringView) -> Bool {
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
      return false
    }
    let digit = hex_digit(c.to_int().to_byte())
    if digit < 0 || digit >= base {
      return false
    }
    n = n * base + digit
    if n > 65535 {
      return false
    }
  }
  n > 0
}

///|
/// Only check the port and address family. Interface names, host-specific
/// specifiers and VM socket addresses need information outside the unit set.
fn check_address(
  unit : UnitFile,
  entry : Assignment,
  address : String,
  findings : Array[Finding],
) -> Unit {
  if address.has_prefix("/") ||
    address.has_prefix("@") ||
    address.has_prefix("vsock:") ||
    address.has_prefix("%") {
    return
  }
  if entry.key == "ListenSequentialPacket" {
    findings.push(
      unit.finding(
        "invalid-sequential-packet",
        "error",
        "ListenSequentialPacket= cannot use an Internet port. Use a Unix socket path or ListenStream=.",
        at=entry,
      ),
    )
    return
  }
  let port = match address.rev_split_once(":") {
    Some((_, port)) => port
    None => address[:]
  }
  if !port.contains("%") && !valid_port(port) {
    findings.push(
      unit.finding(
        "invalid-listen-port",
        "error",
        "\{entry.key}= needs a port in 1..65535 or a socket address",
        at=entry,
      ),
    )
  }
}
