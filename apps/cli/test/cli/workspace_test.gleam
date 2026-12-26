import cli/command
import cli/exit
import cli/run
import gleam/bit_array
import gleam/crypto
import gleam/list
import gleam/string
import shellout
import simplifile as fs

pub fn project(check: fn(String) -> Nil) -> Nil {
  let assert Ok(cwd) = fs.current_directory()
  let base =
    cwd
    <> "/build/project-"
    <> bit_array.base16_encode(crypto.strong_random_bytes(12))
  let root = base <> "/work"
  let assert Ok(_) = fs.create_directory_all(root)
  let assert Ok(_) = fs.set_permissions_octal(base, 0o700)
  check(root)
  assert fs.delete(base) == Ok(Nil)
}

fn invoke(args: List(String)) -> exit.Code {
  let assert Ok(parsed) = command.parse(args)
  run.run(parsed)
}

fn sibling(root: String, prefix: String) -> String {
  let assert Ok(names) = fs.read_directory(string.drop_end(root, 5))
  let assert [name] =
    list.filter(names, string.starts_with(_, "work" <> prefix))
  string.drop_start(name, 4 + string.length(prefix))
}

// Gleam strings cannot name a file containing a raw 0xff byte.
fn raw_name(directory: String) -> Nil {
  let assert Ok(_) =
    shellout.command(
      run: "/bin/sh",
      with: ["-c", "printf important > \"$(printf 'bad\\377')\""],
      in: directory,
      opt: [],
    )
  Nil
}

pub fn snapshot_never_silently_omits_a_raw_name_test() -> Nil {
  use root <- project
  let assert Ok(_) = fs.create_directory(root <> "/src")
  raw_name(root <> "/src")
  let result = invoke(["snapshot", root])
  let assert Ok(siblings) = fs.read_directory(string.drop_end(root, 5))
  assert #(result, siblings) == #(exit.Refused, ["work"])
}

pub fn a_raw_live_name_stops_rollback_before_moving_additions_test() -> Nil {
  use root <- project
  assert invoke(["snapshot", root]) == exit.Success
  let id = sibling(root, ".kumonren-")
  let assert Ok(_) = fs.create_directory(root <> "/new")
  raw_name(root <> "/new")
  let assert Ok(_) = fs.write(root <> "/addition", "keep")
  let result = invoke(["rollback", root, id])
  assert #(
      result,
      fs.read(root <> "/addition"),
      fs.is_directory(root <> "/new"),
    )
    == #(exit.Refused, Ok("keep"), Ok(True))
}

pub fn a_raw_name_in_a_saved_subdirectory_invalidates_rollback_test() -> Nil {
  use root <- project
  let assert Ok(_) = fs.create_directory(root <> "/src")
  assert invoke(["snapshot", root]) == exit.Success
  let id = sibling(root, ".kumonren-")
  raw_name(root <> ".kumonren-" <> id <> "/src")
  let assert Ok(_) = fs.write(root <> "/addition", "keep")
  let result = invoke(["rollback", root, id])
  assert #(result, fs.read(root <> "/addition")) == #(exit.Refused, Ok("keep"))
}

pub fn restores_the_tree_and_keeps_what_it_replaced_test() -> Nil {
  use root <- project
  let assert Ok(_) = fs.create_directory(root <> "/.git")
  let assert Ok(_) = fs.write(root <> "/.git/index", "staged")
  let assert Ok(_) = fs.create_directory(root <> "/src")
  let assert Ok(_) = fs.write_bits(root <> "/src/deleted", <<255, 0>>)
  let assert Ok(_) = fs.write(root <> "/script", "first")
  let assert Ok(_) = fs.set_permissions_octal(root <> "/script", 0o750)
  assert invoke(["snapshot", root]) == exit.Success
  let id = sibling(root, ".kumonren-")
  let assert Ok(_) = fs.delete(root <> "/src")
  let assert Ok(_) = fs.write(root <> "/src", "new file replaces directory")
  let assert Ok(_) = fs.write(root <> "/script", "edited")
  let assert Ok(_) = fs.write(root <> "/addition", "not in git")
  let assert Ok(_) = fs.write(root <> "/.git/index", "new index")
  assert invoke(["rollback", root, id]) == exit.Success
  assert fs.read_bits(root <> "/src/deleted") == Ok(<<255, 0>>)
  assert fs.read(root <> "/script") == Ok("first")
  let assert Ok(info) = fs.file_info(root <> "/script")
  assert fs.file_info_permissions_octal(info) == 0o750
  assert fs.read(root <> "/.git/index") == Ok("new index")
  assert fs.read(root <> "/addition") == Error(fs.Enoent)
  let recovery = root <> ".recovery-" <> sibling(root, ".recovery-")
  assert fs.read(recovery <> "/addition") == Ok("not in git")
  assert fs.read(recovery <> "/script") == Ok("edited")
  assert fs.read(recovery <> "/src") == Ok("new file replaces directory")
}

pub fn limits_and_links_stop_work_before_the_first_move_test() -> Nil {
  use root <- project
  assert invoke(["snapshot", root]) == exit.Success
  let id = sibling(root, ".kumonren-")
  let assert Ok(_) = fs.write(root <> "/local", "important")
  let assert Ok(_) = fs.create_link(root <> "/local", root <> "/alias")
  assert invoke(["rollback", root, id]) == exit.Refused
  let assert Ok(_) = fs.delete_file(root <> "/alias")
  let assert Ok(_) =
    fs.write(root <> "/large", string.repeat("x", 8 * 1024 * 1024 + 1))
  assert invoke(["snapshot", root]) == exit.Refused
  assert invoke(["rollback", root, id]) == exit.Refused
  assert fs.read(root <> "/local") == Ok("important")
}

pub fn unsafe_or_damaged_trees_never_replace_work_test() -> Nil {
  use root <- project
  let assert Ok(_) = fs.write(root <> "/work", "first")
  assert invoke(["snapshot", root]) == exit.Success
  let id = sibling(root, ".kumonren-")
  let saved = root <> ".kumonren-" <> id
  let assert Ok(_) = fs.write(root <> "/work", "keep")
  let assert Ok(_) = fs.create_symlink(saved, root <> "/link")
  assert invoke(["snapshot", root]) == exit.Refused
  assert invoke(["snapshot", root <> "/link"]) == exit.Refused
  assert invoke(["rollback", root, id]) == exit.Refused
  assert fs.read(root <> "/work") == Ok("keep")
  let assert Ok(_) = fs.delete_file(root <> "/link")
  let assert Ok(_) = fs.delete_file(saved <> "/work")
  assert invoke(["rollback", root, id]) == exit.Refused
  assert invoke(["rollback", root, "../work"]) == exit.Refused
  let assert Ok(_) = fs.create_symlink(root, saved <> "/work")
  assert invoke(["rollback", root, id]) == exit.Refused
  assert fs.read(root <> "/work") == Ok("keep")
}
