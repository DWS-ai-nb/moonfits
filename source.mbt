///|
pub(all) suberror FitsError {
  Invalid(String)
  Unsupported(String)
  Limit(String)
  SourceFailure(String)
}

///|
pub fn error_message(error : FitsError) -> String {
  match error {
    Invalid(message) => "invalid FITS: " + message
    Unsupported(message) => "unsupported FITS: " + message
    Limit(message) => "limit: " + message
    SourceFailure(message) => "source: " + message
  }
}

///|
#derive(Eq, Debug)
pub struct Range {
  offset : UInt64
  length : UInt64
}

///|
pub struct Source {
  size : UInt64
  priv read : (UInt64, Int32) -> Bytes raise FitsError
}

///|
/// The callback must return exactly the requested bytes from one stable snapshot.
pub fn range_source(
  size : UInt64,
  read : (UInt64, Int32) -> Bytes raise FitsError,
) -> Source {
  { size, read, }
}

///|
pub fn memory_source(bytes : Bytes) -> Source {
  range_source(bytes.length().to_uint64(), (offset, count) => {
    let start = offset.to_int()
    bytes[start:start + count].to_owned()
  })
}

///|
#derive(Eq, Debug)
pub(all) struct Limits {
  max_hdus : Int32
  max_header_blocks : Int32
  max_header_bytes : UInt64
  max_rank : Int32
  max_read_bytes : Int32
  max_values : Int32
  max_checksum_bytes : UInt64
  preserve_malformed_cards : Bool
}

///|
pub fn default_limits() -> Limits {
  {
    max_hdus: 1024,
    max_header_blocks: 128,
    max_header_bytes: 16UL * 1024UL * 1024UL,
    max_rank: 64,
    max_read_bytes: 8 * 1024 * 1024,
    max_values: 65536,
    max_checksum_bytes: 2UL * 1024UL * 1024UL * 1024UL,
    preserve_malformed_cards: false,
  }
}

///|
pub struct ReadStats {
  requests : UInt64
  bytes_read : UInt64
}

///|
priv struct Io {
  source : Source
  limits : Limits
  mut requests : UInt64
  mut bytes_read : UInt64
}

///|
const BLOCK : Int32 = 2880

///|
const CARD : Int32 = 80

///|
fn sum(a : UInt64, b : UInt64, label : String) -> UInt64 raise FitsError {
  if b > 0xffff_ffff_ffff_ffffUL - a {
    raise Invalid(label + " overflows UInt64")
  }
  a + b
}

///|
fn product(a : UInt64, b : UInt64, label : String) -> UInt64 raise FitsError {
  if a != 0UL && b > 0xffff_ffff_ffff_ffffUL / a {
    raise Invalid(label + " overflows UInt64")
  }
  a * b
}

///|
fn enclosed(size : UInt64, offset : UInt64, length : UInt64) -> Bool {
  offset <= size && length <= size - offset
}

///|
fn align_block(size : UInt64) -> UInt64 raise FitsError {
  let remainder = size % BLOCK.to_uint64()
  if remainder == 0UL {
    size
  } else {
    sum(size, BLOCK.to_uint64() - remainder, "FITS padding")
  }
}

///|
fn checked_count(
  size : UInt64,
  maximum : Int32,
  label : String,
) -> Int32 raise FitsError {
  if size > maximum.to_uint64() {
    raise Limit(label)
  }
  size.to_int()
}

///|
fn Io::exact(
  self : Io,
  offset : UInt64,
  length : UInt64,
) -> Bytes raise FitsError {
  if !enclosed(self.source.size, offset, length) {
    raise Invalid("byte range is outside the file")
  }
  let count = checked_count(
    length,
    self.limits.max_read_bytes,
    "single range byte budget",
  )
  if count == 0 {
    return b""
  }
  let bytes = (self.source.read)(offset, count)
  if bytes.length() != count {
    raise SourceFailure("short range read")
  }
  self.requests = sum(self.requests, 1UL, "range count")
  self.bytes_read = sum(self.bytes_read, length, "range byte count")
  bytes
}

///|
fn big_endian(bytes : BytesView, start : Int32, width : Int32) -> UInt64 {
  let mut value = 0UL
  for i in start..<(start + width) {
    value = (value << 8) | bytes[i].to_uint64()
  }
  value
}

///|
fn signed_be(bytes : BytesView, start : Int32, width : Int32) -> Int64 {
  let value = big_endian(bytes, start, width)
  let shift = (8 - width) * 8
  (value << shift).reinterpret_as_int64() >> shift
}
