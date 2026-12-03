///|
#derive(Eq, Debug)
pub(all) enum HduKind {
  Primary
  Image
  AsciiTable
  BinaryTable
  RandomGroups
  CompressedImage
  CompressedTable
  Extension(String)
}

///|
pub struct Hdu {
  kind : HduKind
  header : Header
  header_range : Range
  data_range : Range
  padded_end : UInt64
  bitpix : Int32
  axes : ArrayView[UInt64]
  priv parameters : UInt64
}

///|
pub struct FitsFile {
  hdus : ArrayView[Hdu]
  priv io : Io
}

///|
pub fn FitsFile::stats(self : FitsFile) -> ReadStats {
  { requests: self.io.requests, bytes_read: self.io.bytes_read, }
}

///|
pub fn FitsFile::hdu(self : FitsFile, index : Int32) -> Hdu raise FitsError {
  if index < 0 || index >= self.hdus.length() {
    raise Invalid("HDU index out of range")
  }
  self.hdus[index]
}

///|
fn expect(
  header : Header,
  index : Int32,
  keyword : String,
) -> Unit raise FitsError {
  if index >= header.cards.length() || header.cards[index].keyword != keyword {
    raise Invalid("required header keyword out of order or missing: " + keyword)
  }
}

///|
fn read_hdu(io : Io, offset : UInt64, primary : Bool) -> Hdu raise FitsError {
  let (header, data_start) = scan_header(io, offset)
  expect(header, 0, if primary { "SIMPLE" } else { "XTENSION" })
  expect(header, 1, "BITPIX")
  expect(header, 2, "NAXIS")
  let bits = header.integer("BITPIX")
  let width = match bits {
    8L => 1UL
    16L => 2UL
    32L | -32L => 4UL
    64L | -64L => 8UL
    _ => raise Unsupported("BITPIX " + bits.to_string())
  }
  let rank = header.unsigned("NAXIS")
  if rank > 999UL {
    raise Invalid("NAXIS exceeds 999")
  }
  let rank = checked_count(rank, io.limits.max_rank, "HDU rank")
  let axes = Array(capacity=rank)
  for axis in 0..<rank {
    let name = "NAXIS\{axis + 1}"
    expect(header, axis + 3, name)
    axes.push(header.unsigned(name))
  }
  let kind : HduKind = if primary {
    if !header.logical_default("SIMPLE") {
      raise Unsupported("primary SIMPLE is not true")
    }
    if header.logical_default("GROUPS") {
      RandomGroups
    } else {
      Primary
    }
  } else {
    match header.required_text("XTENSION") {
      "IMAGE" => Image
      "TABLE" => AsciiTable
      "BINTABLE" =>
        if header.logical_default("ZIMAGE") {
          CompressedImage
        } else if header.logical_default("ZTABLE") {
          CompressedTable
        } else {
          BinaryTable
        }
      other => Extension(other)
    }
  }
  if !primary && !(kind is Extension(_)) {
    expect(header, rank + 3, "PCOUNT")
    expect(header, rank + 4, "GCOUNT")
  }
  let groups = if !primary || kind == RandomGroups {
    header.unsigned("GCOUNT")
  } else {
    1UL
  }
  let parameters = if !primary || kind == RandomGroups {
    header.unsigned("PCOUNT")
  } else {
    0UL
  }
  if groups == 0UL {
    raise Invalid("GCOUNT must be positive")
  }
  match kind {
    Image =>
      if groups != 1UL || parameters != 0UL {
        raise Invalid("invalid image extension GCOUNT or PCOUNT")
      }
    AsciiTable | BinaryTable | CompressedImage | CompressedTable => {
      if rank != 2 ||
        bits != 8L ||
        groups != 1UL ||
        (kind == AsciiTable && parameters != 0UL) {
        raise Invalid("invalid table structural keywords")
      }
      expect(header, 7, "TFIELDS")
    }
    RandomGroups =>
      if rank < 2 || axes[0] != 0UL {
        raise Invalid("random groups require NAXIS1=0 and at least two axes")
      }
    _ => ()
  }
  let active = if kind == RandomGroups { axes[1:] } else { axes[:] }
  let mut elements = 0UL
  if active.length() > 0 && !active.contains(0UL) {
    elements = 1UL
    for size in active {
      elements = product(elements, size, "axis product")
    }
  }
  let group_size = sum(elements, parameters, "group size")
  let data_size = product(
    product(group_size, groups, "group count"),
    width,
    "data bytes",
  )
  let padded_end = sum(data_start, align_block(data_size), "HDU end")
  if padded_end > io.source.size {
    raise Invalid("HDU data or block padding is truncated")
  }
  {
    kind,
    header,
    header_range: { offset, length: data_start - offset, },
    data_range: { offset: data_start, length: data_size, },
    padded_end,
    bitpix: bits.to_int(),
    axes: axes[:],
    parameters,
  }
}

///|
/// Walk headers and skip padded data ranges. Pixel and table bytes are fetched on demand.
pub fn open_fits(
  source : Source,
  limits~ : Limits = default_limits(),
) -> FitsFile raise FitsError {
  if limits.max_hdus < 1 ||
    limits.max_header_blocks < 1 ||
    limits.max_header_bytes < BLOCK.to_uint64() ||
    limits.max_rank < 0 ||
    limits.max_read_bytes < BLOCK ||
    limits.max_values < 1 {
    raise Limit("invalid reader limits")
  }
  if source.size < BLOCK.to_uint64() || source.size % BLOCK.to_uint64() != 0UL {
    raise Invalid("file length must be a positive multiple of 2880 bytes")
  }
  let io = { source, limits, requests: 0UL, bytes_read: 0UL, }
  let hdus = []
  let mut start = 0UL
  while start < source.size {
    if hdus.length() == limits.max_hdus {
      raise Limit("HDU count")
    }
    let hdu = read_hdu(io, start, start == 0UL)
    hdus.push(hdu)
    start = hdu.padded_end
  }
  { hdus: hdus[:], io, }
}

///|
pub fn FitsFile::read_data(
  self : FitsFile,
  index : Int32,
  offset : UInt64,
  length : UInt64,
) -> Bytes raise FitsError {
  let data = self.hdu(index).data_range
  if !enclosed(data.length, offset, length) {
    raise Invalid("range is outside HDU data")
  }
  self.io.exact(data.offset + offset, length)
}
