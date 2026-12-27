///|
fn arguments() -> Array[String] {
  let args = @env.args()
  let start = script_offset()
  if args.length() <= start {
    []
  } else {
    args[start:].to_owned()
  }
}

///|
#cfg(target="js")
fn script_offset() -> Int32 {
  2
}

///|
#cfg(not(target="js"))
fn script_offset() -> Int32 {
  1
}

///|
let usage =
  #|Usage: moonsystemd <command> [options]
  #|  timespan [--json] <duration>
  #|  --version

///|
fn[T] usage_error(message : String) -> T raise @sd.ParseError {
  raise @sd.Invalid({ source: "cli", line: 1, column: 1, message, })
}

///|
fn run(args : Array[String]) -> String raise @sd.ParseError {
  match args {
    ["--version"] => "moonsystemd 0.1.0"
    [] | ["--help"] | ["-h"] => usage
    ["timespan", .. tail] => {
      let json = tail.contains("--json")
      let expr = tail
        .iter()
        .filter(fn(x) { x != "--json" && x != "--" })
        .to_array()
        .join(" ")
      let span = @sd.parse_timespan(expr)
      if json {
        Json::Json(span).stringify()
      } else {
        span.normalized()
      }
    }
    [other, ..] => usage_error("unknown command '\{other}'")
  }
}

///|
fn main {
  println(run(arguments())) catch {
    err => {
      println(err.diagnostic())
      @env.exit(2)
    }
  }
}
