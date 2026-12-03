///|
#derive(Eq, Debug)
pub(all) enum CheckStatus {
  Absent
  Match
  Mismatch
}

///|
pub struct CheckReport {
  data : CheckStatus
  hdu : CheckStatus
}

///|
fn plus_word(left : UInt32, right : UInt32) -> UInt32 {
  let total = left.to_uint64() + right.to_uint64()
  total.to_uint() + (total >> 32).to_uint()
}

///|
fn range_sum(
  io : Io,
  start : UInt64,
  length : UInt64,
) -> UInt32 raise FitsError {
  let transfer = (io.limits.max_read_bytes / BLOCK).min(64).to_uint64() *
    BLOCK.to_uint64()
  let mut cursor = 0UL
  let mut checksum = 0U
  while cursor < length {
    let count = transfer.min(length - cursor)
    let bytes = io.exact(start + cursor, count)
    let mut position = 0
    while position < bytes.length() {
      let word = big_endian(bytes[:], position, 4).to_uint()
      checksum = plus_word(checksum, word)
      position += 4
    }
    cursor += count
  }
  checksum
}

///|
fn expected_datasum(header : Header) -> UInt32? raise FitsError {
  let number = match header.lookup("DATASUM") {
    None => return None
    Some({ value: Text(value), .. }) =>
      natural(value.trim(chars=" "), "DATASUM")
    Some({ value: Integer(value), .. }) if value >= 0L =>
      value.reinterpret_as_uint64()
    _ => raise Invalid("DATASUM must be an unsigned decimal value")
  }
  if number > 0xffff_ffffUL {
    raise Invalid("DATASUM exceeds 32 bits")
  }
  Some(number.to_uint())
}

///|
/// Read padded data records and compare any present FITS 1's-complement checksums.
pub fn FitsFile::verify_checksum(
  self : FitsFile,
  index : Int32,
) -> CheckReport raise FitsError {
  let hdu = self.hdu(index)
  let expected = expected_datasum(hdu.header)
  let has_checksum = match hdu.header.lookup("CHECKSUM") {
    None => false
    Some({ value: Text(value), .. }) if value.length() == 16 => true
    _ => raise Invalid("CHECKSUM must be a 16-character string")
  }
  if expected is None && !has_checksum {
    return { data: Absent, hdu: Absent, }
  }
  let length = hdu.padded_end - hdu.data_range.offset
  let checked = length +
    (if has_checksum { hdu.header_range.length } else { 0UL })
  if checked > self.io.limits.max_checksum_bytes {
    raise Limit("checksum read budget")
  }
  let data_sum = range_sum(self.io, hdu.data_range.offset, length)
  let data = match expected {
    None => Absent
    Some(sum) => if data_sum == sum { Match } else { Mismatch }
  }
  let full = if has_checksum {
    let header_sum = range_sum(
      self.io,
      hdu.header_range.offset,
      hdu.header_range.length,
    )
    if plus_word(data_sum, header_sum) == 0xffff_ffffU {
      Match
    } else {
      Mismatch
    }
  } else {
    Absent
  }
  { data, hdu: full, }
}
