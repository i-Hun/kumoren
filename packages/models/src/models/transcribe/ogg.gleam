//// How long an Ogg file with Opus sound plays, which is what chats send as a
//// voice message. Pure. The length is added up from the packets that a server
//// decodes (RFC 6716, RFC 7845), never taken from what the file states, so the
//// server cannot hear more than is paid.

import gleam/bit_array
import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result

/// Samples in a second, whatever the rate of the recording was.
pub const samples_a_second = 48_000

/// The longest packet: 120 ms.
const packet_limit = 5760

type Read {
  Read(
    serial: Int,
    /// The first bytes of a packet that goes on in the next page.
    open: Option(BitArray),
    /// Packets that have ended.
    packets: Int,
    samples: Int,
  )
}

/// The file is not one stream of mono or stereo Opus that is whole.
pub type NotOpus {
  NotOpus
}

pub fn samples(file: BitArray) -> Result(Int, NotOpus) {
  case file {
    <<
      "OggS",
      0,
      // The first page begins a stream.
      2,
      _:bytes-size(8),
      serial:little-size(32),
      _:bytes,
    >> -> pages(file, Read(serial, None, 0, 0), first: True)
    _ -> Error(NotOpus)
  }
}

fn pages(
  file: BitArray,
  read: Read,
  first first: Bool,
) -> Result(Int, NotOpus) {
  case file {
    <<>> ->
      case read.open, read.samples > 0 {
        None, True -> Ok(read.samples)
        _, _ -> Error(NotOpus)
      }
    <<
      "OggS",
      0,
      kind,
      _:bytes-size(8),
      serial:little-size(32),
      _:bytes-size(8),
      count,
      table:bytes-size(count),
      rest:bytes,
    >> -> {
      let continues = kind % 2 == 1
      let begins = kind / 2 % 2 == 1
      // One stream, and a page goes on exactly where the last one stopped:
      // anything else a decoder may read in another way.
      use <- bool.guard(
        serial != read.serial
          || begins != first
          || continues != option.is_some(read.open),
        Error(NotOpus),
      )
      use #(read, rest) <- result.try(packets(table, rest, read))
      pages(rest, read, first: False)
    }
    _ -> Error(NotOpus)
  }
}

/// A packet is made of segments of 255 bytes and one shorter segment, its last.
fn packets(
  table: BitArray,
  data: BitArray,
  read: Read,
) -> Result(#(Read, BitArray), NotOpus) {
  case table {
    <<size, table:bytes>> ->
      case data {
        <<segment:bytes-size(size), data:bytes>> -> {
          // Only the beginning of a packet tells how long it plays.
          let start = case read.open {
            Some(start) -> start
            None -> segment
          }
          case size == 255 {
            True -> packets(table, data, Read(..read, open: Some(start)))
            False -> {
              use read <- result.try(packet(start, read))
              packets(table, data, Read(..read, open: None))
            }
          }
        }
        _ -> Error(NotOpus)
      }
    _ -> Ok(#(read, data))
  }
}

/// The first packet names the stream, the second holds its notes, and every
/// other one is sound.
fn packet(start: BitArray, read: Read) -> Result(Read, NotOpus) {
  let next = Read(..read, packets: read.packets + 1)
  case read.packets {
    0 ->
      case start {
        // Mapping 0 is one Opus stream; with more, a packet holds several.
        <<"OpusHead", _:bytes-size(10), 0, _:bytes>> -> Ok(next)
        _ -> Error(NotOpus)
      }
    1 ->
      case start {
        <<"OpusTags", _:bytes>> -> Ok(next)
        _ -> Error(NotOpus)
      }
    _ -> {
      use length <- result.map(length(start))
      Read(..next, samples: read.samples + length)
    }
  }
}

/// Samples of one packet, from its first byte: the configuration and how many
/// frames it holds.
fn length(packet: BitArray) -> Result(Int, NotOpus) {
  case packet {
    <<configuration:size(5), _:size(1), code:size(2), rest:bytes>> -> {
      use frames <- result.try(case code, rest {
        0, _ -> Ok(1)
        3, <<_:size(2), frames:size(6), _:bytes>> -> Ok(frames)
        3, _ -> Error(NotOpus)
        _, _ -> Ok(2)
      })
      let samples = frames * frame(configuration)
      case samples > 0 && samples <= packet_limit {
        True -> Ok(samples)
        False -> Error(NotOpus)
      }
    }
    _ -> Error(NotOpus)
  }
}

fn frame(configuration: Int) -> Int {
  let sizes = case configuration {
    // SILK: 10, 20, 40 and 60 ms.
    _ if configuration < 12 -> [480, 960, 1920, 2880]
    // Hybrid: 10 and 20 ms.
    _ if configuration < 16 -> [480, 960]
    // CELT: 2.5, 5, 10 and 20 ms.
    _ -> [120, 240, 480, 960]
  }
  case list.drop(sizes, configuration % list.length(sizes)) {
    [size, ..] -> size
    [] -> 0
  }
}

/// The same length as bytes of the WAV file that is paid by its size.
pub fn as_sound_bytes(samples: Int, bytes_a_second: Int) -> Int {
  { samples * bytes_a_second + samples_a_second - 1 } / samples_a_second
}

pub fn is_ogg(file: BitArray) -> Bool {
  bit_array.slice(file, 0, 4) == Ok(<<"OggS">>)
}
