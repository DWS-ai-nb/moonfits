///|
fn fixture_header(cards : Array[String]) -> Bytes {
  let result = StringBuilder()
  for raw in cards {
    result.write_string(raw)
    for _ in raw.length()..<80 {
      result.write_char(' ')
    }
  }
  result.write_string("END")
  for _ in (cards.length() * 80 + 3)..<2880 {
    result.write_char(' ')
  }
  @utf8.encode(result.to_string()[:])
}

///|
fn image_fixture(
  cards : Array[String],
  data : Bytes,
) -> FitsFile raise FitsError {
  let header = fixture_header(cards)
  let length = if data.length() == 0 { 2880 } else { 5760 }
  let bytes = Bytes::makei(length, index => {
    if index < 2880 {
      header[index]
    } else if index - 2880 < data.length() {
      data[index - 2880]
    } else {
      0
    }
  })
  open_fits(memory_source(bytes))
}

///|
fn[T] raised(action : () -> T raise FitsError) -> FitsError? {
  try {
    ignore(action())
    None
  } catch {
    error => Some(error)
  }
}

///|
test "walk headers without fetching image bytes and read only the selected window" {
  let file = image_fixture(
    [
      "SIMPLE  = T", "BITPIX  = 16", "NAXIS   = 2", "NAXIS1  = 3", "NAXIS2  = 2",
      "BLANK   = -32768",
    ],
    b"\x00\x01\x00\x02\x00\x03\x80\x00\xff\xff\x00\x06",
  )
  assert_eq(file.stats().bytes_read, 2880UL)
  let image = file.image(0)
  assert_eq(image.read_window([0UL, 0UL][:], [2UL, 2UL][:]), [
    IntValue(1L),
    IntValue(2L),
    Missing,
    IntValue(-1L),
  ])
  assert_eq(file.stats().bytes_read, 2888UL)
  assert_eq(image.read_linear(3UL, 1, physical=false), [IntValue(-32768L)])
  assert_true(
    raised(() => image.read_window([2UL, 0UL][:], [2UL, 2UL][:]))
    is Some(Invalid(_)),
  )
}

///|
test "keep quoted slashes, embedded quotes, long strings, and history cards" {
  let file = image_fixture(
    [
      "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "OBJECT  = 'A/B isn''t C' / observation",
      "HISTORY = commentary, no scalar value", "HISTORY second line", "LONG    = 'alpha &'",
      "CONTINUE  'beta' / final", "HIERARCH INSTRUMENT MODE = 'cold'",
    ],
    b"",
  )
  let header = file.hdu(0).header
  assert_eq(header.string_value("OBJECT"), Some("A/B isn't C"))
  assert_eq(header.string_value("LONG"), Some("alpha beta"))
  assert_eq(header.string_value("INSTRUMENT MODE"), Some("cold"))
  assert_eq(header.cards[5].comment, "second line")
  assert_eq(file.verify_checksum(0).data, Absent)
  assert_eq(file.stats().requests, 1UL)
}

///|
test "preserve pseudo-unsigned images up to UInt64 max" {
  let file = image_fixture(
    [
      "SIMPLE  = T", "BITPIX  = 64", "NAXIS   = 1", "NAXIS1  = 3", "BZERO   = 9223372036854775808",
    ],
    b"\x80\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x7f\xff\xff\xff\xff\xff\xff\xff",
  )
  assert_eq(file.image(0).read_linear(0UL, 3), [
    UIntValue(0UL),
    UIntValue(0x8000_0000_0000_0000UL),
    UIntValue(0xffff_ffff_ffff_ffffUL),
  ])
}

///|
test "retain offsets beyond JavaScript number precision" {
  let elements = 9007199254741011UL
  let header = fixture_header([
    "SIMPLE  = T",
    "BITPIX  = 8",
    "NAXIS   = 1",
    "NAXIS1  = \{elements}",
  ])
  let mut offset_seen = 0UL
  let source = range_source(2880UL + align_block(elements), (offset, length) => {
    offset_seen = offset
    if offset == 0UL && length == BLOCK {
      header
    } else {
      b"\x19"
    }
  })
  let file = open_fits(source)
  assert_eq(file.image(0).read_linear(elements - 1UL, 1), [IntValue(25L)])
  assert_eq(offset_seen, 2880UL + elements - 1UL)
}

///|
test "reject truncated reads and overflowing axis products" {
  let short = range_source(2880UL, (_, _) => b"SIMPLE")
  assert_true(raised(() => open_fits(short)) is Some(SourceFailure(_)))
  let header = fixture_header([
    "SIMPLE  = T", "BITPIX  = 64", "NAXIS   = 2", "NAXIS1  = 9223372036854775807",
    "NAXIS2  = 10",
  ])
  assert_true(
    raised(() => open_fits(memory_source(header))) is Some(Invalid(_)),
  )
}

///|
test "bound header scan before parsing a missing END and reject invalid padding" {
  let h = fixture_header(["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0"])
  let missing = Bytes::makei(BLOCK, i => if i < CARD * 3 { h[i] } else { 32 })
  let dirty = Bytes::makei(BLOCK, i => if i != BLOCK - 1 { h[i] } else { 0 })
  let limits = { ..default_limits(), max_header_blocks: 1, }
  assert_true(
    raised(() => open_fits(memory_source(missing), limits~)) is Some(Limit(_)),
  )
  assert_true(raised(() => open_fits(memory_source(dirty))) is Some(Invalid(_)))
}

///|
test "FITS checksum uses big-endian words with end-around carry" {
  let file = image_fixture(
    [
      "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 1", "NAXIS1  = 8", "DATASUM = '1'",
    ],
    b"\xff\xff\xff\xff\x00\x00\x00\x01",
  )
  let report = file.verify_checksum(0)
  assert_eq(report.data, Match)
  assert_eq(report.hdu, Absent)
}

///|
test "two-dimensional TAN coordinates round trip and clip cutouts at the image edge" {
  let file = image_fixture(
    [
      "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 3", "NAXIS2  = 3",
      "CTYPE1  = 'RA---TAN'", "CTYPE2  = 'DEC--TAN'", "CRPIX1  = 1.0", "CRPIX2  = 1.0",
      "CRVAL1  = 359.99", "CRVAL2  = -12.0", "CDELT1  = 0.02", "CDELT2  = 0.02",
    ],
    b"\x01\x02\x03\x04\x05\x06\x07\x08\x09",
  )
  let wcs = celestial_wcs(file.hdu(0).header)
  let sky = wcs.pixel_to_sky({ x: 0.8, y: 1.5, })
  assert_true(sky.longitude < 1.0)
  let pixel = wcs.sky_to_pixel(sky)
  assert_true((pixel.x - 0.8).abs() < 1.0e-9)
  assert_true((pixel.y - 1.5).abs() < 1.0e-9)
  let clipped = file.sky_cutout(
    0,
    { longitude: 359.99, latitude: -12.0, },
    4,
    4,
  )
  assert_eq(clipped.origin_x, 0UL)
  assert_eq(clipped.origin_y, 0UL)
  assert_eq(clipped.width, 2)
  assert_eq(clipped.height, 2)
  assert_eq(clipped.values, [
    IntValue(1L),
    IntValue(2L),
    IntValue(4L),
    IntValue(5L),
  ])
  assert_true(
    raised(() => wcs.sky_to_pixel({ longitude: 179.99, latitude: 12.0, }))
    is Some(Invalid(_)),
  )
}

///|
test "reject unsupported celestial distortions and singular matrices" {
  let common = [
    "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 0", "NAXIS2  = 0", "CTYPE1  = 'RA---TAN'",
    "CTYPE2  = 'DEC--TAN'",
  ]
  let distorted = image_fixture([..common, "A_ORDER = 2"], b"")
  let singular = image_fixture([..common, "CD1_1   = 0.01"], b"")
  assert_true(
    raised(() => celestial_wcs(distorted.hdu(0).header)) is Some(Unsupported(_)),
  )
  assert_true(
    raised(() => celestial_wcs(singular.hdu(0).header)) is Some(Invalid(_)),
  )
}

///|
test "legacy optional card preservation leaves structural checks active" {
  let bytes = fixture_header([
    "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "PHOTMODE= 'MODE'de",
  ])
  let limits = { ..default_limits(), preserve_malformed_cards: true, }
  assert_true(raised(() => open_fits(memory_source(bytes))) is Some(Invalid(_)))
  let file = open_fits(memory_source(bytes), limits~)
  assert_true(
    file.hdu(0).header.lookup("PHOTMODE") is Some({ value: Unparsed(_), .. }),
  )
  let broken = fixture_header(["SIMPLE  = T", "BITPIX  = bad", "NAXIS   = 0"])
  assert_true(
    raised(() => open_fits(memory_source(broken), limits~)) is Some(Invalid(_)),
  )
}
