//// Local snapshots are private sibling directories, not Git objects. The ID
//// binds the complete tree to this project. Only move whole top-level entries
//// during rollback, never write through a name supplied by a live tree.

import cli/project
import ffi
import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import simplifile as fs

pub type Failure {
  Local(project.Failure)
  InvalidSnapshot
  Interrupted(recovery: String, why: fs.FileError)
}

pub fn describe(why: Failure) -> String {
  case why {
    Local(error) -> project.describe(error)
    InvalidSnapshot -> "Wrong snapshot ID, project or snapshot contents."
    Interrupted(path, error) ->
      "Rollback interrupted. Check the project and "
      <> path
      <> ": "
      <> fs.describe_error(error)
  }
}

type Entry {
  Entry(path: String, mode: Int, data: Option(BitArray))
}

type Tree {
  Tree(entries: List(Entry), left: Int, bytes: Int)
}

pub fn snapshot(root: String) -> Result(String, Failure) {
  use info <- result.try(project.root(root) |> result.map_error(Local))
  use tree <- result.try(scan(root, info.dev, True, True))
  let id = digest(root, tree)
  let path = root <> ".kumonren-" <> id
  case fs.link_info(path) {
    Error(fs.Enoent) -> save(path, tree) |> result.replace(id)
    Error(why) -> Error(Local(project.Disk(path, why)))
    Ok(_) -> verified(root, id, info.dev) |> result.replace(id)
  }
}

pub fn rollback(root: String, id: String) -> Result(String, Failure) {
  use info <- result.try(project.root(root) |> result.map_error(Local))
  use saved <- result.try(verified(root, id, info.dev))
  use current <- result.try(scan(root, info.dev, True, False))
  let key = bit_array.base16_encode(crypto.strong_random_bytes(16))
  let stage = root <> ".restore-" <> key
  let recovery = root <> ".recovery-" <> key
  use Nil <- result.try(save(stage, saved))
  use Nil <- result.try(private_directory(recovery))
  io.println_error("Rollback recovery suffix: .recovery-" <> key)
  let moved = {
    use Nil <- result.try(move(current, root, recovery))
    use Nil <- result.try(move(saved, stage, root))
    fs.delete(stage)
  }
  moved
  |> result.replace(recovery)
  |> result.map_error(Interrupted(recovery, _))
}

fn verified(root: String, id: String, device: Int) -> Result(Tree, Failure) {
  use <- bool.guard(
    string.code_unit_size(id) != 64
      || result.is_error(bit_array.base16_decode(id)),
    Error(InvalidSnapshot),
  )
  let path = root <> ".kumonren-" <> id
  use info <- result.try(project.directory(path) |> result.map_error(Local))
  use <- bool.guard(
    info.dev != device || fs.file_info_permissions_octal(info) != 0o700,
    Error(InvalidSnapshot),
  )
  use tree <- result.try(scan(path, device, False, True))
  case digest(root, tree) == id {
    True -> Ok(tree)
    False -> Error(InvalidSnapshot)
  }
}

fn digest(root: String, tree: Tree) -> String {
  let start =
    crypto.new_hasher(crypto.Sha256) |> crypto.hash_chunk(<<root:utf8, 0>>)
  list.fold(tree.entries, start, fn(hash, entry) {
    let hash = crypto.hash_chunk(hash, <<entry.path:utf8, 0, entry.mode:16>>)
    case entry.data {
      None -> crypto.hash_chunk(hash, <<0>>)
      Some(bytes) ->
        hash
        |> crypto.hash_chunk(<<1, bit_array.byte_size(bytes):32>>)
        |> crypto.hash_chunk(bytes)
    }
  })
  |> crypto.digest
  |> bit_array.base16_encode
}

fn scan(
  root: String,
  device: Int,
  live: Bool,
  read: Bool,
) -> Result(Tree, Failure) {
  let start = Tree([], 4096, 32 * 1024 * 1024)
  walk(root, "", device, live, read, 0, start) |> result.map_error(Local)
}

fn walk(
  root: String,
  prefix: String,
  device: Int,
  live: Bool,
  read: Bool,
  depth: Int,
  tree: Tree,
) -> Result(Tree, project.Failure) {
  let dir = root <> prefix
  use <- bool.guard(depth > 32, Error(project.TooLarge(dir)))
  use names <- result.try(
    ffi.directory_names(dir)
    |> result.map_error(fn(why) {
      case why {
        ffi.NonUtf8Filename -> project.Disk(dir, fs.NotUtf8)
        ffi.DirectoryUnreadable(reason) -> project.Disk(dir, fs.Unknown(reason))
      }
    }),
  )
  use <- bool.guard(
    list.length(names) > tree.left + 1,
    Error(project.TooLarge(dir)),
  )
  use acc, name <- list.try_fold(list.sort(names, string.compare), tree)
  use <- bool.guard(live && depth == 0 && name == ".git", Ok(acc))
  let relative = prefix <> "/" <> name
  let path = root <> relative
  use <- bool.guard(!project.component(name), Error(project.Unsafe(path)))
  use <- bool.guard(acc.left == 0, Error(project.TooLarge(path)))
  use info <- result.try(
    fs.link_info(path) |> result.map_error(project.Disk(path, _)),
  )
  use <- bool.guard(info.dev != device, Error(project.Unsafe(path)))
  let entry = fn(data) {
    Entry(relative, fs.file_info_permissions_octal(info), data)
  }
  let next = Tree(..acc, left: acc.left - 1)
  case fs.file_info_type(info) {
    fs.Directory -> {
      let next = Tree(..next, entries: [entry(None), ..acc.entries])
      walk(root, relative, device, live, read, depth + 1, next)
    }
    fs.File if info.nlinks == 1 -> {
      use <- bool.guard(
        info.size > acc.bytes || info.size > 8 * 1024 * 1024,
        Error(project.TooLarge(path)),
      )
      use data <- result.map(case read {
        True -> project.bytes(path, info, acc.bytes) |> result.map(Some)
        False -> Ok(None)
      })
      Tree(..next, bytes: acc.bytes - info.size, entries: [
        entry(data),
        ..acc.entries
      ])
    }
    _ -> Error(project.Unsafe(path))
  }
}

fn private_directory(path: String) -> Result(Nil, Failure) {
  let made = {
    use Nil <- result.try(fs.create_directory(path))
    fs.set_permissions_octal(path, 0o700)
  }
  made |> result.map_error(fn(error) { Local(project.Disk(path, error)) })
}

fn save(path: String, tree: Tree) -> Result(Nil, Failure) {
  use Nil <- result.try(private_directory(path))
  let saved = {
    use Nil <- result.try(
      list.try_each(list.reverse(tree.entries), fn(entry) {
        let to = path <> entry.path
        case entry.data {
          None -> fs.create_directory(to)
          Some(bytes) -> fs.write_bits(to, bytes)
        }
      }),
    )
    // Apply directory permissions only once all its children exist.
    use entry <- list.try_each(tree.entries)
    fs.set_permissions_octal(path <> entry.path, entry.mode)
  }
  saved |> result.map_error(fn(error) { Local(project.Disk(path, error)) })
}

fn move(tree: Tree, from: String, to: String) -> Result(Nil, fs.FileError) {
  use entry <- list.try_each(tree.entries)
  use <- bool.guard(
    string.contains(string.drop_start(entry.path, 1), "/"),
    Ok(Nil),
  )
  let target = to <> entry.path
  use exists <- result.try(fs.exists(target, False))
  case exists {
    True -> Error(fs.Eexist)
    False -> fs.rename(from <> entry.path, target)
  }
}
