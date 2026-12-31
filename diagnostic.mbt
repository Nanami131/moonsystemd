///|
/// A source position uses one-based lines and UTF-16 columns. In-memory
/// expressions have a descriptive source name in place of a filename.
#derive(Eq, @json.ToJson)
pub(all) struct Diagnostic {
  source : String
  line : Int32
  column : Int32
  message : String
}

///|
/// Write source, one-based line, column and message on one line.
pub impl Show for Diagnostic with fn output(self, logger) {
  logger.write_string(
    "\{self.source}:\{self.line}:\{self.column}: \{self.message}",
  )
}

///|
/// All public parsers raise the same typed, recoverable error.
pub(all) suberror ParseError {
  Invalid(Diagnostic)
}

///|
/// Return the structured failure, including its original source position.
/// Use this in a catch clause to collect errors without parsing display text.
pub fn ParseError::diagnostic(self : ParseError) -> Diagnostic {
  let Invalid(d) = self
  d
}

///|
/// Render the underlying diagnostic with its source location.
pub impl Show for ParseError with fn output(self, logger) {
  logger.write_object(self.diagnostic())
}
