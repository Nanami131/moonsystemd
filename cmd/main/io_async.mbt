///|
/// The standard asynchronous filesystem is available on native and WASI.
async fn read_text(path : String) -> String {
  @fs.read_text(path) catch {
    _ => usage_error("cannot read file '\{path}'")
  }
}

///|
async fn listing(path : String) -> Array[String]? {
  try {
    if @fs.kind(path, follow_symlink=true) == Directory {
      Some(@fs.readdir(path))
    } else {
      None
    }
  } catch {
    _ => usage_error("cannot read file '\{path}'")
  }
}

///|
async fn read_files(queue : Array[Job]) -> Array[Input] {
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
