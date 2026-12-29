///|
priv struct Options {
  values : Map[String, Array[String]]
  positional : Array[String]
}

///|
fn Options::get(self : Options, name : String, default : String) -> String {
  match self.values.get(name) {
    Some(entries) => entries[entries.length() - 1]
    None => default
  }
}

///|
fn parse_options(
  args : ArrayView[String],
  allowed : Array[String],
) -> Options raise @sd.ParseError {
  let values : Map[String, Array[String]] = Map([])
  let positional = []
  let mut i = 0
  let mut literal = false
  while i < args.length() {
    let arg = args[i]
    i += 1
    if literal || !arg.has_prefix("--") {
      positional.push(arg)
      continue
    }
    if arg == "--" {
      literal = true
      continue
    }
    let (key, inline) = match arg.split_once("=") {
      Some((k, v)) => (k.to_owned(), Some(v.to_owned()))
      None => (arg, None)
    }
    if !allowed.contains(key) {
      usage_error("unknown option '\{key}'")
    }
    let value = if key == "--json" || key == "--layered" {
      if inline is Some(_) {
        usage_error("\{key} takes no value")
      }
      "true"
    } else if inline is Some(v) {
      v
    } else {
      if i == args.length() || args[i].has_prefix("--") {
        usage_error("missing value for \{key}")
      }
      i += 1
      args[i - 1]
    }
    let list = values.get_or_init(key, fn() { [] })
    list.push(value)
    // Permit --dropin a.conf b.conf as well as repeated --dropin flags.
    if key == "--dropin" {
      while i < args.length() &&
            !args[i].has_prefix("--") &&
            args[i].has_suffix(".conf") {
        list.push(args[i])
        i += 1
      }
    }
  }
  { values, positional, }
}

///|
fn iteration_count(s : String) -> Int32 raise @sd.ParseError {
  if s.is_empty() {
    usage_error("missing iteration count")
  }
  let mut n = 0
  for i in 0..<s.length() {
    if s[i] < '0' || s[i] > '9' {
      usage_error("--iterations expects a nonnegative integer")
    }
    n = n * 10 + s[i].to_int() - 48
    if n > 100000 {
      usage_error("--iterations exceeds 100000")
    }
  }
  n
}

///|
fn calendar_command(args : ArrayView[String]) -> String raise @sd.ParseError {
  let opts = parse_options(args, ["--json", "--from", "--iterations"])
  let from = opts.get("--from", "1970-01-01T00:00:00Z")
  let iterations = iteration_count(opts.get("--iterations", "1"))
  let cal = @sd.parse_calendar(opts.positional.join(" "))
  let next = cal.next_utc(from, iterations~)
  if opts.values.contains("--json") {
    let output : Json = {
      "normalized": Json::string(cal.normalized()),
      "next_utc": Json::Json(next),
    }
    output.stringify()
  } else {
    let times = if next.is_empty() { "[]" } else { next.join("\n") }
    "Normalized: \{cal}\nNext UTC: \{times}"
  }
}
