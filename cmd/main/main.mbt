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
  #|  timers [--layered] [--from ISO8601-UTC] [--iterations N] [--json] <path...>
  #|  timespan [--json] <duration>
  #|  parse [--dropin FILE]... [--instance NAME] [--json] <unit-file>
  #|  audit [--layered] [--format json|sarif|text] [--fail-on error|warning|never] <path...>
  #|  diff [--format json|text] [--fail-on regression|change|never] <before> <after>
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
  Diff(Options)
  Timers(Options)
}

///|
type Input = @sd.UnitSource

///|
fn prepare(args : Array[String]) -> Command raise @sd.ParseError {
  match args {
    ["--version"] => Ready("moonsystemd 0.1.0")
    [] | ["--help"] | ["-h"] => Ready(usage)
    ["audit", .. tail] => {
      let opts = parse_options(tail, ["--format", "--fail-on", "--layered"])
      if opts.positional.is_empty() {
        usage_error("audit requires at least one file or directory")
      }
      if !["json", "sarif", "text"].contains(opts.get("--format", "text")) {
        usage_error("--format must be json, sarif or text")
      }
      if !["never", "error", "warning"].contains(opts.get("--fail-on", "never")) {
        usage_error("audit --fail-on must be error, warning or never")
      }
      Audit(opts)
    }
    ["diff", .. tail] => {
      let opts = parse_options(tail, ["--format", "--fail-on"])
      if opts.positional.length() != 2 {
        usage_error("diff requires two paths: before and after")
      }
      if !["json", "text"].contains(opts.get("--format", "text")) {
        usage_error("diff --format must be json or text")
      }
      if !["never", "regression", "change"].contains(
          opts.get("--fail-on", "never"),
        ) {
        usage_error("diff --fail-on must be regression, change or never")
      }
      Diff(opts)
    }
    ["timers", .. tail] => {
      let opts = parse_options(tail, [
        "--layered", "--json", "--from", "--iterations",
      ])
      if opts.positional.is_empty() {
        usage_error("timers requires at least one file or directory")
      }
      Timers(opts)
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
    Audit(opts) | Diff(opts) | Timers(opts) => opts.positional
    Parse(opts) => opts.positional + opts.values.get_or_default("--dropin", [])
  }
}

///|
priv struct Output {
  text : String
  rejected : Bool
}

///|
fn Command::evaluate(
  self : Command,
  files : Array[Input],
  previous~ : Array[Input] = [],
) -> Output raise @sd.ParseError {
  match self {
    Ready(text) => { text, rejected: false, }
    Audit(opts) => audit_command(opts, files)
    Diff(opts) => diff_command(opts, previous, files)
    Timers(opts) => {
      let units = snapshot(files, layered=opts.values.contains("--layered"))
      let forecast = @sd.forecast(
        units,
        opts.get("--from", "1970-01-01T00:00:00Z"),
        iterations=iteration_count(opts.get("--iterations", "1")),
      )
      let text = if opts.values.contains("--json") {
        Json::Json(forecast).stringify()
      } else {
        forecast.render()
      }
      { text, rejected: false, }
    }
    Parse(opts) => { text: parse_command(opts, files), rejected: false, }
  }
}

///|
fn Output::emit(self : Output) -> Unit {
  println(self.text)
  if self.rejected {
    finish_with(1)
  }
}

///|
#cfg(not(target="js"))
fn finish_with(code : Int32) -> Unit {
  @env.exit(code)
}

///|
fn report_error(e : Error) -> Unit {
  match e {
    @sd.Invalid(d) => println(d)
    _ => println(e.to_string())
  }
  finish_with(2)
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
    let previous = read_files(cmd.previous())
    cmd.evaluate(read_files(cmd.jobs()), previous~).emit()
  } catch {
    e => report_error(e)
  }
}

///|
#cfg(any(target="native", target="wasm"))
async fn main {
  try {
    let cmd = prepare(arguments())
    let previous = read_files(cmd.previous())
    cmd.evaluate(read_files(cmd.jobs()), previous~).emit()
  } catch {
    e => report_error(e)
  }
}

///|
#cfg(any(target="wasm-gc", target="js"))
fn read_files(queue : Array[Job]) -> Array[Input] raise @sd.ParseError {
  let files = []
  while queue.pop() is Some(job) {
    let path = job.path()
    if !(job is Read(_)) && listing(path) is Some(names) {
      queue_files(queue, job, names)
    } else {
      files.push(Input::{ path, text: read_text(path), })
    }
  }
  files
}
