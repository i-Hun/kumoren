//// What a new version holds (ADR-0112). A person's words stay: an automatic
//// writer adds to them and replaces only its own.

import gleam/list
import gleam/set
import wiki_page.{type Statement, Statement}

/// The statements after an automatic writer gave `given`. `withdrawn` are the
/// sources that a person changed or removed.
pub fn automatic(
  current: List(Statement),
  given: List(#(String, String)),
  withdrawn withdrawn: List(String),
) -> List(Statement) {
  let kept = list.filter(current, fn(one) { one.by_person })
  let withdrawn = set.from_list(withdrawn)
  let texts = set.from_list(list.map(kept, fn(one) { one.text }))
  let added =
    list.filter_map(given, fn(one) {
      let #(text, source) = one
      case set.contains(withdrawn, source) || set.contains(texts, text) {
        True -> Error(Nil)
        False -> Ok(Statement(text:, source:, by_person: False))
      }
    })
  list.append(kept, added)
}

/// The statements after a person saved `given`, and the sources that they
/// changed or removed with it. What they left as it was stays as it was, unless
/// its source is withdrawn: then it is theirs now.
pub fn by_person(
  current: List(Statement),
  given: List(#(String, String)),
) -> #(List(Statement), List(String)) {
  let still = set.from_list(given)
  let withdrawn =
    list.filter_map(current, fn(one) {
      case set.contains(still, #(one.text, one.source)) {
        True -> Error(Nil)
        False -> Ok(one.source)
      }
    })
    |> list.unique
  let gone = set.from_list(withdrawn)
  let statements =
    list.map(given, fn(one) {
      let #(text, source) = one
      let untouched =
        list.any(current, fn(old) {
          old.text == text && old.source == source && !old.by_person
        })
      let by_person = !untouched || set.contains(gone, source)
      Statement(text:, source:, by_person:)
    })
  #(statements, withdrawn)
}
