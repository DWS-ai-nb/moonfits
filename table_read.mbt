///|
priv struct ValueBudget {
  mut remaining : Int32
}

///|
fn ValueBudget::take(
  self : ValueBudget,
  count : UInt64,
) -> Int32 raise FitsError {
  let size = checked_count(count, self.remaining, "table value budget")
  self.remaining -= size
  size
}

///|
fn ascii_cell(
  data : Bytes,
  kind : Char,
  null_marker : String?,
  scale : Scaling,
  physical : Bool,
) -> Value raise FitsError {
  let text = ascii(data[:], "ASCII table field")
  let number = text.trim(chars=" ")
  if physical && null_marker is Some(marker) && number == marker.trim(chars=" ") {
    return Missing
  }
  if kind == 'A' {
    return StringValue(text.trim_end(chars=" ").to_owned())
  }
  if number.is_empty() {
    return Missing
  }
  if kind == 'I' {
    scaled_int(decimal(number, "ASCII cell"), 1, scale, physical)
  } else {
    scaled_real(floating(number, "ASCII cell"), scale, physical)
  }
}

///|
fn binary_string(data : BytesView) -> Value raise FitsError {
  let mut length = data.length()
  for i in 0..<data.length() {
    if data[i] == 0 {
      length = i
      break
    }
  }
  StringValue(
    ascii(data[:length], "binary table string").trim_end(chars=" ").to_owned(),
  )
}

///|
fn complex_component(
  value : Double,
  scale : Scaling,
  physical : Bool,
) -> Double {
  if physical && (scale.factor != 1.0 || scale.offset != 0.0) {
    value * scale.factor + scale.offset
  } else {
    value
  }
}

///|
fn binary_atom(
  data : BytesView,
  kind : Char,
  index : Int32,
  width : Int32,
  scale : Scaling,
  physical : Bool,
) -> Value raise FitsError {
  let offset = index * width
  match kind {
    'L' =>
      match data[offset] {
        84 => Flag(true)
        70 => Flag(false)
        0 => Missing
        _ => raise Invalid("invalid binary logical value")
      }
    'X' => Flag(((data[index / 8].to_int() >> (7 - index % 8)) & 1) == 1)
    'B' => scaled_int(data[offset].to_int().to_int64(), width, scale, physical)
    'I' | 'J' | 'K' =>
      scaled_int(signed_be(data, offset, width), width, scale, physical)
    'E' | 'D' => scaled_real(real_be(data, offset, width), scale, physical)
    'C' | 'M' => {
      let component = width / 2
      ComplexValue(
        complex_component(real_be(data, offset, component), scale, physical),
        complex_component(
          real_be(data, offset + component, component),
          scale,
          physical,
        ),
      )
    }
    _ => raise Unsupported("binary cell type \{kind}")
  }
}

///|
fn binary_cell(
  data : Bytes,
  kind : Char,
  count : Int32,
  scale : Scaling,
  physical : Bool,
  vector : Bool,
) -> Value raise FitsError {
  if kind == 'A' {
    return binary_string(data[:])
  }
  let width = binary_unit(kind).to_int()
  if count == 1 && !vector && kind != 'X' {
    return binary_atom(data[:], kind, 0, width, scale, physical)
  }
  let values = Array(capacity=count)
  for i in 0..<count {
    values.push(binary_atom(data[:], kind, i, width, scale, physical))
  }
  Sequence(values)
}

///|
fn TableReader::cell(
  self : TableReader,
  row : UInt64,
  field : Column,
  budget : ValueBudget,
  physical : Bool,
) -> Value raise FitsError {
  let start = self.data_start + row * self.row_width + field.offset
  match field.layout {
    Ascii(kind, marker) => {
      ignore(budget.take(if kind == 'A' { field.width } else { 1UL }))
      ascii_cell(
        self.io.exact(start, field.width),
        kind,
        marker,
        field.scale,
        physical,
      )
    }
    Fixed(kind, count) => {
      let size = budget.take(count)
      binary_cell(
        self.io.exact(start, field.width),
        kind,
        size,
        field.scale,
        physical,
        field.dimensions.length() > 0,
      )
    }
    Variable(kind, width, maximum) => {
      let data = self.io.exact(start, field.width)
      let count = signed_be(data[:], 0, width)
      if count < 0L {
        raise Invalid("negative heap element count")
      }
      if count == 0L {
        return binary_cell(b"", kind, 0, field.scale, physical, true)
      }
      let offset = signed_be(data[:], width, width)
      if offset < 0L {
        raise Invalid("negative heap offset")
      }
      let count = count.reinterpret_as_uint64()
      let offset = offset.reinterpret_as_uint64()
      if maximum is Some(limit) && count > limit {
        raise Invalid("heap element count exceeds the TFORM maximum")
      }
      let size = budget.take(count)
      let length = binary_length(kind, count)
      if !enclosed(self.heap.length, offset, length) {
        raise Invalid("heap array is outside the table heap")
      }
      let bytes = self.io.exact(self.heap.offset + offset, length)
      binary_cell(bytes, kind, size, field.scale, physical, true)
    }
  }
}

///|
pub fn TableReader::column_index(self : TableReader, name : String) -> Int32? {
  let name = name.to_upper()
  for field in self.columns {
    if field.name.to_upper() == name {
      return Some(field.index)
    }
  }
  None
}

///|
pub fn TableReader::read_cell(
  self : TableReader,
  row : UInt64,
  column : Int32,
  physical~ : Bool = true,
) -> Value raise FitsError {
  let result = self.read_column(column, row, 1, physical~)
  result[0]
}

///|
/// Fetch one field per selected row, then fetch heap elements only for nonempty P/Q cells.
pub fn TableReader::read_column(
  self : TableReader,
  column : Int32,
  start : UInt64,
  rows : Int32,
  physical~ : Bool = true,
) -> Array[Value] raise FitsError {
  if column < 0 ||
    column >= self.columns.length() ||
    rows < 0 ||
    !enclosed(self.row_count, start, rows.to_uint64()) {
    raise Invalid("table row or column outside layout")
  }
  let budget = { remaining: self.io.limits.max_values, }
  ignore(budget.take(rows.to_uint64()))
  let field = self.columns[column]
  let result = Array(capacity=rows)
  for i in 0..<rows {
    result.push(self.cell(start + i.to_uint64(), field, budget, physical))
  }
  result
}
