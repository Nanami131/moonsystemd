///|
fn listener(name : String, text : String) -> @moonsystemd.UnitFile raise {
  @moonsystemd.parse_unit("[Socket]\n" + text, name=name + ".socket")
}

///|
fn compare_binds(
  left : String,
  right : String,
  expected : String,
) -> Unit raise {
  let a = listener("a", left)
  let b = listener("b", right)
  for units in [[a, b], [b, a]] {
    let hits = @moonsystemd.socket_conflicts(units)
    let actual = hits.map(fn(f) { f.level }).join(",")
    assert_eq(actual, expected, msg="\{left} vs \{right}")
  }
}

///|
test "TCP separates protocols, addresses and numeric ports" {
  let loopback = "ListenStream=127.0.0.1:80"
  for
    address in [
      "0.0.0.0:80", "127.0.0.1:0x50", "127.0.0.1:0120", "127.0.0.1:+80",
    ] {
    compare_binds(loopback, "ListenStream=\{address}", "error")
  }
  for
    other in [
      "ListenDatagram=127.0.0.1:80", "ListenStream=127.0.0.2:80", "ListenStream=0.0.0.0:81",
      "ListenStream=[::1]:80\nBindIPv6Only=both",
    ] {
    compare_binds(loopback, other, "")
  }
}

///|
test "IPv6 spelling and dotted tails compare by address bits" {
  compare_binds(
    "ListenStream=[2001:db8::a]:9", "ListenStream=[2001:0DB8:0:0:0:0:0:000A]:9",
    "error",
  )
  compare_binds(
    "ListenStream=[2001:db8::127.0.0.1]:9", "ListenStream=[2001:db8::7f00:1]:9",
    "error",
  )
  compare_binds(
    "ListenStream=[2001:db8::a]:9", "ListenStream=[2001:db8::b]:9", "",
  )
  compare_binds(
    "ListenStream=[::1]:9", "ListenStream=9\nBindIPv6Only=ipv6-only", "error",
  )
}

///|
test "bare ports follow BindIPv6Only and boolean aliases from v245" {
  for address in ["80", "[::]:80", "[0:0:0:0:0:0:0:0]:80"] {
    let loopback = "ListenStream=127.0.0.1:80"
    let any = "ListenStream=\{address}"
    compare_binds(any, loopback, "warning")
    for mode in ["both", "off", "NO", "0"] {
      compare_binds(any + "\nBindIPv6Only=" + mode, loopback, "error")
    }
    for mode in ["ipv6-only", "true", "1", "yes"] {
      compare_binds(any + "\nBindIPv6Only=" + mode, loopback, "")
    }
    compare_binds(any, "ListenStream=80", "error")
  }
}

///|
test "mapped addresses have an IPv4 footprint and require a dual stack" {
  let mapped = "ListenStream=[::ffff:127.0.0.1]:123"
  compare_binds(
    mapped + "\nBindIPv6Only=both",
    "ListenStream=127.0.0.1:123",
    "error",
  )
  compare_binds(mapped, "ListenStream=127.0.0.2:123", "")
  compare_binds(
    "ListenStream=[::FFFF:7f00:1]:123", "ListenStream=127.0.0.1:123", "warning",
  )
  let invalid = listener("a", mapped + "\nBindIPv6Only=ipv6-only")
  let hit = issues([invalid], "ipv4-mapped-v6-only")[0]
  assert_eq(hit.line, 2)
  assert_eq(hit.evidence[0].line, 3)
}

///|
test "UDP delivery can overlap even when both binds succeed" {
  let a = listener("a", "ListenDatagram=0.0.0.0:123")
  let b = listener("b", "ListenDatagram=127.0.0.1:123")
  let hit = @moonsystemd.socket_conflicts([a, b])[0]
  assert_eq(hit.level, "warning")
  assert_true(hit.message.contains("UDP"))
  compare_binds(
    "ListenDatagram=[::]:123\nBindIPv6Only=both", "ListenDatagram=127.0.0.1:123",
    "warning",
  )
}

///|
test "the filesystem namespace spans socket types, abstract names do not" {
  let stream = "ListenStream=/run/demo.sock"
  for
    path in [
      "/run//demo.sock", "/run/./demo.sock", "%t/demo.sock", "/var/run/demo.sock",
    ] {
    compare_binds(stream, "ListenSequentialPacket=" + path, "error")
    compare_binds(stream, "ListenDatagram=" + path, "error")
  }
  compare_binds("ListenStream=@demo", "ListenDatagram=@demo", "")
  compare_binds(
    "ListenSequentialPacket=@demo", "ListenSequentialPacket=@demo", "error",
  )
  compare_binds("ListenStream=@a//b", "ListenStream=@a/b", "")
  compare_binds(stream, "ListenStream=@/run/demo.sock", "")
  compare_binds(stream + "\nReusePort=yes", stream + "\nReusePort=yes", "error")
}

///|
test "both Internet listeners must opt into port sharing" {
  let first = "ListenStream=127.0.0.1:22"
  let any = "ListenStream=0.0.0.0:22\nReusePort=yes"
  compare_binds(first, any, "error")
  compare_binds(first + "\nReusePort=on", any, "")
  let units = [
    listener("a", any),
    listener("b", first),
    listener("c", first + "\nReusePort=yes"),
  ]
  let hits = @moonsystemd.socket_conflicts(units)
  assert_eq(hits.length(), 2)
  assert_eq(hits[1].related[0], "b.socket")
}

///|
test "a device restriction narrows an address wildcard" {
  let a = "ListenStream=0.0.0.0:22\nBindToDevice=eth0"
  let b = "ListenStream=127.0.0.1:22"
  compare_binds(a, b + "\nBindToDevice=lo", "")
  compare_binds(a, b + "\nBindToDevice=eth0", "error")
  compare_binds(a, b, "error")
  compare_binds(a, "ListenStream=0.0.0.0:22", "error")
}

///|
test "unknown address scopes and uninstantiated templates do not reserve ports" {
  for
    addr in [
      "lo:8080", "vsock:3:8080", "%H:8080", "[fe80::1%eth0]:8080", "/run/%H.sock",
      "/run/x/../y",
    ] {
    let body = "ListenStream=" + addr
    compare_binds(body, body, "")
  }
  let base = listener("service@", "ListenStream=%t/%i.sock")
  let blue = listener("test", "ListenDatagram=/run/blue.sock")
  assert_true(@moonsystemd.socket_conflicts([base, blue]).is_empty())
  assert_eq(
    @moonsystemd.socket_conflicts([base.instantiate("blue"), blue]).length(),
    1,
  )
  compare_binds("ListenStream=80", "ListenStream=80\nBindToDevice=%H", "")
  compare_binds("ListenStream=80", "ListenStream=80\nSocketProtocol=sctp", "")
}

///|
test "malformed literals cannot collide with valid addresses" {
  for
    address in [
      "127.0.0.01",
      "127.0.0.256",
      "127..0.1",
      "1.2.3",
      "127.0.0000.1",
      "127.127.127.1277",
      "[:::]",
      "[::1::2]",
      "[1:2:3:4:5:6:7:8::]",
      "[::xyz]",
      "[::12345]",
      "[]",
      "::1",
      "",
      "[::ffff:127.0.0.256]",
      "[::1.2.3.4:1.2.3.4]",
      "[::汉]",
      "[" + "1".repeat(46) + "]",
    ] {
    let bad = listener("bad", "ListenStream=\{address}:80")
    let findings = issues(
      [bad, listener("good", "ListenStream=80")],
      "invalid-listen-address",
    )
    assert_eq(findings.length(), 1, msg=address)
    assert_eq(findings[0].line, 2)
  }
  let modes = listener(
    "bad", "ListenStream=80\nBindIPv6Only=v4\nReusePort=sometimes",
  )
  assert_eq(issues([modes], "invalid-setting").length(), 2)
}

///|
test "a shared reset discards every previous listener before comparison" {
  let base = listener("a", "ListenStream=22\nListenDatagram=22")
  let old = listener("b", "ListenStream=22")
  let next = base.with_dropin(
    "[Socket]\nListenFIFO=\nListenSequentialPacket=/run/demo",
  )
  assert_eq(@moonsystemd.socket_conflicts([base, old]).length(), 1)
  assert_true(@moonsystemd.socket_conflicts([next, old]).is_empty())
  let duplicate = old.with_dropin(
    "[Socket]\n  ListenStream=0x16",
    source="50.conf",
  )
  let f = @moonsystemd.socket_conflicts([duplicate])[0]
  assert_eq(f.file, "50.conf")
  assert_eq(f.column, 3)
  assert_eq(f.evidence[0].source, "b.socket")
}

///|
test "diagnostics and regression gates retain both bind sites and the stack policy" {
  let a = listener("a", "ListenStream=[::]:8443\nBindIPv6Only=ipv6-only")
  let b = listener("b", "ListenStream=127.0.0.1:8443")
  let next = a.with_dropin("[Socket]\nBindIPv6Only=both", source="90.conf")
  let report = @moonsystemd.audit([b, next])
  assert_eq(report.errors, 1)
  assert_eq(report.render(), @moonsystemd.audit([next, b]).render())
  let change = @moonsystemd.diff([a, b], [next, b])
  assert_true(change.has_regression())
  let f = change.introduced[0]
  assert_eq(f.rule_id, "socket-listen-conflict")
  assert_eq(f.file, "b.socket")
  assert_eq(f.evidence[0].source, "a.socket")
  assert_eq(f.evidence[1].source, "90.conf")
  assert_true(report.sarif().stringify().contains("90.conf"))
  let revert = @moonsystemd.diff([b, next], [a, b])
  assert_false(revert.has_regression())
  assert_eq(revert.resolved.length(), 1)
}

///|
test "moving a wildcard to a drop-in does not reopen the same issue" {
  let a = listener("a", "ListenStream=0.0.0.0:8080")
  let b = listener("b", "ListenStream=127.0.0.1:8080")
  let moved = a.with_dropin(
    "[Socket]\nListenStream=\nListenStream=0.0.0.0:8080",
    source="50.conf",
  )
  assert_eq(@moonsystemd.socket_conflicts([moved, b])[0].file, "50.conf")
  let delta = @moonsystemd.diff([a, b], [moved, b])
  assert_true(delta.introduced.is_empty())
  assert_true(delta.resolved.is_empty())
  assert_true(delta.changes.is_empty())
}

///|
test "a late wildcard covers each distinct listener and prefers definite evidence" {
  let units = [
    listener("a", "ListenStream=127.0.0.1:8000"),
    listener("b", "ListenStream=127.0.0.2:8000"),
    listener("y", "ListenStream=8000"),
    listener("z", "ListenStream=0.0.0.0:8000"),
  ]
  let hits = @moonsystemd.socket_conflicts(units)
  assert_eq(hits.length(), 3)
  assert_eq(hits[0].level, "warning")
  assert_eq(hits[1].level, "error")
  assert_eq(hits[2].level, "error")
}

///|
test "one witness per duplicate keeps long repeated lists linear" {
  let many = listener("many", "ListenStream=8443\n".repeat(1024))
  let findings = @moonsystemd.socket_conflicts([many])
  assert_eq(findings.length(), 1023)
  assert_eq(findings[1022].line, 1025)
  assert_eq(findings[1022].evidence[0].line, 2)
}

///|
test "non-ASCII port digits never become an Internet binding" {
  let bad = listener("bad", "ListenStream=８０")
  assert_eq(issues([bad], "invalid-listen-port").length(), 1)
}

///|
test "device and reuse combinations agree with set intersection" {
  // Endpoint masks describe two concrete IPv4 and two concrete IPv6
  // destinations, independently of the index used by the implementation.
  let endpoints = [
    ("127.0.0.1:80", 1),
    ("127.0.0.2:80", 2),
    ("0.0.0.0:80", 3),
    ("[::1]:80", 4),
    ("[2001:db8::1]:80", 8),
    ("[::]:80\nBindIPv6Only=ipv6-only", 12),
    ("80\nBindIPv6Only=both", 15),
    ("[::ffff:127.0.0.1]:80\nBindIPv6Only=both", 1),
  ]
  let cases = []
  for (value, hosts) in endpoints {
    for
      (device, devices) in [
        ("", 3),
        ("\nBindToDevice=lo", 1),
        ("\nBindToDevice=eth0", 2),
      ] {
      for reuse in [true, false] {
        let flags = if reuse { "\nReusePort=yes" } else { "" }
        let body = "ListenStream=" + value + device + flags
        cases.push(
          (listener("a", body), listener("b", body), hosts, devices, reuse),
        )
      }
    }
  }
  for (a, _, hosts, devices, reuse) in cases {
    for (_, b, other_hosts, other_devices, shared) in cases {
      let expected = (hosts & other_hosts) != 0 &&
        (devices & other_devices) != 0 &&
        !(reuse && shared)
      let findings = @moonsystemd.socket_conflicts([a, b])
      assert_eq(findings.length(), if expected { 1 } else { 0 })
      if expected {
        assert_eq(findings[0].level, "error")
      }
    }
  }
}
