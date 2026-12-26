//// The length of a voice message, which its price rests on.

import gleam/bit_array
import gleam/list
import models/transcribe/ogg

/// A tenth of a second of silence, made by ffmpeg with libopus.
const silence =
  "T2dnUwACAAAAAAAAAAB9Hnw5AAAAAEtBqVkBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAH0efDkBAAAAgvHBmQE+T3B1c1RhZ3MNAAAATGF2ZjYwLjE2LjEwMQEAAAAdAAAAZW5jb2Rlcj1MYXZjNjAuMzEuMTAyIGxpYm9wdXNPZ2dTAAT4EwAAAAAAAH0efDkCAAAAgOzBaAYHBgYGBgYIC+S5oLyECAfGsw7GCAfGsw7GCAfGsw7GCAfGsw7GCAfGsw7G"

fn silence_file() -> BitArray {
  let assert Ok(file) = bit_array.base64_decode(silence)
  file
}

/// A page with these packets, each shorter than 255 bytes.
fn page(kind: Int, serial: Int, packets: List(BitArray)) -> BitArray {
  let table =
    list.fold(packets, <<>>, fn(table, packet) {
      bit_array.append(table, <<bit_array.byte_size(packet)>>)
    })
  bit_array.concat([
    <<"OggS", 0, kind, 0:size(64), serial:little-size(32), 0:size(64)>>,
    <<list.length(packets)>>,
    table,
    ..packets
  ])
}

const head = <<"OpusHead", 1, 1, 0:size(64), 0>>

const tags = <<"OpusTags", 0:size(64)>>

fn stream(sound: List(BitArray)) -> BitArray {
  bit_array.concat([
    page(2, 7, [head]),
    page(0, 7, [tags]),
    page(4, 7, sound),
  ])
}

/// SILK of 60 ms, one frame.
const long = <<3:size(5), 0:size(1), 0:size(2), 0>>

/// CELT of 2.5 ms, three frames as the second byte says.
const short = <<16:size(5), 0:size(1), 3:size(2), 3>>

pub fn a_file_of_ffmpeg_is_as_long_as_its_packets_test() -> Nil {
  let assert Ok(samples) = ogg.samples(silence_file())
  // Whole frames of 20 ms, and the delay of the encoder.
  assert samples == 5760
}

pub fn the_length_is_the_sum_of_the_packets_test() -> Nil {
  assert ogg.samples(stream([long, short])) == Ok(2880 + 360)
}

pub fn a_packet_over_two_pages_counts_once_test() -> Nil {
  let beginning = <<3:size(5), 0:size(3), 0:size(2032)>>
  let cut =
    bit_array.concat([
      page(2, 7, [head]),
      page(0, 7, [tags]),
      // One segment of 255 bytes: the packet goes on.
      <<"OggS", 0, 0, 0:size(64), 7:little-size(32), 0:size(64), 1, 255>>,
      beginning,
      page(5, 7, [<<0, 0>>]),
    ])
  assert ogg.samples(cut) == Ok(2880)
}

pub fn what_a_decoder_may_read_in_another_way_is_refused_test() -> Nil {
  let whole = stream([long])
  let second_stream = bit_array.concat([whole, page(2, 8, [head])])
  let chained = bit_array.concat([whole, page(2, 7, [head])])
  let trailing = bit_array.concat([whole, <<"x">>])
  let unmarked =
    bit_array.concat([
      page(2, 7, [head]),
      page(0, 7, [tags]),
      <<"OggS", 0, 0, 0:size(64), 7:little-size(32), 0:size(64), 1, 255>>,
      <<0:size(2040)>>,
      page(4, 7, [long]),
    ])
  let many_streams =
    bit_array.concat([
      page(2, 7, [<<"OpusHead", 1, 6, 0:size(64), 1>>]),
      page(0, 7, [tags]),
      page(4, 7, [long]),
    ])
  // 48 frames of 60 ms in one packet is more than a packet may hold.
  let endless = stream([<<3:size(5), 0:size(1), 3:size(2), 48>>])
  list.each(
    [
      second_stream,
      chained,
      trailing,
      unmarked,
      many_streams,
      endless,
      stream([]),
      stream([<<>>]),
      page(2, 7, [<<1, "vorbis">>]),
      <<"OggS">>,
      <<>>,
    ],
    fn(file) {
      assert ogg.samples(file) == Error(ogg.NotOpus)
    },
  )
}
