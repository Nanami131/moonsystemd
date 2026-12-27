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
  #|  audit [--format json|sarif|text] <path...>
  #|  --version

///|
fn[T] usage_error(message : String) -> T raise @sd.ParseError {
  raise @sd.Invalid({ source: "cli", line: 1, column: 1, message, })
}

///|
priv enum Command {
  Ready(String)
  Parse(Options)
  Audit(Options)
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
    ["audit", .. tail] => {
      let opts = parse_options(tail, ["--format"])
      if opts.positional.is_empty() {
        usage_error("audit requires at least one file or directory")
      }
      if !["json", "sarif", "text"].contains(opts.get("--format", "text")) {
        usage_error("--format must be json, sarif or text")
      }
      Audit(opts)
    }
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
    Audit(opts) => opts.positional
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
    Audit(opts) => audit_command(opts, files)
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
/// Use the same strict UTF-8 policy as @fs.read_text. Node's default string
/// decoding would otherwise silently replace malformed input.
#cfg(any(target="wasm-gc", target="js"))
fn decode_unit(bytes : Bytes, path : String) -> String raise @sd.ParseError {
  @utf8.decode(bytes) catch {
    _ => usage_error("cannot read file '\{path}'")
  }
}

///|
#cfg(any(target="wasm-gc", target="js"))
fn main {
  try {
    let cmd = prepare(arguments())
    let files = []
    let queue = cmd.jobs()
    while queue.pop() is Some(job) {
      let path = job.path()
      if !(job is Read(_)) && listing(path) is Some(names) {
        queue_files(queue, job, names)
      } else {
        files.push(Input::{ path, text: read_text(path), })
      }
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
    let queue = cmd.jobs()
    while queue.pop() is Some(job) {
      let path = job.path()
      if !(job is Read(_)) && listing(path) is Some(names) {
        queue_files(queue, job, names)
      } else {
        files.push(Input::{ path, text: read_text(path), })
      }
    }
    println(cmd.finish(files))
  } catch {
    e => report_error(e)
  }
}
