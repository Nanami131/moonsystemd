///|
test "layered roots prefer the first fragment but still merge vendor drop-ins" {
  let files : Array[@moonsystemd.UnitSource] = [
    { path: "/etc/u.service", text: "[Service]\nExecStart=/usr/sbin/u", },
    { path: "/etc/u.service.d/20.conf", text: "[Service]\nUser=admin", },
    { path: "/run/u.service.d/20.conf", text: "[Service]\nUser=temp", },
    { path: "/lib/u.service", text: "invalid shadowed unit", },
    {
      path: "/lib/u.service.d/10.conf",
      text: "[Service]\nNoNewPrivileges=yes",
    },
    { path: "/lib/u.service.d/20.conf", text: "broken shadowed fragment", },
  ]
  let set = @moonsystemd.resolve_units(files, layered=true)
  assert_true(set.diagnostics.is_empty())
  assert_eq(set.units.length(), 1)
  assert_eq(set.units[0].get("Service", "User").unwrap(), "admin")
  assert_eq(set.units[0].get("Service", "NoNewPrivileges").unwrap(), "yes")
  let plan = set.layers[0]
  assert_eq(plan.base, "/etc/u.service")
  assert_eq(plan.shadowed.length(), 3)
  assert_eq(
    plan.dropins.join(","),
    "/lib/u.service.d/10.conf,/etc/u.service.d/20.conf",
  )
  assert_true(
    set.audit().sarif().stringify().contains("broken shadowed fragment") ==
    false,
  )
  assert_true(set.audit().render().contains("u.service  skip /lib/u.service"))
}

///|
test "instance and template scope compete within a root, not across roots" {
  let files : Array[@moonsystemd.UnitSource] = [
    { path: "etc/service.d/10.conf", text: "[Service]\nUser=common", },
    { path: "etc/a-.service.d/10.conf", text: "[Service]\nUser=prefix", },
    { path: "etc/a-b@.service.d/10.conf", text: "[Service]\nUser=template", },
    { path: "lib/a-b@x.service", text: "[Service]\nExecStart=/x", },
    { path: "lib/a-b@x.service.d/10.conf", text: "[Service]\nUser=instance", },
  ]
  for (order, winner) in [(files, "template"), (files.rev(), "instance")] {
    let set = @moonsystemd.resolve_units(order, layered=true)
    assert_eq(set.units[0].get("Service", "User").unwrap(), winner)
    assert_eq(set.layers[0].shadowed.length(), 3)
  }
}

///|
test "unrelated directories remain independent unless layering is requested" {
  let a : @moonsystemd.UnitSource = {
    path: "one/x.target",
    text: "[Unit]\nDescription=one",
  }
  let b : @moonsystemd.UnitSource = {
    path: "two/x.target",
    text: "[Unit]\nDescription=two",
  }
  let separate = @moonsystemd.resolve_units([a, b, a])
  assert_eq(separate.units.length(), 2)
  assert_eq(separate.audit().findings[0].rule_id, "duplicate-unit")
  assert_eq(
    @moonsystemd.resolve_units([b, a], layered=true).layers[0].base,
    b.path,
  )
  assert_eq(
    @moonsystemd.resolve_units([a, b], layered=true).layers[0].base,
    a.path,
  )
}

///|
test "a zero-byte high-priority fragment masks lower roots and all drop-ins" {
  let set = @moonsystemd.resolve_units(
    [
      { path: "etc/m.service", text: "", },
      { path: "lib/m.service", text: "[Service]\nExecStart=/m", },
      { path: "lib/service.d/10.conf", text: "[Service]\nUser=u", },
      { path: "lib/m.path", text: "[Path]\nPathExists=/m", },
    ],
    layered=true,
  )
  let report = set.audit()
  assert_eq(report.findings[0].rule_id, "empty-activation-target")
  assert_true(report.exposure_score is None)
  assert_true(report.layers[1].masked)
  assert_eq(report.layers[1].shadowed.length(), 2)
  assert_true(report.render().contains("masked by etc/m.service"))
}

///|
test "a broken selected main file never falls back to a vendor base" {
  let set = @moonsystemd.resolve_units(
    [
      { path: "etc/app.service", text: "[Service\nExecStart=/app", },
      { path: "lib/app.service", text: "[Service]\nExecStart=/ok", },
    ],
    layered=true,
  )
  assert_true(set.units.is_empty())
  assert_eq(set.diagnostics.length(), 1)
  assert_eq(set.audit().errors, 1)
  assert_eq(set.layers[0].base, "etc/app.service")
}

///|
test "every subset of three priorities and three directory scopes" {
  let roots = ["etc", "run", "lib"]
  let scopes = ["a-b.service.d", "a-.service.d", "service.d"]
  for mask in 0..<512 {
    let files : Array[@moonsystemd.UnitSource] = []
    let mut best = 9
    for rank, root in roots {
      for depth, scope in scopes {
        let id = if depth == 2 { 6 + rank } else { 2 * rank + depth }
        if (mask & (1 << id)) != 0 {
          files.push({
            path: "\{root}/\{scope}/10.conf",
            text: "[Service]\nUser=u\{id}",
          })
          best = if id < best { id } else { best }
        }
      }
    }
    files.push({
      path: "lib/a-b.service",
      text: "[Service]\nUser=u9\nExecStart=/x",
    })
    let set = @moonsystemd.resolve_units(files, layered=true)
    assert_eq(set.units[0].get("Service", "User").unwrap(), "u\{best}")
    let plan = set.layers[0]
    assert_eq(
      plan.dropins.length() + plan.shadowed.length(),
      files.length() - 1,
    )
  }
}
