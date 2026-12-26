//// The files of a ZIP or gzip-compressed tar archive, read into memory with
//// limits on their number and size. Nothing is written to disk, no link is
//// followed and no name is trusted: `skill_hub.read_package` judges the paths.

import gleam/bit_array
import gleam/bool
import gleam/option.{None, Some}
import gleam/result
import hub/skill_archive/problem.{type Problem, TooLarge, Unsupported}
import hub/skill_archive/tar
import hub/skill_archive/zip
import skill_hub

pub const limit_packed = 10_000_000

pub const limit_unpacked = 30_000_000

pub const limit_entries = 2000

pub fn read(bytes: BitArray) -> Result(List(skill_hub.Entry), Problem) {
  use <- bool.guard(
    when: bit_array.byte_size(bytes) > limit_packed,
    return: Error(TooLarge),
  )
  case bytes {
    <<0x1f, 0x8b, _:bytes>> ->
      tar.read(
        bytes,
        limit: limit_unpacked,
        entries: limit_entries,
        make: tar.Make(file: skill_hub.file_entry, link: skill_hub.link_entry),
      )
    <<"PK":utf8, _:bytes>> ->
      zip.read(bytes, limit: limit_unpacked, entries: limit_entries)
    _ -> Error(Unsupported)
  }
}

/// Why an export is not read, in words for a person.
pub type Unread {
  Unread(reason: String)
}

/// A tar.gz archive within other limits, such as a whole export of another
/// platform: each file as `file` gives it, without what is no file.
pub fn read_export(
  bytes: BitArray,
  unpacked unpacked: Int,
  entries entries: Int,
  file file: fn(String, BitArray) -> entry,
) -> Result(List(entry), Unread) {
  let make =
    tar.Make(file: fn(path, body) { Some(file(path, body)) }, link: fn(_) {
      None
    })
  tar.read(bytes, limit: unpacked, entries:, make:)
  |> result.map(option.values)
  |> result.map_error(fn(found) {
    Unread(case found {
      TooLarge -> "the archive is too large unpacked"
      problem.TooManyFiles -> "the archive has too many files"
      Unsupported -> "the archive is of an unsupported kind"
      problem.Corrupt -> "the archive is damaged"
    })
  })
}
