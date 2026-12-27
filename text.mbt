///|
fn is_digit(c : UInt16) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn is_space(c : UInt16) -> Bool {
  c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

///|
fn skip_space(s : String, offset : Int32) -> Int32 {
  let mut i = offset
  while i < s.length() && is_space(s[i]) {
    i += 1
  }
  i
}

///|
fn pad(n : Int32, width : Int32) -> String {
  let digits = n.to_string()
  if digits.length() >= width {
    digits
  } else {
    "0".repeat(width - digits.length()) + digits
  }
}
