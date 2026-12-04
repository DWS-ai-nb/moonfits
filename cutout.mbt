///|
pub struct SkyCutout {
  center_pixel : PixelPoint
  origin_x : UInt64
  origin_y : UInt64
  width : Int32
  height : Int32
  values : Array[Value]
}

///|
priv struct CutoutRegion {
  center_pixel : PixelPoint
  origin_x : UInt64
  origin_y : UInt64
  width : Int32
  height : Int32
}

///|
fn cutout_axis(
  center : Double,
  count : Int32,
  limit : UInt64,
) -> (UInt64, Int32) raise FitsError {
  if limit > 0x0020_0000_0000_0000UL {
    raise Limit("celestial pixel axis exceeds exact Double integer range")
  }
  let centered = (center + 0.5).floor() - (count / 2).to_double()
  let start = centered.max(0.0)
  let end = (centered + count.to_double()).min(limit.to_double())
  if start >= end {
    raise Invalid("sky cutout falls outside the image")
  }
  (start.to_int64().reinterpret_as_uint64(), (end - start).to_int())
}

///|
fn FitsFile::sky_region(
  self : FitsFile,
  index : Int32,
  position : SkyPoint,
  width : Int32,
  height : Int32,
) -> (ImageReader, CutoutRegion) raise FitsError {
  if width <= 0 || height <= 0 {
    raise Invalid("sky cutout width and height must be positive")
  }
  let image = self.image(index)
  let wcs = celestial_wcs(self.hdu(index).header)
  let center_pixel = wcs.sky_to_pixel(position)
  let (origin_x, width) = cutout_axis(center_pixel.x, width, image.axes[0])
  let (origin_y, height) = cutout_axis(center_pixel.y, height, image.axes[1])
  (image, { center_pixel, origin_x, origin_y, width, height, })
}

///|
/// Cut out a pixel rectangle centered on the nearest pixel to a sky position.
/// A requested rectangle that crosses the edge is clipped to the image extent.
pub fn FitsFile::sky_cutout(
  self : FitsFile,
  index : Int32,
  position : SkyPoint,
  width : Int32,
  height : Int32,
  physical~ : Bool = true,
) -> SkyCutout raise FitsError {
  let (image, region) = self.sky_region(index, position, width, height)
  let { origin_x, origin_y, width, height, center_pixel, } = region
  let values = image.read_window(
    [origin_x, origin_y][:],
    [width.to_uint64(), height.to_uint64()][:],
    physical~,
  )
  { center_pixel, origin_x, origin_y, width, height, values, }
}
