///|
fn basename(path : String) -> String {
  match path.rev_split_once("/") {
    Some((_, file)) => file.to_owned()
    None => path
  }
}

///|
fn hex_digit(c : Byte) -> Int32 {
  match c {
    b'0'..<=b'9' => c.to_int() - 48
    b'a'..<=b'f' => c.to_int() - 87
    b'A'..<=b'F' => c.to_int() - 55
    _ => -1
  }
}

///|
/// An unescaped dash denotes a path separator. A literal dash escaped
/// as \x2d must survive the operation. Hex escapes may encode UTF-8.
fn unescape_name(name : String) -> String {
  let bytes = @utf8.encode(name)
  let result = @buffer.Buffer()
  let mut i = 0
  while i < bytes.length() {
    let c = bytes[i]
    if c == b'\\' && i + 3 < bytes.length() && bytes[i + 1] == b'x' {
      let hi = hex_digit(bytes[i + 2])
      let lo = hex_digit(bytes[i + 3])
      if hi >= 0 && lo >= 0 {
        result.write_byte((hi * 16 + lo).to_byte())
        i += 4
        continue
      }
    }
    result.write_byte(if c == b'-' { b'/' } else { c })
    i += 1
  }
  @utf8.decode_lossy(result.to_bytes())
}

///|
priv struct Specifiers {
  name : String
  stem : String
  prefix : String
  instance : String
  tail : String
  unescaped_prefix : String
  unescaped_instance : String
  unescaped_tail : String
  path : String
}

///|
fn specifiers(name : String, instance : String?) -> Specifiers raise ParseError {
  let file = basename(name)
  let (stem, suffix) = match file.rev_split_once(".") {
    Some((stem, suffix)) => (stem.to_owned(), "." + suffix.to_owned())
    None => (file, "")
  }
  let (prefix, original) = match stem.split_once("@") {
    Some((prefix, original)) => (prefix.to_owned(), Some(original.to_owned()))
    None => (stem, None)
  }
  if instance is Some(value) &&
    (
      value.is_empty() ||
      value.contains("/") ||
      value.contains("\u0000") ||
      value.contains("\n")
    ) {
    raise Invalid({
      source: name,
      line: 1,
      column: 1,
      message: "expected a nonempty unit instance without '/'",
    })
  }
  let actual = if instance is Some(_) { instance } else { original }
  let id = actual.unwrap_or("")
  let stem = if actual is Some(_) { prefix + "@" + id } else { prefix }
  if @utf8.encode(stem + suffix).length() > 255 {
    raise Invalid({
      source: name,
      line: 1,
      column: 1,
      message: "instantiated unit name exceeds 255 bytes",
    })
  }
  let tail = match prefix.rev_split_once("-") {
    Some((_, tail)) => tail.to_owned()
    None => prefix
  }
  let unescaped_instance = unescape_name(id)
  let unescaped_prefix = unescape_name(prefix)
  let path = if id.is_empty() { unescaped_prefix } else { unescaped_instance }
  {
    name: stem + suffix,
    stem,
    prefix,
    instance: id,
    tail,
    unescaped_prefix,
    unescaped_instance,
    unescaped_tail: unescape_name(tail),
    path: if path.has_prefix("/") {
      path
    } else {
      "/" + path
    },
  }
}

///|
fn Specifiers::replacement(self : Specifiers, code : UInt16) -> String? {
  match code {
    '%' => Some("%")
    'n' => Some(self.name)
    'N' => Some(self.stem)
    'p' => Some(self.prefix)
    'P' => Some(self.unescaped_prefix)
    'i' => Some(self.instance)
    'I' => Some(self.unescaped_instance)
    'j' => Some(self.tail)
    'J' => Some(self.unescaped_tail)
    'f' => Some(self.path)
    't' => Some("/run")
    'S' => Some("/var/lib")
    'E' => Some("/etc")
    'C' => Some("/var/cache")
    'L' => Some("/var/log")
    'T' => Some("/tmp")
    'V' => Some("/var/tmp")
    _ => None
  }
}

///|
fn Specifiers::expand(
  self : Specifiers,
  value : String,
  source : String,
  line : Int32,
) -> String raise ParseError {
  guard value.find("%") is Some(first) else { return value }
  let output = StringBuilder()
  let mut anchor = 0
  let mut i = first
  let mut size = value.length()
  while i + 1 < value.length() {
    if value[i] != '%' {
      i += 1
      continue
    }
    if self.replacement(value[i + 1]) is Some(text) {
      size += text.length() - 2
      if size > 1048576 {
        raise Invalid({
          source,
          line,
          column: i + 1,
          message: "expanded value exceeds 1 Mi code units",
        })
      }
      output.write_view(value[anchor:i])
      output.write_string(text)
      anchor = i + 2
    }
    i += 2
  }
  output.write_view(value[anchor:])
  output.to_string()
}

///|
/// Expand host-independent system-manager specifiers in a single pass.
/// Unknown codes and a trailing percent are preserved verbatim.
pub fn expand_specifiers(
  value : String,
  unit_name : String,
  instance? : String,
) -> String raise ParseError {
  specifiers(unit_name, instance).expand(value, unit_name, 1)
}
