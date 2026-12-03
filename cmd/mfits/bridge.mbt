///|
extern "wasm" fn read_range(start : UInt64, count : Int32) -> Int32 = "mfits" "read_range"

///|
extern "wasm" fn input_word(index : Int32) -> UInt32 = "mfits" "input_word"

///|
extern "wasm" fn output_size(count : Int32) -> Unit = "mfits" "output_size"

///|
extern "wasm" fn output_word(index : Int32, word : UInt32) -> Unit = "mfits" "output_word"

///|
fn receive(count : Int32) -> Bytes {
  let mut word = 0U
  Bytes::makei(count, index => {
    if index % 4 == 0 {
      word = input_word(index)
    }
    (word >> (8 * (index % 4))).to_byte()
  })
}

///|
fn send(text : String) -> Unit {
  let data = @utf8.encode(text[:])
  output_size(data.length())
  let mut offset = 0
  while offset < data.length() {
    let mut word = 0U
    for i in 0..<Int32::min(4, data.length() - offset) {
      word = word | (data[offset + i].to_uint() << (8 * i))
    }
    output_word(offset, word)
    offset += 4
  }
}

///|
#export_name("run")
pub fn run(size : UInt64, request_bytes : Int32) -> Unit {
  let response : Json = try {
    if request_bytes <= 0 || request_bytes > 16384 {
      raise @fits.Limit("request size")
    }
    let bytes = receive(request_bytes)
    let text = @utf8.decode(bytes[:]) catch {
      _ => raise @fits.Invalid("request encoding")
    }
    let request = @json.parse(text) catch {
      _ => raise @fits.Invalid("request JSON")
    }
    guard request is Array(values) else {
      raise @fits.Invalid("expected argument array")
    }
    let args : Array[String] = []
    for value in values {
      guard value is String(arg) else {
        raise @fits.Invalid("expected string argument")
      }
      args.push(arg)
    }
    let source = @fits.range_source(size, (offset, length) => {
      if read_range(offset, length) != length {
        raise @fits.SourceFailure("short host read")
      }
      receive(length)
    })
    handle(source, args[:])
  } catch {
    error => { "status": "error", "error": @fits.error_message(error) }
  }
  send(response.stringify())
}
