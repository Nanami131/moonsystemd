///|
/// Direct declarations of read-only Node built-ins. All interpretation of
/// file contents, including drop-in ordering, stays in MoonBit.
#module("node:fs")
extern "js" fn node_exists(path : String) -> Bool = "existsSync"

///|
#module("node:fs")
extern "js" fn node_read(path : String, encoding : String) -> String = "readFileSync"

///|
fn read_text(path : String) -> String raise @sd.ParseError {
  if !node_exists(path) || node_exists(path + "/") {
    usage_error("cannot read file '\{path}'")
  }
  node_read(path, "utf8")
}
