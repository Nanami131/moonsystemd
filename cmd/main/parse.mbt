///|
fn Input::parse(self : Input) -> @sd.UnitFile raise @sd.ParseError {
  @sd.parse_unit(self.text, name=self.path)
}

///|
fn parse_command(
  opts : Options,
  files : Array[Input],
) -> String raise @sd.ParseError {
  let base = files[0].parse()
  let overlays = files[1:].map(file => file.parse())
  let merged = @sd.merge_dropins(base, overlays)
  let unit = if opts.values.contains("--instance") {
    merged.instantiate(opts.get("--instance", ""))
  } else {
    merged
  }
  if opts.values.contains("--json") {
    Json::Json(unit).stringify()
  } else {
    unit.render()
  }
}
