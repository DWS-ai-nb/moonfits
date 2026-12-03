///|
#derive(Eq, Debug)
pub(all) enum Value {
  Missing
  Flag(Bool)
  IntValue(Int64)
  UIntValue(UInt64)
  FloatValue(Double)
  ComplexValue(Double, Double)
  StringValue(String)
  Sequence(Array[Value])
}

///|
priv struct Scaling {
  factor : Double
  offset : Double
  null_value : Int64?
  unsigned_offset : UInt64?
}

///|
fn scaling(
  header : Header,
  factor : String,
  zero : String,
  null_name : String,
) -> Scaling raise FitsError {
  let null_value = if header.lookup(null_name) is None {
    None
  } else {
    Some(header.integer(null_name))
  }
  let unsigned_offset = match header.lookup(zero) {
    Some({ value: Integer(value), .. }) if value > 0L =>
      Some(value.reinterpret_as_uint64())
    Some({ value: Unsigned(value), .. }) => Some(value)
    _ => None
  }
  {
    factor: header.real_default(factor, 1.0),
    offset: header.real_default(zero, 0.0),
    null_value,
    unsigned_offset,
  }
}

///|
fn scaled_int(
  value : Int64,
  bytes : Int32,
  scaling : Scaling,
  physical : Bool,
) -> Value {
  if !physical {
    return IntValue(value)
  }
  if scaling.null_value == Some(value) {
    return Missing
  }
  if scaling.factor == 1.0 {
    if scaling.offset == 0.0 {
      return IntValue(value)
    }
    if bytes > 1 && scaling.unsigned_offset == Some(1UL << (bytes * 8 - 1)) {
      let mask = 1UL << (bytes * 8 - 1)
      return UIntValue(value.reinterpret_as_uint64() + mask)
    }
  }
  FloatValue(value.to_double() * scaling.factor + scaling.offset)
}

///|
fn real_be(bytes : BytesView, start : Int32, width : Int32) -> Double {
  let bits = big_endian(bytes, start, width)
  if width == 8 {
    bits.reinterpret_as_double()
  } else {
    @float.Float::reinterpret_from_uint(bits.to_uint()).to_double()
  }
}

///|
fn scaled_real(real : Double, scaling : Scaling, physical : Bool) -> Value {
  if !physical || (scaling.factor == 1.0 && scaling.offset == 0.0) {
    FloatValue(real)
  } else {
    FloatValue(real * scaling.factor + scaling.offset)
  }
}

///|
pub struct ImageReader {
  axes : ArrayView[UInt64]
  bitpix : Int32
  priv io : Io
  priv data : Range
  priv scale : Scaling
  priv width : Int32
}

///|
pub fn FitsFile::image(
  self : FitsFile,
  index : Int32,
) -> ImageReader raise FitsError {
  let hdu = self.hdu(index)
  if !(hdu.kind is (Primary | Image)) {
    raise Unsupported("HDU is not an uncompressed image")
  }
  let scale = scaling(hdu.header, "BSCALE", "BZERO", "BLANK")
  if hdu.bitpix < 0 && scale.null_value is Some(_) {
    raise Invalid("BLANK is defined for integer images")
  }
  {
    axes: hdu.axes,
    bitpix: hdu.bitpix,
    io: self.io,
    data: hdu.data_range,
    scale,
    width: hdu.bitpix.abs() / 8,
  }
}

///|
fn ImageReader::append_run(
  self : ImageReader,
  start : UInt64,
  count : Int32,
  out : Array[Value],
  physical : Bool,
) -> Unit raise FitsError {
  let width = self.width.to_uint64()
  if !enclosed(self.data.length / width, start, count.to_uint64()) {
    raise Invalid("pixel range is outside image data")
  }
  let bytes = self.io.exact(
    self.data.offset + start * width,
    count.to_uint64() * width,
  )
  for i in 0..<count {
    let offset = i * self.width
    let value = if self.bitpix < 0 {
      scaled_real(real_be(bytes[:], offset, self.width), self.scale, physical)
    } else {
      let raw = if self.bitpix == 8 {
        bytes[offset].to_int().to_int64()
      } else {
        signed_be(bytes[:], offset, self.width)
      }
      scaled_int(raw, self.width, self.scale, physical)
    }
    out.push(value)
  }
}

///|
/// Read a contiguous run of pixels in FITS order. With physical=false, return stored values.
pub fn ImageReader::read_linear(
  self : ImageReader,
  start : UInt64,
  count : Int32,
  physical~ : Bool = true,
) -> Array[Value] raise FitsError {
  if count < 0 || count > self.io.limits.max_values {
    raise Limit("pixel value count")
  }
  let result = Array(capacity=count)
  self.append_run(start, count, result, physical)
  result
}

///|
/// Extract a zero-based N-dimensional window with axis 1 varying fastest in the result.
pub fn ImageReader::read_window(
  self : ImageReader,
  origin : ArrayView[UInt64],
  shape : ArrayView[UInt64],
  physical~ : Bool = true,
) -> Array[Value] raise FitsError {
  if origin.length() != self.axes.length() ||
    shape.length() != self.axes.length() {
    raise Invalid("window rank differs from HDU rank")
  }
  let mut count = 1UL
  let mut stride = 1UL
  let mut first = 0UL
  let strides = []
  for i in 0..<self.axes.length() {
    if !enclosed(self.axes[i], origin[i], shape[i]) {
      raise Invalid("window crosses an image axis")
    }
  }
  if shape.length() == 0 || shape.contains(0UL) {
    return []
  }
  for i in 0..<self.axes.length() {
    strides.push(stride)
    first += stride * origin[i]
    stride *= self.axes[i]
    count = product(count, shape[i], "window element count")
  }
  let total = checked_count(
    count,
    self.io.limits.max_values,
    "window value count",
  )
  let result = Array(capacity=total)
  let width = shape[0].to_int()
  for run in 0..<(total / width) {
    let mut index = run.to_uint64()
    let mut offset = first
    for axis in 1..<origin.length() {
      offset += index % shape[axis] * strides[axis]
      index /= shape[axis]
    }
    self.append_run(offset, width, result, physical)
  }
  result
}
