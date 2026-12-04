///|
fn emit_card(output : @buffer.Buffer, card : String) -> Unit {
  output.write_string_utf8(card[:])
  output.write_bytesview(Bytes::make(CARD - card.length(), 32)[:])
}

///|
fn emit_number(
  output : @buffer.Buffer,
  keyword : String,
  value : String,
) -> Unit {
  let key_pad = String::make(8 - keyword.length(), ' ')
  let value_pad = String::make((20 - value.length()).max(0), ' ')
  emit_card(output, keyword + key_pad + "= " + value_pad + value)
}

///|
fn fill_block(output : @buffer.Buffer, padding : Byte) -> Unit {
  let remaining = (BLOCK - output.length() % BLOCK) % BLOCK
  output.write_bytesview(Bytes::make(remaining, padding)[:])
}

///|
/// Create a standalone primary image from a sky window. The pixel bytes keep
/// their original representation. The reference pixels are translated to the
/// new origin, and the original image's numeric scaling and null are retained.
pub fn FitsFile::sky_cutout_fits(
  self : FitsFile,
  index : Int32,
  position : SkyPoint,
  width : Int32,
  height : Int32,
) -> Bytes raise FitsError {
  let (image, region) = self.sky_region(index, position, width, height)
  let pixels = region.width.to_uint64() * region.height.to_uint64()
  ignore(
    checked_count(pixels, self.io.limits.max_values, "exported pixel count"),
  )
  let byte_count = pixels * image.width.to_uint64()
  ignore(
    checked_count(byte_count, self.io.limits.max_read_bytes, "cutout bytes"),
  )
  let header = self.hdu(index).header
  let output = @buffer.Buffer()
  emit_number(output, "SIMPLE", "T")
  emit_number(output, "BITPIX", image.bitpix.to_string())
  emit_number(output, "NAXIS", "2")
  emit_number(output, "NAXIS1", region.width.to_string())
  emit_number(output, "NAXIS2", region.height.to_string())
  let copy = [
    "BSCALE", "BZERO", "BLANK", "BUNIT", "CTYPE1", "CTYPE2", "CUNIT1", "CUNIT2",
    "CRVAL1", "CRVAL2", "CD1_1", "CD1_2", "CD2_1", "CD2_2", "PC1_1", "PC1_2", "PC2_1",
    "PC2_2", "CDELT1", "CDELT2", "CROTA2", "LONPOLE", "LATPOLE", "RADESYS", "RADECSYS",
    "EQUINOX", "WCSAXES",
  ]
  for keyword in copy {
    if header.lookup(keyword) is Some(card) && !(card.value is Unparsed(_)) {
      emit_card(output, card.raw)
    }
  }
  let x_ref = header.real_default("CRPIX1", 0.0) - region.origin_x.to_double()
  let y_ref = header.real_default("CRPIX2", 0.0) - region.origin_y.to_double()
  emit_number(output, "CRPIX1", x_ref.to_string().to_upper())
  emit_number(output, "CRPIX2", y_ref.to_string().to_upper())
  emit_card(
    output,
    "HISTORY MoonFITS derived sky cutout from source HDU \{index}.",
  )
  emit_card(output, "END")
  fill_block(output, 32)
  ignore(
    checked_count(
      output.length().to_uint64() + align_block(byte_count),
      2147483647,
      "encoded cutout size",
    ),
  )
  let pixel_bytes = image.width.to_uint64()
  for index in 0..<region.height {
    let row = region.origin_y + index.to_uint64()
    let offset = (row * image.axes[0] + region.origin_x) * pixel_bytes
    let data = self.io.exact(
      image.data.offset + offset,
      region.width.to_uint64() * pixel_bytes,
    )
    output.write_bytesview(data[:])
  }
  fill_block(output, 0)
  output.to_bytes()
}
