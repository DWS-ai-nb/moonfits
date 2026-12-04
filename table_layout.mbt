///|
priv enum CellLayout {
  Fixed(Char, UInt64)
  Variable(Char, Int32, UInt64?)
  Ascii(Char, String?)
}

///|
pub struct Column {
  index : Int32
  name : String
  unit : String?
  format : String
  dimensions : ArrayView[UInt64]
  offset : UInt64
  width : UInt64
  priv layout : CellLayout
  priv scale : Scaling
}

///|
pub struct TableReader {
  kind : HduKind
  columns : ArrayView[Column]
  row_count : UInt64
  row_width : UInt64
  priv io : Io
  priv data_start : UInt64
  priv heap : Range
}

///|
fn at(text : String, index : Int32) -> Char {
  text[index].to_int().unsafe_to_char()
}

///|
fn digits_end(text : String, start : Int32) -> Int32 {
  let mut end = start
  while end < text.length() && at(text, end) >= '0' && at(text, end) <= '9' {
    end += 1
  }
  end
}

///|
fn natural(text : StringView, label : String) -> UInt64 raise FitsError {
  let value = decimal(text, label)
  if value < 0L {
    raise Invalid("negative " + label)
  }
  value.reinterpret_as_uint64()
}

///|
fn dims(text : String) -> Array[UInt64] raise FitsError {
  let size = text.length()
  if size < 3 || at(text, 0) != '(' || at(text, size - 1) != ')' {
    raise Invalid("TDIM must be a parenthesized axis list")
  }
  let dimensions = []
  for token in text[1:size - 1].to_owned().split(",") {
    let dimension = natural(token.trim(chars=" "), "TDIM axis")
    if dimension == 0UL {
      raise Invalid("TDIM axis must be positive")
    }
    dimensions.push(dimension)
  }
  dimensions
}

///|
fn binary_unit(kind : Char) -> UInt64 raise FitsError {
  match kind {
    'X' => 0UL
    'A' | 'B' | 'L' => 1UL
    'I' => 2UL
    'J' | 'E' => 4UL
    'K' | 'D' | 'C' => 8UL
    'M' => 16UL
    _ => raise Unsupported("binary TFORM type \{kind}")
  }
}

///|
fn binary_length(kind : Char, count : UInt64) -> UInt64 raise FitsError {
  let width = binary_unit(kind)
  if kind == 'X' {
    (count >> 3) + (if (count & 7UL) == 0UL { 0UL } else { 1UL })
  } else {
    product(width, count, "binary field width")
  }
}

///|
fn binary_form(text : String) -> (CellLayout, UInt64) raise FitsError {
  let end = digits_end(text, 0)
  if end == text.length() {
    raise Invalid("missing binary TFORM type")
  }
  let repeat = if end == 0 { 1UL } else { natural(text[:end], "TFORM repeat") }
  let kind = at(text, end)
  if kind == 'P' || kind == 'Q' {
    if repeat > 1UL || end + 1 >= text.length() {
      raise Invalid("invalid variable-length TFORM")
    }
    let base = at(text, end + 1)
    ignore(binary_unit(base))
    let trailer = end + 2
    let maximum = if trailer < text.length() {
      let last = text.length() - 1
      if at(text, trailer) != '(' ||
        at(text, last) != ')' ||
        digits_end(text, trailer + 1) != last ||
        last == trailer + 1 {
        raise Invalid("invalid variable-length array maximum")
      }
      Some(natural(text[trailer + 1:last], "TFORM maximum"))
    } else {
      None
    }
    let width = if kind == 'P' { 4 } else { 8 }
    if repeat == 0UL {
      return (Fixed(base, 0UL), 0UL)
    }
    return (Variable(base, width, maximum), (2 * width).to_uint64())
  }
  if end + 1 != text.length() {
    raise Invalid("unexpected binary TFORM suffix")
  }
  (Fixed(kind, repeat), binary_length(kind, repeat))
}

///|
fn ascii_form(
  text : String,
  null_marker : String?,
) -> (CellLayout, UInt64) raise FitsError {
  if text.length() < 2 {
    raise Invalid("missing ASCII TFORM width")
  }
  let kind = at(text, 0)
  if !(kind is ('A' | 'I' | 'F' | 'E' | 'D')) {
    raise Unsupported("ASCII TFORM type \{kind}")
  }
  let end = digits_end(text, 1)
  if end == 1 {
    raise Invalid("missing ASCII TFORM width")
  }
  let width = natural(text[1:end], "TFORM width")
  if width == 0UL {
    raise Invalid("zero ASCII field width")
  }
  if kind is ('F' | 'E' | 'D') {
    if end + 1 >= text.length() ||
      at(text, end) != '.' ||
      digits_end(text, end + 1) != text.length() {
      raise Invalid("missing real ASCII TFORM precision")
    }
  } else if end != text.length() {
    raise Invalid("unexpected ASCII TFORM suffix")
  }
  (Ascii(kind, null_marker), width)
}

///|
fn columns(hdu : Hdu) -> Array[Column] raise FitsError {
  let header = hdu.header
  let count = header.unsigned("TFIELDS")
  if count > 999UL {
    raise Invalid("TFIELDS exceeds 999")
  }
  let fields : Array[Column] = []
  let mut next = 0UL
  for i in 0..<count.to_int() {
    let number = i + 1
    let format = header
      .required_text("TFORM\{number}")
      .trim(chars=" ")
      .to_owned()
    let name = header.string_value("TTYPE\{number}").unwrap_or("")
    let unit = header.string_value("TUNIT\{number}")
    let is_ascii = hdu.kind == AsciiTable
    let (layout, width) = if is_ascii {
      let key = "TNULL\{number}"
      let null_marker = if header.lookup(key) is Some(_) {
        Some(header.required_text(key))
      } else {
        None
      }
      ascii_form(format, null_marker)
    } else {
      binary_form(format)
    }
    let offset = if is_ascii {
      let position = header.unsigned("TBCOL\{number}")
      if position == 0UL {
        raise Invalid("TBCOL is one-based")
      }
      position - 1UL
    } else {
      next
    }
    if !enclosed(hdu.axes[0], offset, width) {
      raise Invalid("column exceeds NAXIS1 row width")
    }
    let shape : Array[UInt64] = match header.string_value("TDIM\{number}") {
      Some(value) => dims(value)
      None => []
    }
    if shape.length() != 0 && layout is Fixed(_, repeat) {
      let mut size = 1UL
      for dim in shape {
        size = product(size, dim, "TDIM axis product")
      }
      if size != repeat {
        raise Invalid("TDIM axis product differs from TFORM repeat")
      }
    }
    let scale = scaling(
      header,
      "TSCAL\{number}",
      "TZERO\{number}",
      if is_ascii {
        ""
      } else {
        "TNULL\{number}"
      },
    )
    fields.push({
      index: i,
      name,
      unit,
      format,
      dimensions: shape[:],
      offset,
      width,
      layout,
      scale,
    })
    next = offset + width
  }
  if hdu.kind == BinaryTable && next != hdu.axes[0] {
    raise Invalid("sum of binary field widths differs from NAXIS1")
  }
  fields
}

///|
pub fn FitsFile::table(
  self : FitsFile,
  index : Int32,
) -> TableReader raise FitsError {
  let hdu = self.hdu(index)
  if !(hdu.kind is (AsciiTable | BinaryTable)) {
    raise Unsupported("HDU is not a supported table")
  }
  let data_rows = hdu.data_range.length - hdu.parameters
  let heap_start = if hdu.header.lookup("THEAP") is Some(_) {
    hdu.header.unsigned("THEAP")
  } else {
    data_rows
  }
  if heap_start < data_rows || heap_start > hdu.data_range.length {
    raise Invalid("THEAP must be after the row area and within the HDU")
  }
  let schema = columns(hdu)
  {
    kind: hdu.kind,
    columns: schema[:],
    row_count: hdu.axes[1],
    row_width: hdu.axes[0],
    io: self.io,
    data_start: hdu.data_range.offset,
    heap: {
      offset: hdu.data_range.offset + heap_start,
      length: hdu.data_range.length - heap_start,
    },
  }
}
