//// This module contains the code to run the sql queries defined in
//// `./src/models/find_answer/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `find_answer` query
/// defined in `./src/models/find_answer/sql/find_answer.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindAnswerRow {
  FindAnswerRow(
    input_digest: String,
    model: String,
    output: String,
    input_tokens: Int,
    output_tokens: Int,
    cached_input_tokens: Int,
    cache_write_tokens: Int,
    input_bytes: Int,
    route: String,
  )
}

/// The saved answer of one request id, if it was saved.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_answer(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(FindAnswerRow), pog.QueryError) {
  let decoder = {
    use input_digest <- decode.field(0, decode.string)
    use model <- decode.field(1, decode.string)
    use output <- decode.field(2, decode.string)
    use input_tokens <- decode.field(3, decode.int)
    use output_tokens <- decode.field(4, decode.int)
    use cached_input_tokens <- decode.field(5, decode.int)
    use cache_write_tokens <- decode.field(6, decode.int)
    use input_bytes <- decode.field(7, decode.int)
    use route <- decode.field(8, decode.string)
    decode.success(FindAnswerRow(
      input_digest:,
      model:,
      output:,
      input_tokens:,
      output_tokens:,
      cached_input_tokens:,
      cache_write_tokens:,
      input_bytes:,
      route:,
    ))
  }

  "-- The saved answer of one request id, if it was saved.
select
  input_digest,
  model,
  output,
  input_tokens,
  output_tokens,
  cached_input_tokens,
  cache_write_tokens,
  input_bytes,
  route
from models.answer
where request_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `has_answer` query
/// defined in `./src/models/find_answer/sql/has_answer.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type HasAnswerRow {
  HasAnswerRow(request_id: String)
}

/// A paid answer may predate the journal entry of a killed engine.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn has_answer(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(HasAnswerRow), pog.QueryError) {
  let decoder = {
    use request_id <- decode.field(0, decode.string)
    decode.success(HasAnswerRow(request_id:))
  }

  "-- A paid answer may predate the journal entry of a killed engine.
select request_id from models.answer where request_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `last_input` query
/// defined in `./src/models/find_answer/sql/last_input.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LastInputRow {
  LastInputRow(input_tokens: Int, input_bytes: Int)
}

/// The newest measured input among the answers of one model under these ids.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn last_input(
  db: pog.Connection,
  arg_1: List(String),
  route: String,
) -> Result(pog.Returned(LastInputRow), pog.QueryError) {
  let decoder = {
    use input_tokens <- decode.field(0, decode.int)
    use input_bytes <- decode.field(1, decode.int)
    decode.success(LastInputRow(input_tokens:, input_bytes:))
  }

  "-- The newest measured input among the answers of one model under these ids.
select input_tokens, input_bytes
from models.answer
where request_id = any($1) and route = $2 and input_bytes > 0
order by created_at desc
limit 1;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.parameter(pog.text(route))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
