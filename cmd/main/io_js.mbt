///|
/// Direct declarations of read-only Node built-ins. All interpretation of
/// file contents, including drop-in ordering, stays in MoonBit.
#module("node:fs")
extern "js" fn node_exists(path : String) -> Bool = "existsSync"

///|
#module("node:fs")
extern "js" fn node_read(path : String) -> Bytes = "readFileSync"

///|
fn read_text(path : String) -> String raise @sd.ParseError {
  if !node_exists(path) || node_exists(path + "/") {
    usage_error("cannot read file '\{path}'")
  }
  guard try_read(node_read, path) is [bytes] else {
    usage_error("cannot read file '\{path}'")
  }
  decode_unit(bytes, path)
}

///|
#module("node:fs")
extern "js" fn node_list(
  path : String,
  encoding : String,
) -> FixedArray[String] = "readdirSync"

///|
fn listing(path : String) -> Array[String]? raise @sd.ParseError {
  if node_exists(path + "/") {
    guard try_list(node_list, path) is [names] else {
      usage_error("cannot read file '\{path}'")
    }
    Some(names.iter().to_array())
  } else {
    None
  }
}

///|
/// A failed host call must not escape as an uncaught Node exception.
/// The outer array distinguishes a read error from an empty file or folder.
extern "js" fn try_read(
  read : (String) -> Bytes,
  path : String,
) -> FixedArray[Bytes] =
  #| (read, path) => { try { return [read(path)]; } catch { return []; } }

///|
extern "js" fn try_list(
  read : (String, String) -> FixedArray[String],
  path : String,
) -> FixedArray[FixedArray[String]] =
  #| (read, path) => { try { return [read(path, "utf8")]; } catch { return []; } }

///|
/// Let Node drain piped stdout before returning a nonzero status.
extern "js" fn finish_with(code : Int32) -> Unit =
  #| (code) => { process.exitCode = code; }
