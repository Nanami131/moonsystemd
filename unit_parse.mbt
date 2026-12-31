///|
/// One logical assignment. Position is the beginning of its physical key,
/// including when the value continues across comments and subsequent lines.
#derive(Eq, @json.ToJson)
pub struct Assignment {
  section : String
  key : String
  value : String
  source : String
  line : Int32
  column : Int32
}

///|
fn[T] unit_error(
  source : String,
  line : Int32,
  column : Int32,
  message : String,
) -> T raise ParseError {
  raise Invalid({ source, line, column, message, })
}

///|
fn check_identifier(
  name : StringView,
  source : String,
  line : Int32,
  column : Int32,
) -> Unit raise ParseError {
  if name.is_empty() {
    unit_error(source, line, column, "missing identifier")
  }
  for j in 0..<name.length() {
    let c = name[j]
    if !(is_digit(c) ||
      (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      c == '_' ||
      c == '-' ||
      c == '.') {
      unit_error(source, line, column + j, "invalid character in identifier")
    }
  }
}

///|
/// Keep a block per physical header, including repeated and empty sections.
/// A long section name is hashed once per header, never once per key.
priv struct SectionBlock {
  name : String
  entries : Array[Assignment]
}

///|
fn parse_logical(
  text : StringView,
  source : String,
  line : Int32,
  column : Int32,
  blocks : Array[SectionBlock],
) -> Unit raise ParseError {
  if text.has_prefix("[") {
    if !text.has_suffix("]") {
      unit_error(source, line, column, "section header must end with ']'")
    }
    let inner = text[1:text.length() - 1]
    let left = inner.trim_start()
    let name = left.trim_end()
    check_identifier(
      name,
      source,
      line,
      column + 1 + inner.length() - left.length(),
    )
    blocks.push({ name: name.to_owned(), entries: [], })
    return
  }
  guard text.split_once("=") is Some((key, value)) else {
    unit_error(source, line, column, "expected Key=Value")
  }
  let key = key.trim_end()
  check_identifier(key, source, line, column)
  guard blocks.last() is Some(block) else {
    unit_error(source, line, column, "assignment outside a [Section]")
  }
  block.entries.push({
    section: block.name,
    key: key.to_owned(),
    value: value.trim().to_owned(),
    source,
    line,
    column,
  })
}

///|
/// Parse from memory. Supply a unit name for templates and graph analysis.
/// `source` is the original path used in diagnostics, including for drop-ins.
///
/// The name defaults to `anonymous.service`. Pass the original path when
/// you need the basename for activation resolution and the path for errors.
///
/// ```mbt check
/// test {
///   let u = @moonsystemd.parse_unit(
///     "[Service]\nExecStart=/bin/true",
///     name="lib/job.service",
///   )
///   assert_eq(u.name, "job.service")
///   assert_eq(u.entries("Service", "ExecStart")[0].source, "lib/job.service")
/// }
/// ```
pub fn parse_unit(
  text : String,
  name~ : String = "anonymous.service",
  source? : String,
) -> UnitFile raise ParseError {
  let source = source.unwrap_or(name)
  let blocks : Array[SectionBlock] = []
  let mut count = 0
  let pending = StringBuilder()
  let mut length = 0
  let mut start = 0
  let mut column = 1
  let mut line = 0
  for raw in text.split("\n") {
    line += 1
    let raw = if line == 1 && raw.has_prefix("\uFEFF") { raw[1:] } else { raw }
    if raw.length() > 1048576 {
      unit_error(source, line, 1, "physical line exceeds 1 Mi code units")
    }
    if raw.find("\u0000") is Some(at) {
      unit_error(source, line, at + 1, "NUL in unit file")
    }
    let left = raw.trim_start(chars=" \t\r")
    if left.is_empty() || left.has_prefix("#") || left.has_prefix(";") {
      continue
    }
    if count >= 65536 {
      unit_error(source, line, 1, "too many unit entries")
    }
    if start == 0 {
      start = line
      column = raw.length() - left.length() + 1
    }
    let part = left.trim_end(chars=" \t\r")
    let mut stop = part.length()
    while stop > 0 && part[stop - 1] == '\\' {
      stop -= 1
    }
    let continued = (part.length() - stop) % 2 == 1
    length += part.length()
    if length > 1048576 {
      unit_error(source, start, column, "logical line exceeds 1 Mi code units")
    }
    if continued {
      pending.write_view(part[:part.length() - 1].trim_end())
      pending.write_char(' ')
      continue
    }
    let logical = if pending.is_empty() {
      part
    } else {
      pending.write_view(part)
      let value = pending.to_string()
      pending.reset()
      value[:]
    }
    parse_logical(logical, source, start, column, blocks)
    count += 1
    start = 0
    length = 0
  }
  if start != 0 {
    unit_error(source, start, column, "unterminated line continuation")
  }
  build_unit(basename(name), source, blocks, None)
}
