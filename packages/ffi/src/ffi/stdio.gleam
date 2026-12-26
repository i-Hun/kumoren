//// The part of the bridge that readies standard input and output for a protocol
//// of JSON lines.

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}

/// Reads and writes UTF-8 whatever the locale is, and moves the log of Erlang to
/// standard error, so that nothing else stands in standard output.
pub fn ready_for_protocol() -> Nil {
  setopts(atom.create("standard_io"), [
    #(atom.create("encoding"), atom.create("unicode")),
  ])
  let default = atom.create("default")
  remove_handler(default)
  let to =
    dict.from_list([#(atom.create("type"), atom.create("standard_error"))])
  add_handler(
    default,
    atom.create("logger_std_h"),
    dict.from_list([#(atom.create("config"), to)]),
  )
  Nil
}

@external(erlang, "io", "setopts")
fn setopts(device: Atom, options: List(#(Atom, Atom))) -> Dynamic

@external(erlang, "logger", "remove_handler")
fn remove_handler(id: Atom) -> Dynamic

@external(erlang, "logger", "add_handler")
fn add_handler(
  id: Atom,
  module: Atom,
  config: Dict(Atom, Dict(Atom, Atom)),
) -> Dynamic
