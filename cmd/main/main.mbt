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
  #|  calendar [--from ISO8601-UTC] [--iterations N] [--json] <expr>
  #|  timespan [--json] <duration>
  #|  parse [--dropin FILE]... [--instance NAME] [--json] <unit-file>
  #|  --version

///|
fn[T] usage_error(message : String) -> T raise @sd.ParseError {
  raise @sd.Invalid({ source: "cli", line: 1, column: 1, message, })
}

///|
priv enum Command {
  Ready(String)
  Parse(Options)
}

///|
priv struct Input {
  path : String
  text : String
}

///|
fn prepare(args : Array[String]) -> Command raise @sd.ParseError {
  match args {
    ["--version"] => Ready("moonsystemd 0.1.0")
    [] | ["--help"] | ["-h"] => Ready(usage)
    ["parse", .. tail] => {
      let opts = parse_options(tail, ["--json", "--dropin", "--instance"])
      if opts.positional.length() != 1 {
        usage_error("parse requires one unit file")
      }
      Parse(opts)
    }
    ["calendar", .. tail] => Ready(calendar_command(tail))
    ["timespan", .. tail] => {
      let opts = parse_options(tail, ["--json"])
      let span = @sd.parse_timespan(opts.positional.join(" "))
      Ready(
        if opts.values.contains("--json") {
          Json::Json(span).stringify()
        } else {
          span.normalized()
        },
      )
    }
    [other, ..] => usage_error("unknown command '\{other}'")
  }
}

///|
fn Command::paths(self : Command) -> Array[String] {
  match self {
    Ready(_) => []
    Parse(opts) => opts.positional + opts.values.get_or_default("--dropin", [])
  }
}

///|
fn Command::finish(
  self : Command,
  files : Array[Input],
) -> String raise @sd.ParseError {
  match self {
    Ready(result) => result
    Parse(opts) => parse_command(opts, files)
  }
}

///|
fn report_error(e : Error) -> Unit {
  match e {
    @sd.Invalid(d) => println(d)
    _ => println(e.to_string())
  }
  @env.exit(2)
}

///|
#cfg(any(target="wasm-gc", target="js"))
fn main {
  try {
    let cmd = prepare(arguments())
    let files = []
    for path in cmd.paths() {
      files.push(Input::{ path, text: read_text(path), })
    }
    println(cmd.finish(files))
  } catch {
    e => report_error(e)
  }
}

///|
#cfg(any(target="native", target="wasm"))
async fn main {
  try {
    let cmd = prepare(arguments())
    let files = []
    for path in cmd.paths() {
      files.push(Input::{ path, text: read_text(path), })
    }
    println(cmd.finish(files))
  } catch {
    e => report_error(e)
  }
}
