///|
/// moonrun's Wasm-GC filesystem ABI passes strings as opaque UTF-16 handles.
#external
priv type Host

///|
fn begin_string() -> Host = "__moonbit_fs_unstable" "begin_create_string"

///|
fn put_char(out : Host, c : UInt16) -> Unit = "__moonbit_fs_unstable" "string_append_char"

///|
fn finish_string(out : Host) -> Host = "__moonbit_fs_unstable" "finish_create_string"

///|
fn begin_read(input : Host) -> Host = "__moonbit_fs_unstable" "begin_read_string"

///|
fn read_char(input : Host) -> Int32 = "__moonbit_fs_unstable" "string_read_char"

///|
fn finish_read(input : Host) -> Unit = "__moonbit_fs_unstable" "finish_read_string"

///|
fn gc_read(path : Host) -> Int32 = "__moonbit_fs_unstable" "read_file_to_bytes_new"

///|
fn gc_content() -> Host = "__moonbit_fs_unstable" "get_file_content"

///|
fn begin_bytes(input : Host) -> Host = "__moonbit_fs_unstable" "begin_read_byte_array"

///|
fn read_byte(input : Host) -> Int32 = "__moonbit_fs_unstable" "byte_array_read_byte"

///|
fn end_bytes(input : Host) -> Unit = "__moonbit_fs_unstable" "finish_read_byte_array"

///|
fn gc_is_dir(path : Host) -> Bool = "__moonbit_fs_unstable" "is_dir"

///|
fn gc_exists(path : Host) -> Bool = "__moonbit_fs_unstable" "path_exists"

///|
fn host_path(path : String) -> Host {
  let out = begin_string()
  for c in path.code_units() {
    put_char(out, c)
  }
  finish_string(out)
}

///|
fn from_host(data : Host) -> String {
  let input = begin_read(data)
  let buf = StringBuilder()
  let mut high = 0
  while true {
    let c = read_char(input)
    if c < 0 {
      break
    }
    if high != 0 {
      if c >= 0xdc00 && c <= 0xdfff {
        let scalar = 0x10000 + (high - 0xd800) * 1024 + c - 0xdc00
        buf.write_char(scalar.to_char().unwrap_or('\uFFFD'))
        high = 0
        continue
      }
      buf.write_char('\uFFFD')
      high = 0
    }
    if c >= 0xd800 && c <= 0xdbff {
      high = c
    } else {
      buf.write_char(c.to_char().unwrap_or('\uFFFD'))
    }
  }
  if high != 0 {
    buf.write_char('\uFFFD')
  }
  finish_read(input)
  buf.to_string()
}

///|
fn read_text(path : String) -> String raise @sd.ParseError {
  let file = host_path(path)
  if gc_read(file) != 0 {
    usage_error("cannot read file '\{path}'")
  }
  let input = begin_bytes(gc_content())
  let bytes = @buffer.Buffer()
  while true {
    let b = read_byte(input)
    if b < 0 {
      break
    }
    bytes.write_byte(b.to_byte())
  }
  end_bytes(input)
  decode_unit(bytes.to_bytes(), path)
}

///|
fn begin_list(input : Host) -> Host = "__moonbit_fs_unstable" "begin_read_string_array"

///|
fn read_item(input : Host) -> Host = "__moonbit_fs_unstable" "string_array_read_string"

///|
fn finish_list(input : Host) -> Unit = "__moonbit_fs_unstable" "finish_read_string_array"

///|
fn gc_list(path : Host) -> Int32 = "__moonbit_fs_unstable" "read_dir_new"

///|
fn gc_files() -> Host = "__moonbit_fs_unstable" "get_dir_files"

///|
fn listing(path : String) -> Array[String]? raise @sd.ParseError {
  let folder = host_path(path)
  if !gc_exists(folder) || !gc_is_dir(folder) {
    return None
  }
  if gc_list(folder) != 0 {
    usage_error("cannot read file '\{path}'")
  }
  let list = begin_list(gc_files())
  let files = []
  while true {
    let item = from_host(read_item(list))
    // moonrun uses this sentinel for the end of an external string array.
    if item == "ffi_end_of_/string_array" {
      break
    }
    files.push(item)
  }
  finish_list(list)
  Some(files)
}
