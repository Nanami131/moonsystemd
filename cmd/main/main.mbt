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
fn main {
  match arguments() {
    ["--version"] => println("moonsystemd 0.1.0")
    [] | ["--help"] | ["-h"] => println("Usage: moonsystemd --version")
    [other, ..] => {
      let d : @sd.Diagnostic = {
        source: "cli",
        line: 1,
        column: 1,
        message: "unknown command '\{other}'",
      }
      println(d)
      @env.exit(2)
    }
  }
}
