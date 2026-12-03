///|
#derive(Eq, Debug)
pub(all) enum CardValue {
  Undefined
  Unparsed(String)
  Text(String)
  Logical(Bool)
  Integer(Int64)
  Unsigned(UInt64)
  Real(Double)
  Complex(Double, Double)
}

///|
pub struct CardRecord {
  keyword : String
  value : CardValue
  comment : String
  raw : String
}

///|
pub struct Header {
  cards : ArrayView[CardRecord]
  priv indices : Map[String, Int32]
}

///|
pub fn Header::lookup(self : Header, keyword : String) -> CardRecord? {
  match self.indices.get(keyword) {
    Some(index) => Some(self.cards[index])
    None => None
  }
}

///|
pub fn Header::string_value(self : Header, keyword : String) -> String? {
  guard self.indices.get(keyword) is Some(index) &&
    self.cards[index].value is Text(first) else {
    return None
  }
  let out = StringBuilder()
  let mut part = first
  let mut next = index + 1
  while part.has_suffix("&") &&
        next < self.cards.length() &&
        self.cards[next].keyword == "CONTINUE" {
    guard self.cards[next].value is Text(value) else { break }
    out.write_string(part[:part.length() - 1].to_owned())
    part = value
    next += 1
  }
  out.write_string(part)
  Some(out.to_string())
}

///|
fn Header::integer(self : Header, key : String) -> Int64 raise FitsError {
  guard self.lookup(key) is Some({ value: Integer(value), .. }) else {
    raise Invalid("expected integer keyword " + key)
  }
  value
}

///|
fn Header::unsigned(self : Header, key : String) -> UInt64 raise FitsError {
  let value = self.integer(key)
  if value < 0L {
    raise Invalid("negative keyword " + key)
  }
  value.reinterpret_as_uint64()
}

///|
fn Header::real_default(
  self : Header,
  key : String,
  fallback : Double,
) -> Double raise FitsError {
  match self.lookup(key) {
    None => fallback
    Some({ value: Integer(value), .. }) => value.to_double()
    Some({ value: Unsigned(value), .. }) => value.to_double()
    Some({ value: Real(value), .. }) => value
    _ => raise Invalid("expected numeric keyword " + key)
  }
}

///|
fn Header::required_text(self : Header, key : String) -> String raise FitsError {
  guard self.lookup(key) is Some({ value: Text(value), .. }) else {
    raise Invalid("expected string keyword " + key)
  }
  value
}

///|
fn Header::logical_default(self : Header, key : String) -> Bool raise FitsError {
  match self.lookup(key) {
    None => false
    Some({ value: Logical(value), .. }) => value
    _ => raise Invalid("expected logical keyword " + key)
  }
}

///|
fn decimal(text : StringView, label : String) -> Int64 raise FitsError {
  @string.parse_int64(text) catch {
    _ => raise Invalid("expected decimal integer in " + label)
  }
}

///|
fn floating(text : StringView, label : String) -> Double raise FitsError {
  let normalized = text
    .to_owned()
    .replace_all(old="D", new="E")
    .replace_all(old="d", new="e")
  @string.parse_double(normalized[:]) catch {
    _ => raise Invalid("expected floating value in " + label)
  }
}

///|
fn ascii(bytes : BytesView, label : String) -> String raise FitsError {
  for byte in bytes {
    if byte < 32 || byte > 126 {
      raise Invalid("non-printable ASCII in " + label)
    }
  }
  @utf8.decode(bytes) catch {
    _ => raise Invalid("invalid ASCII in " + label)
  }
}

///|
fn quoted(input : StringView) -> (CardValue, String) raise FitsError {
  let text = input.to_owned()
  let out = StringBuilder()
  let mut pos = 1
  while pos < text.length() {
    if text[pos] == '\'' {
      pos += 1
      if pos == text.length() || text[pos] != '\'' {
        let tail = text[pos:].trim(chars=" ")
        if tail.is_empty() {
          return (Text(out.to_string().trim_end(chars=" ").to_owned()), "")
        }
        if tail[0] != '/' {
          raise Invalid("unexpected text after quoted FITS value")
        }
        return (
          Text(out.to_string().trim_end(chars=" ").to_owned()),
          tail[1:].trim(chars=" ").to_owned(),
        )
      }
    }
    out.write_char(text[pos].to_int().unsafe_to_char())
    pos += 1
  }
  raise Invalid("unterminated quoted FITS value")
}

///|
fn atom(text : StringView, keyword : String) -> CardValue raise FitsError {
  if text.is_empty() {
    return Undefined
  }
  if text == "T" {
    return Logical(true)
  }
  if text == "F" {
    return Logical(false)
  }
  if text[0] == '(' && text[text.length() - 1] == ')' {
    guard text[1:text.length() - 1].to_owned().split_once(",")
      is Some((left, right)) else {
      raise Invalid("invalid complex header value")
    }
    return Complex(
      floating(left.trim(chars=" "), keyword),
      floating(right.trim(chars=" "), keyword),
    )
  }
  if text.contains(".") ||
    text.contains("E") ||
    text.contains("e") ||
    text.contains("D") ||
    text.contains("d") {
    Real(floating(text, keyword))
  } else {
    let value = @string.parse_int64(text) catch {
      _ => {
        let value = @string.parse_uint64(text) catch {
          _ => raise Invalid("expected integer in " + keyword)
        }
        return Unsigned(value)
      }
    }
    Integer(value)
  }
}

///|
fn parse_value(
  input : StringView,
  keyword : String,
) -> (CardValue, String) raise FitsError {
  let text = input.trim(chars=" ")
  if !text.is_empty() && text[0] == '\'' {
    return quoted(text)
  }
  let (value, comment) = match text.to_owned().split_once("/") {
    Some((value, comment)) =>
      (value.trim(chars=" "), comment.trim(chars=" ").to_owned())
    None => (text, "")
  }
  (atom(value, keyword), comment)
}

///|
fn card_record(raw : String) -> CardRecord raise FitsError {
  let key = raw[:8].trim_end(chars=" ").to_owned()
  for character in key {
    if !(character >= 'A' && character <= 'Z') &&
      !(character >= '0' && character <= '9') &&
      character != '-' &&
      character != '_' {
      raise Invalid("invalid FITS keyword " + key)
    }
  }
  if key == "COMMENT" || key == "HISTORY" || key == "" {
    return {
      keyword: key,
      value: Undefined,
      comment: raw[8:].trim_end(chars=" ").to_owned(),
      raw,
    }
  }
  if key == "HIERARCH" {
    if raw[8:].to_owned().split_once("=") is Some((name, input)) {
      let keyword = name.trim(chars=" ").to_owned()
      if keyword.is_empty() {
        raise Invalid("empty HIERARCH keyword")
      }
      let (value, comment) = parse_value(input, keyword)
      return { keyword, value, comment, raw, }
    }
  }
  if key == "CONTINUE" && raw[8:10] == "  " {
    let (value, comment) = parse_value(raw[10:], key)
    return { keyword: key, value, comment, raw, }
  }
  if raw[8:10] == "= " {
    let (value, comment) = parse_value(raw[10:], key)
    { keyword: key, value, comment, raw, }
  } else {
    {
      keyword: key,
      value: Undefined,
      comment: raw[8:].trim_end(chars=" ").to_owned(),
      raw,
    }
  }
}

///|
fn scan_header(io : Io, offset : UInt64) -> (Header, UInt64) raise FitsError {
  let cards = []
  let indices = Map([])
  let mut cursor = offset
  for _ in 0..<io.limits.max_header_blocks {
    if !enclosed(io.limits.max_header_bytes, io.bytes_read, BLOCK.to_uint64()) {
      raise Limit("total header byte budget")
    }
    let data = io.exact(cursor, BLOCK.to_uint64())
    cursor += BLOCK.to_uint64()
    for record in 0..<(BLOCK / CARD) {
      let start = record * CARD
      let raw = ascii(data[start:start + CARD], "header")
      let parsed = card_record(raw) catch {
        error => {
          if !io.limits.preserve_malformed_cards {
            raise error
          }
          {
            keyword: raw[:8].trim_end(chars=" ").to_owned(),
            value: Unparsed(error_message(error)),
            comment: "",
            raw,
          }
        }
      }
      if parsed.keyword == "END" {
        for byte in data[start + 3:] {
          if byte != 32 {
            raise Invalid("END and its header padding must be blank")
          }
        }
        return ({ cards: cards[:], indices, }, cursor)
      }
      if parsed.keyword != "" && !indices.contains(parsed.keyword) {
        indices[parsed.keyword] = cards.length()
      }
      cards.push(parsed)
    }
  }
  raise Limit("header block budget reached before END")
}
