///|
/// The standard asynchronous filesystem is available on native and WASI.
async fn read_text(path : String) -> String {
  @fs.read_text(path) catch {
    _ => usage_error("cannot read file '\{path}'")
  }
}
