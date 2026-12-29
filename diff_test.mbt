///|
test "moving a repeated diagnostic to a different directory is not a regression" {
  let a = triggered("old/app.service", "[Service]\nExecStart=/a\nRestart=oops")
  let b = triggered(
    "new/app.service", "# new location\n[Service]\nRestart=oops\nExecStart=/a",
  )
  let delta = @moonsystemd.diff([a], [b])
  assert_true(delta.changes.is_empty())
  assert_true(delta.introduced.is_empty())
  assert_true(delta.resolved.is_empty())
  assert_false(delta.has_regression())
  assert_eq(delta.render(), "0 units changed, 0 new findings, 0 resolved")
}

///|
test "changed list order is visible with surviving source coordinates" {
  let a = triggered(
    "a.service", "[Service]\nType=oneshot\nExecStart=/a\nExecStart=/b",
  )
  let b = a.with_dropin(
    "[Service]\nExecStart=\nExecStart=/b\nExecStart=/a",
    source="20.conf",
  )
  let d = @moonsystemd.diff([a], [b])
  assert_eq(d.changes.length(), 1)
  let entry = d.changes[0].settings[0]
  assert_eq(entry.before.unwrap()[0].value, "/a")
  let after = entry.after.unwrap()
  assert_eq(after[0].value, "/b")
  assert_eq(after[0].line, 3)
  assert_eq(after[1].source, "20.conf")
  after.clear()
  assert_eq(b.values("Service", "ExecStart").length(), 2)
  assert_false(d.has_regression())
}

///|
test "overwritten assignments and comments do not affect effective values" {
  let a = triggered("a.service", "[Service]\nExecStart=/x\nUser=worker")
  let b = a.with_dropin(
    "[Service]\nUser=root\nUser=worker\nExecStart=\nExecStart=/x",
  )
  assert_true(@moonsystemd.diff([a], [b]).changes.is_empty())
}

///|
test "an explicit capability clear has meaning even if no value existed" {
  let a = triggered("a.service", "[Service]\nExecStart=/x")
  let b = a.with_dropin(
    "[Service]\nCapabilityBoundingSet=",
    source="limit.conf",
  )
  let better = @moonsystemd.diff([a], [b])
  let change = better.changes[0]
  assert_eq(change.factors[0].before, 12)
  assert_eq(change.factors[0].after, 0)
  assert_true(change.settings[0].before is None)
  assert_true(change.settings[0].after is Some([]))
  assert_eq(change.settings[0].after_reset.unwrap().source, "limit.conf")
  assert_eq(better.resolved[0].rule_id, "broad-capabilities")
  assert_false(better.has_regression())
  let worse = @moonsystemd.diff([b], [a])
  assert_true(worse.has_regression())
  assert_eq(worse.introduced[0].rule_id, "broad-capabilities")
  assert_true(Json::Json(worse).stringify().contains("\"regression\":true"))
}

///|
test "a sibling reset cites the exact losing directive and the clearing line" {
  let a = triggered("q.path", "[Path]\nPathChanged=/a")
  let b = a.with_dropin(
    "[Path]\nDirectoryNotEmpty=\nPathExists=/b",
    source="watch.conf",
  )
  let delta = @moonsystemd.diff([a], [b])
  let changes = delta.changes[0].settings
  assert_eq(changes.length(), 3)
  assert_eq(changes[1].key, "PathChanged")
  let reset = changes[1].after_reset.unwrap()
  assert_eq(reset.key, "DirectoryNotEmpty")
  assert_eq(reset.source, "watch.conf")
  assert_true(
    delta.render().contains("<cleared by DirectoryNotEmpty= at watch.conf:2>"),
  )
}

///|
test "equal capped totals can hide weaker isolation" {
  let a = triggered(
    "a.service", "[Service]\nExecStart=/x\nReadWritePaths=/\nPrivateTmp=yes",
  )
  let b = a.with_dropin("[Service]\nPrivateTmp=no")
  let delta = @moonsystemd.diff([a], [b])
  assert_true(delta.introduced.is_empty())
  assert_true(delta.has_regression())
  assert_eq(delta.changes[0].before_score.unwrap(), 10.0)
  assert_eq(delta.changes[0].after_score.unwrap(), 10.0)
  assert_eq(delta.changes[0].factors[0].setting, "PrivateTmp")
  assert_false(@moonsystemd.diff([b], [a]).has_regression())
}

///|
test "new orphan identified even when only the target disappears" {
  let p = triggered("a.path", "[Path]\nPathExists=/x")
  let u = triggered("a.service", "[Service]\nExecStart=/x")
  let delta = @moonsystemd.diff([p, u], [p])
  assert_eq(delta.changes.length(), 1)
  assert_eq(delta.changes[0].kind, "removed")
  assert_eq(delta.introduced[0].rule_id, "orphan-path")
  assert_true(delta.has_regression())
}

///|
test "matching issues respects multiplicity" {
  let a = triggered("x.timer", "[Timer]\nOnBootSec=wrong")
  let b = a.with_dropin("[Timer]\nOnBootSec=wrong", source="more.conf")
  let extra = @moonsystemd.diff([a], [b])
  assert_eq(extra.introduced.length(), 1)
  assert_eq(extra.introduced[0].rule_id, "invalid-timespan")
  assert_eq(@moonsystemd.diff([b], [a]).resolved.length(), 1)
}

///|
test "individual units added, removed or masked in deterministic name order" {
  let a = triggered("a.service", "[Service]\nExecStart=/run/a")
  let empty = triggered("a.service", "")
  let b = target_unit("b", "")
  let c = target_unit("c", "")
  let delta = @moonsystemd.diff([b, a], [c, empty])
  assert_eq(delta.changes[0].kind, "modified")
  assert_eq(delta.changes[1].kind, "removed")
  assert_eq(delta.changes[2].kind, "added")
  assert_eq(delta.render(), @moonsystemd.diff([a, b], [empty, c]).render())
}

///|
test "an empty mask and an empty section have different behavior" {
  let mask = triggered("a.service", "")
  let svc = triggered("a.service", "[Service]")
  let d = @moonsystemd.diff([mask], [svc])
  assert_eq(d.changes.length(), 1)
  assert_true(d.has_regression())
  assert_true(d.introduced.any(fn(f) { f.rule_id == "missing-exec-start" }))
}

///|
test "a duplicate basename on either side makes a comparison ambiguous" {
  let first = triggered("a/x.target", "[Unit]")
  let other = triggered("b/x.target", "[Unit]")
  for (old, new) in [([first, other], []), ([], [first, other])] {
    try {
      ignore(@moonsystemd.diff(old, new))
      fail("expected duplicate basename error")
    } catch {
      @moonsystemd.Invalid(d) => assert_eq(d.source, "b/x.target")
      e => fail(e.to_string())
    }
  }
}

///|
test "all three-control transitions reverse their risk deltas" {
  let variants = []
  for i in 0..<8 {
    let mut unit = triggered("app.service", "[Service]\nExecStart=/x")
    for
      (bit, key) in [
        (1, "PrivateTmp"),
        (2, "NoNewPrivileges"),
        (4, "PrivateNetwork"),
      ] {
      if (i & bit) != 0 {
        unit = unit.with_dropin("[Service]\n\{key}=yes")
      }
    }
    variants.push(unit)
  }
  for i, old in variants {
    for j, new in variants {
      let forward = @moonsystemd.diff([old], [new])
      let backward = @moonsystemd.diff([new], [old])
      assert_eq(forward.has_regression(), (i & j) != i)
      assert_eq(forward.introduced.length(), backward.resolved.length())
      if i == j {
        assert_true(forward.changes.is_empty())
        continue
      }
      for k, step in forward.changes[0].factors {
        let back = backward.changes[0].factors[k]
        assert_eq(step.setting, back.setting)
        assert_eq(step.before, back.after)
        assert_eq(step.after, back.before)
      }
    }
  }
}
