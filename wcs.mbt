///|
#derive(Eq, Debug)
pub(all) enum SkyFrame {
  Equatorial
  Galactic
  Ecliptic
}

///|
#derive(Eq, Debug)
pub(all) enum ZenithalProjection {
  Tan
  Sin
  Arc
  Stg
  Zea
}

///|
#derive(Eq, Debug)
pub(all) struct PixelPoint {
  x : Double
  y : Double
}

///|
#derive(Eq, Debug)
pub(all) struct SkyPoint {
  longitude : Double
  latitude : Double
}

///|
priv struct Matrix2 {
  a : Double
  b : Double
  c : Double
  d : Double
}

///|
pub struct CelestialWcs {
  frame : SkyFrame
  projection : ZenithalProjection
  reference_system : String?
  priv reference_pixel : PixelPoint
  priv reference_longitude : Double
  priv sin_latitude : Double
  priv cos_latitude : Double
  priv plane : Matrix2
  priv inverse : Matrix2
}

///|
const RAD : Double = 0.017453292519943295

///|
const PI : Double = 3.141592653589793

///|
fn finite(value : Double, label : String) -> Double raise FitsError {
  if value.is_nan() || value.is_inf() {
    raise Invalid("nonfinite " + label)
  }
  value
}

///|
fn projection(code : StringView) -> ZenithalProjection raise FitsError {
  match code.to_owned() {
    "TAN" => Tan
    "SIN" => Sin
    "ARC" => Arc
    "STG" => Stg
    "ZEA" => Zea
    other => raise Unsupported("celestial projection " + other)
  }
}

///|
fn unit_factor(header : Header, keyword : String) -> Double raise FitsError {
  if header.lookup(keyword) is None {
    return RAD
  }
  match header.required_text(keyword).trim(chars=" ").to_owned().to_lower() {
    "deg" | "" => RAD
    "rad" => 1.0
    unit => raise Unsupported("WCS angular unit " + unit)
  }
}

///|
fn linear_matrix(header : Header) -> Matrix2 raise FitsError {
  let cd = ["CD1_1", "CD1_2", "CD2_1", "CD2_2"]
  if cd.iter().any(key => header.lookup(key) is Some(_)) {
    return {
      a: header.real_default(cd[0], 0.0),
      b: header.real_default(cd[1], 0.0),
      c: header.real_default(cd[2], 0.0),
      d: header.real_default(cd[3], 0.0),
    }
  }
  let x = header.real_default("CDELT1", 1.0)
  let y = header.real_default("CDELT2", 1.0)
  let pc = ["PC1_1", "PC1_2", "PC2_1", "PC2_2"]
  if pc.iter().any(key => header.lookup(key) is Some(_)) {
    return {
      a: x * header.real_default(pc[0], 1.0),
      b: x * header.real_default(pc[1], 0.0),
      c: y * header.real_default(pc[2], 0.0),
      d: y * header.real_default(pc[3], 1.0),
    }
  }
  let rotation = header.real_default("CROTA2", 0.0) * RAD
  let cosine = @math.cos(rotation)
  let sine = @math.sin(rotation)
  { a: x * cosine, b: -y * sine, c: x * sine, d: y * cosine, }
}

///|
/// Construct the primary two-dimensional undistorted zenithal celestial WCS.
/// Methods consume and return zero-based pixel coordinates and sky degrees.
pub fn celestial_wcs(header : Header) -> CelestialWcs raise FitsError {
  if header.unsigned("NAXIS") != 2UL ||
    (header.lookup("WCSAXES") is Some(_) && header.unsigned("WCSAXES") != 2UL) {
    raise Unsupported("celestial WCS requires two image and world axes")
  }
  let first = header.required_text("CTYPE1")
  let second = header.required_text("CTYPE2")
  if first.length() != 8 || second.length() != 8 || first[5:] != second[5:] {
    raise Unsupported(
      "two matched, undistorted celestial CTYPE axes are required",
    )
  }
  let (frame, swapped) : (SkyFrame, Bool) = match
    (first[:5].to_owned(), second[:5].to_owned()) {
    ("RA---", "DEC--") => (Equatorial, false)
    ("DEC--", "RA---") => (Equatorial, true)
    ("GLON-", "GLAT-") => (Galactic, false)
    ("GLAT-", "GLON-") => (Galactic, true)
    ("ELON-", "ELAT-") => (Ecliptic, false)
    ("ELAT-", "ELON-") => (Ecliptic, true)
    _ => raise Unsupported("celestial axis pair")
  }
  let projection = projection(first[5:])
  for card in header.cards {
    let key = card.keyword
    if key.has_prefix("PV1_") ||
      key.has_prefix("PV2_") ||
      key.has_prefix("CPDIS") ||
      key.has_prefix("CQDIS") ||
      key.has_prefix("D2IMDIS") ||
      key == "A_ORDER" ||
      key == "B_ORDER" {
      raise Unsupported(
        "projection parameters or distortion convention: " + key,
      )
    }
  }
  let x_unit = unit_factor(header, "CUNIT1")
  let y_unit = unit_factor(header, "CUNIT2")
  let x_ref = finite(header.real_default("CRVAL1", 0.0) * x_unit, "CRVAL1")
  let y_ref = finite(header.real_default("CRVAL2", 0.0) * y_unit, "CRVAL2")
  let (longitude, latitude) = if swapped {
    (y_ref, x_ref)
  } else {
    (x_ref, y_ref)
  }
  if latitude.abs() > PI / 2.0 {
    raise Invalid("WCS reference latitude outside the sky")
  }
  let rotation = (
      180.0 -
      finite(
        header.real_default(
          "LONPOLE",
          if latitude == PI / 2.0 {
            0.0
          } else {
            180.0
          },
        ),
        "LONPOLE",
      )
    ) *
    RAD
  let sin_rot = @math.sin(rotation)
  let cos_rot = @math.cos(rotation)
  let matrix = linear_matrix(header)
  let (a, b, c, d) = if swapped {
    (matrix.c * y_unit, matrix.d * y_unit, matrix.a * x_unit, matrix.b * x_unit)
  } else {
    (matrix.a * x_unit, matrix.b * x_unit, matrix.c * y_unit, matrix.d * y_unit)
  }
  let plane = {
    a: a * cos_rot - c * sin_rot,
    b: b * cos_rot - d * sin_rot,
    c: a * sin_rot + c * cos_rot,
    d: b * sin_rot + d * cos_rot,
  }
  let det = finite(
    plane.a * plane.d - plane.b * plane.c,
    "WCS matrix determinant",
  )
  if det == 0.0 ||
    det.abs() <
    @math.hypot(plane.a, plane.b) * @math.hypot(plane.c, plane.d) * 1.0e-14 {
    raise Invalid("singular or ill-conditioned WCS matrix")
  }
  let inverse = {
    a: finite(plane.d / det, "inverse WCS matrix"),
    b: finite(-plane.b / det, "inverse WCS matrix"),
    c: finite(-plane.c / det, "inverse WCS matrix"),
    d: finite(plane.a / det, "inverse WCS matrix"),
  }
  {
    frame,
    projection,
    reference_system: header.string_value("RADESYS"),
    reference_pixel: {
      x: finite(header.real_default("CRPIX1", 0.0), "CRPIX1") - 1.0,
      y: finite(header.real_default("CRPIX2", 0.0), "CRPIX2") - 1.0,
    },
    reference_longitude: longitude,
    sin_latitude: @math.sin(latitude),
    cos_latitude: @math.cos(latitude),
    plane,
    inverse,
  }
}

///|
fn angle_from_radius(
  projection : ZenithalProjection,
  radius : Double,
) -> Double raise FitsError {
  match projection {
    Tan => @math.atan(radius)
    Sin => {
      if radius > 1.0 {
        raise Invalid("pixel lies outside the SIN projection disk")
      }
      @math.asin(radius)
    }
    Arc => {
      if radius >= PI {
        raise Invalid("pixel reaches or crosses the ARC antipode")
      }
      radius
    }
    Stg => 2.0 * @math.atan(radius / 2.0)
    Zea => {
      if radius >= 2.0 {
        raise Invalid("pixel reaches or crosses the ZEA antipode")
      }
      2.0 * @math.asin(radius / 2.0)
    }
  }
}

///|
fn radius_from_angle(
  projection : ZenithalProjection,
  adjacent : Double,
  opposite : Double,
) -> Double raise FitsError {
  let angle = @math.atan2(opposite, adjacent)
  match projection {
    Tan => {
      if adjacent <= 1.0e-15 {
        raise Invalid("sky point is outside the TAN hemisphere")
      }
      opposite / adjacent
    }
    Sin => {
      if adjacent < -1.0e-15 {
        raise Invalid("sky point is outside the SIN hemisphere")
      }
      opposite
    }
    Arc => angle
    Stg => 2.0 * @math.tan(angle / 2.0)
    Zea => 2.0 * @math.sin(angle / 2.0)
  }
}

///|
fn wrap_degrees(degrees : Double) -> Double {
  degrees - (degrees / 360.0).floor() * 360.0
}

///|
pub fn CelestialWcs::pixel_to_sky(
  self : CelestialWcs,
  pixel : PixelPoint,
) -> SkyPoint raise FitsError {
  let dx = finite(pixel.x, "pixel x") - self.reference_pixel.x
  let dy = finite(pixel.y, "pixel y") - self.reference_pixel.y
  let x = self.plane.a * dx + self.plane.b * dy
  let y = self.plane.c * dx + self.plane.d * dy
  let radius = finite(@math.hypot(x, y), "WCS plane radius")
  let angle = angle_from_radius(self.projection, radius)
  let sine = @math.sin(angle)
  let cosine = @math.cos(angle)
  let east = if radius == 0.0 { 0.0 } else { x / radius * sine }
  let north = if radius == 0.0 { 0.0 } else { y / radius * sine }
  let horizontal = cosine * self.cos_latitude - north * self.sin_latitude
  let vertical = cosine * self.sin_latitude + north * self.cos_latitude
  {
    longitude: wrap_degrees(
      (self.reference_longitude + @math.atan2(east, horizontal)) / RAD,
    ),
    latitude: @math.atan2(vertical, @math.hypot(east, horizontal)) / RAD,
  }
}

///|
pub fn CelestialWcs::sky_to_pixel(
  self : CelestialWcs,
  sky : SkyPoint,
) -> PixelPoint raise FitsError {
  let longitude = wrap_degrees(finite(sky.longitude, "sky longitude")) * RAD
  let latitude = finite(sky.latitude, "sky latitude")
  if latitude.abs() > 90.0 {
    raise Invalid("sky latitude is outside [-90, 90]")
  }
  let delta = longitude - self.reference_longitude
  let sin_lat = @math.sin(latitude * RAD)
  let cos_lat = @math.cos(latitude * RAD)
  let east = cos_lat * @math.sin(delta)
  let aligned = cos_lat * @math.cos(delta)
  let north = self.cos_latitude * sin_lat - self.sin_latitude * aligned
  let adjacent = self.sin_latitude * sin_lat + self.cos_latitude * aligned
  let opposite = @math.hypot(east, north)
  if opposite < 1.0e-15 {
    if adjacent < 0.0 {
      raise Invalid("celestial antipode has no unique image point")
    }
    return self.reference_pixel
  }
  let radius = radius_from_angle(self.projection, adjacent, opposite)
  let x = east / opposite * radius
  let y = north / opposite * radius
  {
    x: finite(
      self.reference_pixel.x + self.inverse.a * x + self.inverse.b * y,
      "projected x",
    ),
    y: finite(
      self.reference_pixel.y + self.inverse.c * x + self.inverse.d * y,
      "projected y",
    ),
  }
}
