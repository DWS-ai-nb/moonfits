///|
fn natural(text : StringView) -> UInt64 raise @fits.FitsError {
  @string.parse_uint64(text) catch {
    _ => raise @fits.Invalid("expected unsigned decimal argument")
  }
}

///|
fn int_arg(text : String) -> Int32 raise @fits.FitsError {
  let value = natural(text[:])
  if value > 2147483647UL {
    raise @fits.Invalid("argument exceeds Int32")
  }
  value.to_int()
}

///|
fn axes(text : String) -> Array[UInt64] raise @fits.FitsError {
  if text == "-" {
    return []
  }
  let result = []
  for field in text.split(",") {
    result.push(natural(field))
  }
  result
}

///|
fn double_arg(text : String) -> Double raise @fits.FitsError {
  @string.parse_double(text[:]) catch {
    _ => raise @fits.Invalid("expected decimal real argument")
  }
}

///|
fn kind_name(kind : @fits.HduKind) -> String {
  match kind {
    Primary => "PRIMARY"
    Image => "IMAGE"
    AsciiTable => "TABLE"
    BinaryTable => "BINTABLE"
    RandomGroups => "RANDOM_GROUPS"
    CompressedImage => "COMPRESSED_IMAGE"
    CompressedTable => "COMPRESSED_TABLE"
    Extension(name) => name
  }
}

///|
fn hdu_summary(hdu : @fits.Hdu) -> Json {
  {
    "type": kind_name(hdu.kind),
    "name": hdu.header.string_value("EXTNAME").unwrap_or(""),
    "bitpix": hdu.bitpix,
    "axes": hdu.axes.map(axis => Json::string(axis.to_string())),
    "header_offset": hdu.header_range.offset.to_string(),
    "header_bytes": hdu.header_range.length.to_string(),
    "data_offset": hdu.data_range.offset.to_string(),
    "data_bytes": hdu.data_range.length.to_string(),
  }
}

///|
fn field_summary(column : @fits.Column) -> Json {
  {
    "index": column.index,
    "name": column.name,
    "unit": match column.unit {
      Some(value) => Json::string(value)
      None => Json::null()
    },
    "format": column.format,
    "dimensions": column.dimensions.map(axis => Json::string(axis.to_string())),
    "offset": column.offset.to_string(),
    "width": column.width.to_string(),
  }
}

///|
fn real_json(value : Double) -> Json {
  if value.is_nan() {
    Json::string("NaN")
  } else if value.is_inf() {
    Json::string(if value < 0.0 { "-Infinity" } else { "Infinity" })
  } else {
    Json::number(value)
  }
}

///|
fn value_json(value : @fits.Value) -> Json {
  match value {
    Missing => Json::null()
    Flag(value) => Json::boolean(value)
    IntValue(value) => Json::string(value.to_string())
    UIntValue(value) => Json::string(value.to_string())
    FloatValue(value) => real_json(value)
    ComplexValue(real, imaginary) =>
      Json::array([real_json(real), real_json(imaginary)])
    StringValue(value) => Json::string(value)
    Sequence(values) => Json::array(values.map(value_json))
  }
}

///|
fn status(value : @fits.CheckStatus) -> String {
  match value {
    Match => "match"
    Mismatch => "mismatch"
    Absent => "absent"
  }
}

///|
fn checksum(
  file : @fits.FitsFile,
  args : ArrayView[String],
) -> (String, Json) raise @fits.FitsError {
  let selected = if args.length() == 1 {
    Array::makei(file.hdus.length(), index => index)
  } else {
    [int_arg(args[1])]
  }
  let entries = []
  let mut mismatch = false
  for index in selected {
    let report = file.verify_checksum(index)
    mismatch = mismatch ||
      report.data == @fits.Mismatch ||
      report.hdu == @fits.Mismatch
    let item : Json = {
      "index": index,
      "datasum": status(report.data),
      "checksum": status(report.hdu),
    }
    entries.push(item)
  }
  (if mismatch { "mismatch" } else { "ok" }, Json::array(entries))
}

///|
fn handle(
  source : @fits.Source,
  args : ArrayView[String],
) -> Json raise @fits.FitsError {
  let preserve = !args.is_empty() && args[0] == "--preserve-malformed-cards"
  let args = if preserve { args[1:] } else { args }
  let limits = { ..@fits.default_limits(), preserve_malformed_cards: preserve, }
  let file = @fits.open_fits(source, limits~)
  let (status, data) = match args {
    ["info"] => ("ok", Json::array(file.hdus.map(hdu_summary)))
    ["header", index] => {
      let hdu = file.hdu(int_arg(index))
      ("ok", Json::array(hdu.header.cards.map(card => Json::string(card.raw))))
    }
    ["schema", index] => {
      let table = file.table(int_arg(index))
      let data : Json = {
        "rows": table.row_count.to_string(),
        "row_bytes": table.row_width.to_string(),
        "columns": table.columns.map(field_summary),
      }
      ("ok", data)
    }
    ["pixels", index, start, count, physical] => {
      let image = file.image(int_arg(index))
      let values = image.read_linear(
        natural(start[:]),
        int_arg(count),
        physical=physical == "scaled",
      )
      ("ok", Json::array(values.map(value_json)))
    }
    ["window", index, origin, shape, physical] => {
      let image = file.image(int_arg(index))
      let values = image.read_window(
        axes(origin)[:],
        axes(shape)[:],
        physical=physical == "scaled",
      )
      ("ok", Json::array(values.map(value_json)))
    }
    ["world", index, x, y] => {
      let header = file.hdu(int_arg(index)).header
      let wcs = @fits.celestial_wcs(header)
      let at = wcs.pixel_to_sky({ x: double_arg(x), y: double_arg(y), })
      let data : Json = { "longitude": at.longitude, "latitude": at.latitude }
      ("ok", data)
    }
    ["sky", index, longitude, latitude, width, height, physical] => {
      let window = file.sky_cutout(
        int_arg(index),
        { longitude: double_arg(longitude), latitude: double_arg(latitude), },
        int_arg(width),
        int_arg(height),
        physical=physical == "scaled",
      )
      let data : Json = {
        "origin": [window.origin_x.to_string(), window.origin_y.to_string()],
        "shape": [window.width, window.height],
        "center_pixel": [window.center_pixel.x, window.center_pixel.y],
        "values": window.values.map(value_json),
      }
      ("ok", data)
    }
    ["export-sky", index, longitude, latitude, width, height] => {
      let data = file.sky_cutout_fits(
        int_arg(index),
        { longitude: double_arg(longitude), latitude: double_arg(latitude), },
        int_arg(width),
        int_arg(height),
      )
      ("ok", Json::string(@base64.encode(data[:])))
    }
    ["column", index, column, row, count, physical] => {
      let table = file.table(int_arg(index))
      let column = if column.has_prefix("#") {
        int_arg(column[1:].to_owned())
      } else {
        guard table.column_index(column) is Some(found) else {
          raise @fits.Invalid("unknown column name")
        }
        found
      }
      let values = table.read_column(
        column,
        natural(row[:]),
        int_arg(count),
        physical=physical == "scaled",
      )
      ("ok", Json::array(values.map(value_json)))
    }
    ["checksum"] | ["checksum", _] => checksum(file, args)
    _ => raise @fits.Invalid("incorrect command and arguments")
  }
  let io = file.stats()
  {
    "status": status,
    "data": data,
    "io": {
      "reads": io.requests.to_string(),
      "bytes": io.bytes_read.to_string(),
    },
  }
}
