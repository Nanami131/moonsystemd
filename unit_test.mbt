///|
fn service(text : String) -> @moonsystemd.UnitFile raise {
  @moonsystemd.parse_unit("[Service]\n" + text, name="jobs-worker@.service")
}

///|
fn unit_error_at(input : String, line : Int32, column : Int32) -> Unit raise {
  let error = try {
    ignore(@moonsystemd.parse_unit(input, name="bad.service"))
    None
  } catch {
    e => Some(e.diagnostic())
  }
  guard error is Some(d) else { fail("unit should have been rejected") }
  assert_eq(d.source, "bad.service")
  assert_eq(d.line, line)
  assert_eq(d.column, column)
  assert_false(d.message.is_empty())
}

///|
test "UTF-8 BOM and CRLF" {
  let file = @moonsystemd.parse_unit(
    "\uFEFF[Unit]\r\n  Description = 服务 ✓ \r\n",
  )
  assert_true(file.get("Unit", "Description") == Some("服务 ✓"))
  assert_eq(file.assignments()[0].column, 3)
}

///|
test "inline # and semicolon belong to the value" {
  let file = service("ExecStart=/bin/echo x#y ; # tail\n#comment")
  assert_true(
    file.get("Service", "ExecStart") == Some("/bin/echo x#y ; # tail"),
  )
}

///|
test "first equals alone splits key from value" {
  let file = service(" Environment = \"URL=https://host/?a=b&c=d\" ")
  assert_true(
    file.get("Service", "Environment") == Some("\"URL=https://host/?a=b&c=d\""),
  )
}

///|
test "continuation ignores interleaved full-line comments" {
  let text =
    #|ExecStart=/usr/bin/worker \
    #|   # do not join me \
    #|   ; or me
    #|   --mode=run \
    #|   --limit 5
    #|User=test
  let file = service(text)
  assert_eq(
    file.values("Service", "ExecStart").join(","),
    "/usr/bin/worker --mode=run --limit 5",
  )
  assert_eq(file.entries("Service", "ExecStart")[0].line, 2)
  assert_eq(file.entries("Service", "User")[0].line, 7)
}

///|
test "even trailing backslashes stay literal" {
  let file = service("ExecStart=/bin/echo \\\\\nUser=job")
  assert_eq(file.values("Service", "ExecStart").join(""), "/bin/echo \\\\")
  assert_true(file.get("Service", "User") == Some("job"))
}

///|
test "comment-only and empty sections remain inspectable" {
  let file = @moonsystemd.parse_unit("# intro\n[Unit]\n; note\n[Service]\n")
  assert_eq(file.sections().length(), 2)
  assert_true(file.assignments().is_empty())
}

///|
test "repeated sections and scalar override" {
  let file = service("User=one\n[Unit]\nDescription=demo\n[Service]\nUser=two")
  assert_eq(file.values("Service", "User").join(","), "two")
  assert_eq(file.assignments().length(), 3)
}

///|
test "section names are case sensitive and extensions survive" {
  let file = @moonsystemd.parse_unit(
    "[X-Deployment]\nBuild.Id=abc\n[service]\nUser=test",
  )
  assert_true(file.get("X-Deployment", "Build.Id") == Some("abc"))
  assert_false(file.has("Service", "User"))
}

///|
test "precise section syntax errors" {
  unit_error_at("# comment\n\n  [Service\nExecStart=/bin/true", 3, 3)
  unit_error_at("[]", 1, 2)
  unit_error_at("[Service] junk", 1, 1)
}

///|
test "key syntax and missing equals" {
  unit_error_at("[Unit]\n#ok\n  Description", 3, 3)
  unit_error_at("[Service]\n=foo", 2, 1)
  unit_error_at("[Timer]\n  Invalid Key=1", 2, 10)
}

///|
test "assignment without section is diagnosed" {
  unit_error_at("; header\n Type=simple", 2, 2)
}

///|
test "NUL diagnostic gives physical column" {
  unit_error_at("[Unit]\nDescription=abc\u0000xyz", 2, 16)
}

///|
test "unterminated continuation points at first physical line" {
  unit_error_at("[Unit]\n   Description=unfinished\\\n# comment", 2, 4)
}

///|
test "multiple ExecStart assignments append without reset" {
  let original = service("ExecStart=/bin/old")
  let file = original.with_dropin("[Service]\nExecStart=/bin/new")
  assert_eq(file.values("Service", "ExecStart").join(" "), "/bin/old /bin/new")
  assert_eq(original.values("Service", "ExecStart").length(), 1)
}

///|
test "empty ExecStart in a drop-in erases the base before appending" {
  let file = service("ExecStart=/bin/old\nExecStartPre=/bin/pre").with_dropin(
    "[Service]\nExecStart=  \nExecStart=/bin/new",
    source="10-new.conf",
  )
  let entries = file.entries("Service", "ExecStart")
  assert_eq(entries.length(), 1)
  assert_eq(entries[0].source, "10-new.conf")
  assert_eq(entries[0].line, 3)
  assert_eq(entries[0].value, "/bin/new")
  assert_true(file.has("Service", "ExecStartPre"))
  assert_false(Json::Json(file).stringify().contains("/bin/old"))
}

///|
test "replay overlays in supplied order, even a reset-only layer" {
  let file = service("Environment=A=1\nType=simple")
  let a = service("Environment=B=2\nType=exec")
  let b = service("Environment=\nType=oneshot")
  let c = service("Environment=C=3")
  let merged = @moonsystemd.merge_dropins(file, [a, b, c])
  assert_eq(merged.values("Service", "Environment").join(","), "C=3")
  assert_true(merged.get("Service", "Type") == Some("oneshot"))
  assert_true(
    @moonsystemd.merge_dropins(file, [a, c, b])
    .values("Service", "Environment")
    .is_empty(),
  )
}

///|
test "explicit empty capability set is not an absent setting" {
  let file = service(
    "CapabilityBoundingSet=CAP_SYS_ADMIN\nCapabilityBoundingSet=",
  )
  assert_true(file.has("Service", "CapabilityBoundingSet"))
  assert_true(file.values("Service", "CapabilityBoundingSet").is_empty())
  assert_false(file.has("Service", "AmbientCapabilities"))
}

///|
test "list reset within a file keeps later values only" {
  let file = service(
    "ReadWritePaths=/\nReadWritePaths=\nReadWritePaths=/var/lib/demo\nReadWritePaths=/tmp",
  )
  assert_eq(
    file.values("Service", "ReadWritePaths").join(" "),
    "/var/lib/demo /tmp",
  )
}

///|
test "clearing a timer trigger clears the shared trigger list" {
  let file = @moonsystemd.parse_unit(
    "[Timer]\nOnBootSec=5min\nOnCalendar=daily\nPersistent=yes",
  ).with_dropin("[Timer]\nOnCalendar=\nOnCalendar=hourly")
  assert_true(file.get("Timer", "OnBootSec") == None)
  assert_true(file.get("Timer", "Persistent") == Some("yes"))
  assert_eq(file.values("Timer", "OnCalendar").join(","), "hourly")
}

///|
test "socket listen reset crosses transport types" {
  let file = @moonsystemd.parse_unit(
    "[Socket]\nListenStream=80\nListenDatagram=53\nListenStream=\nListenStream=443",
  )
  assert_true(file.get("Socket", "ListenDatagram") == None)
  assert_true(file.get("Socket", "ListenStream") == Some("443"))
}

///|
test "condition reset does not clear assertions" {
  let file = @moonsystemd.parse_unit(
    "[Unit]\nConditionPathExists=/a\nAssertPathExists=/b\nConditionKernelCommandLine=",
  )
  assert_true(file.get("Unit", "ConditionPathExists") == None)
  assert_true(file.has("Unit", "AssertPathExists"))
}

///|
test "mutating returned arrays cannot change effective values" {
  let file = service("ExecStart=/usr/bin/ok")
  file.entries("Service", "ExecStart").clear()
  file.assignments().clear()
  file.sections()["Service"]["ExecStart"].clear()
  assert_true(file.get("Service", "ExecStart") == Some("/usr/bin/ok"))
}

///|
test "instance, unit name, prefix and final component" {
  let file = service("ExecStart=%n %N %p %i %j %%").instantiate("blue")
  assert_eq(file.name, "jobs-worker@blue.service")
  assert_true(
    file.get("Service", "ExecStart") ==
    Some("jobs-worker@blue.service jobs-worker@blue jobs-worker blue worker %"),
  )
}

///|
test "percent escapes and unknown codes are not rescanned" {
  let value = @moonsystemd.expand_specifiers(
    "%%i|%%%i|%%%%i|%q|%",
    "worker@.service",
    instance="db",
  )
  assert_eq(value, "%i|%db|%%i|%q|%")
}

///|
test "substituted values are opaque even with percent signs" {
  let value = @moonsystemd.expand_specifiers(
    "%i %%n %n",
    "a@.service",
    instance="%p",
  )
  assert_eq(value, "%p %n a@%p.service")
}

///|
test "escaped UTF-8 and dash path expansion" {
  let value = @moonsystemd.expand_specifiers(
    "%I %f %P %J",
    "sys-backup@.service",
    instance="srv-foo\\x2dbar-\\xc3\\xa9",
  )
  assert_eq(value, "srv/foo-bar/é /srv/foo-bar/é sys/backup backup")
}

///|
test "unit names containing dots retain the stem" {
  let value = @moonsystemd.expand_specifiers(
    "%N %i %n", "/demo/app.v2@x.y.service",
  )
  assert_eq(value, "app.v2@x.y x.y app.v2@x.y.service")
}

///|
test "system directory specifiers are deterministic" {
  let value = @moonsystemd.expand_specifiers(
    "%t %S %E %C %L %T %V", "a.service",
  )
  assert_eq(value, "/run /var/lib /etc /var/cache /var/log /tmp /var/tmp")
}

///|
test "instantiation after merge expands both layers once" {
  let file = service("ExecStart=/bin/run %i %%i")
    .instantiate("red")
    .with_dropin("[Service]\nExecStartPost=/bin/notify %i %%i")
    .instantiate("blue")
  assert_true(file.get("Service", "ExecStart") == Some("/bin/run blue %i"))
  assert_true(
    file.get("Service", "ExecStartPost") == Some("/bin/notify blue %i"),
  )
}

///|
test "invalid instance rejected without changing original" {
  let file = service("ExecStart=/bin/%i")
  let failed = try {
    ignore(file.instantiate("a/b"))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  assert_eq(file.name, "jobs-worker@.service")
}

///|
test "a megabyte section name is indexed per block, not per assignment" {
  let section = "X".repeat(1000000)
  let file = @moonsystemd.parse_unit(
    "[" + section + "]\n" + "K=1\n".repeat(60000),
  )
  assert_eq(file.assignments().length(), 60000)
  assert_true(file.get(section, "K") == Some("1"))
}

///|
test "2 Mi code units on a malformed line produce a bounded diagnostic" {
  unit_error_at("[Service]\n" + "a".repeat(2097152), 2, 1)
}

///|
test "large continued value reports the original line without recursion" {
  let input = "[Service]\nExecStart=/bin/app \\\n" +
    "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\\\n".repeat(33000)
  unit_error_at(input, 2, 1)
}

///|
test "many short directives cannot overrun the entry budget" {
  unit_error_at("[Unit]\n" + "Description=ok\n".repeat(65536), 65537, 1)
}

///|
test "explicit expansion has a per-value budget" {
  let file = service("ExecStart=" + "%i".repeat(12000))
  let caught = try {
    ignore(file.instantiate("a".repeat(100)))
    false
  } catch {
    e => e.diagnostic().line == 2
  }
  assert_true(caught)
}

///|
test "rendered timer resets never erase sibling triggers on replay" {
  let original = @moonsystemd.parse_unit(
    "[Timer]\nOnBootSec=1s\nOnCalendar=\nOnBootSec=5min",
  )
  let copy = @moonsystemd.parse_unit(original.render())
  assert_true(original.sections() == copy.sections())
}
