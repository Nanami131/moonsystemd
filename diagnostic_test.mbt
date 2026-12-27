///|
test "diagnostics preserve paths, lines and columns" {
  let p : @moonsystemd.Diagnostic = {
    source: "worker@.service",
    line: 3,
    column: 7,
    message: "missing '='",
  }
  let e : @moonsystemd.ParseError = Invalid(p)
  assert_eq(e.diagnostic().line, 3)
  assert_eq(Show::to_string(e), "worker@.service:3:7: missing '='")
}
