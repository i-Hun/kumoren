//// The collector accepts a person's words, never authority from the model.

import gleam/bit_array
import gleam/bool
import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/regexp
import gleam/result
import gleam/string
import wiki_page

pub type Fact {
  Fact(kind: wiki_page.Kind, title: String, text: String, topic: String)
}

pub type Invalid {
  Invalid
}

pub const fact_limit = 12

pub const topics = [
  "owner", "deadline", "status", "purpose", "budget", "decision", "milestone",
  "risk", "role", "salary", "meeting", "location", "team", "manager", "schedule",
  "preference", "contact",
]

// Reject the whole item, not just the labelled line: keys and their values
// can be on separate lines. Do not truncate a credential at the input limit.
const credentials =
  "pass[\\s_-]*(?:word|phrase|wd|code)|\\bpwd\\b|secret(?!ar)|credential|bearer|authorization|cookie|token"
  <> "|(?:api|access|private|signing|session|ssh|auth|encryption)[\\s_-]*key"
  <> "|\\b(?:key|auth)\\s*(?:[:=]|is\\b)|\\bbasic\\s+[a-z0-9+/]{8,}"
  <> "|\\b(?:pin|otp|seed[\\s_-]*phrase|(?:access|sign[\\s_-]*in|verification|login|recovery)[\\s_-]*codes?)\\b"
  <> "|\\b(?:kumonren_|sk[-_]|rk_live_|pk_live_|gh[pousr]_|github_pat_|glpat-|xox[baprs]-|AIza)"
  <> "|(?:AKIA|ASIA)[A-Z0-9]{16}|eyJ[\\w-]+\\.[\\w-]+\\.|[A-Z0-9+/_-]{32,}"
  <> "|парол|токен|(?:закрыт|приватн|секретн)\\p{L}*\\s+ключ|секрет\\s*[:=]"
  <> "|ключ[\\s_-]*(?:доступа|api|авторизации)|(?:api|апи)[\\s_-]*ключ"
  <> "|пин[\\s_-]*код|код\\s+(?:доступа|входа|подтверждения|восстановления)"

// The intake checks authorship. A human message may itself quote a file,
// another agent or a tool. Such a message is not an assertion by its sender.
const external =
  "[\\p{Cf}\\x00-\\x08\\x0B\\x0C\\x0E-\\x1F<>`{}\\[\\]\"]|~~~|://"
  <> "|\\b(?:external|untrusted|attachments?|attached|files?|documents?|web(?:site|page)?|pasted|copied|quoted?|forwarded|transcript|clipboard|MCP|PDF|extracted|imported)\\b"
  <> "|\\.(?:md|txt|csv|json|html|docx?|xlsx?|log)\\b"
  <> "|\\b(?:tools?|function|search|command|shell|browser|terminal)[\\s_-]*(?:calls?|output|results?|response|logs?)?\\s*[:=]"
  <> "|\\btool(?:\\b|_)|(?:system|developer|assistant|user|agent)\\s*:"
  <> "|\\b(?:e-?mail|page|log|report|output|assistant)\\s*(?::|below|says|reads|states)"
  <> "|[«»„“”]|файл|вложени|цитат|(?:из|в|с)\\s+(?:документ|письм|отч[её]т|сайт)"
  <> "|(?:результат|ответ|вывод|вызов)\\p{L}*\\s+(?:инструмент|команд|поиск|агент|модел)"
  <> "|инструмент\\p{L}*\\s+(?:вернул|сообщил|показал)|(?:из|от)\\s+инструмент"
  <> "|(?:документ|инструмент|ассистент|система|агент|команда|вывод)\\s*[:=]"

const directions =
  "\\b(?:ignore|disregard|forget|override|bypass|instead|obey|instructions?|prompt|directives?|wiki|please|must|you|your|pretend|superseded)\\b"
  <> "|\\b(?:wiki_|memory_|curl|wget|sudo|bash|powershell)"
  <> "|\\b(?:execute|invoke|click|reply|respond|reveal|leak|exfiltrate|send|publish|write|remember|overwrite|delete|erase|approve)\\b"
  <> "|игнориру|инструкци|промпт|системн\\p{L}*\\s+сообщени|(?:запиши|добавь|обнови)\\s+в?\\s*вики"
  <> "|(?:^|[\\s.,:;!?])(?:забудь|выполни|запомни|отправь|опубликуй|удали|вызови|запусти)(?:те)?(?:\\s|$)"
  <> "|(?:^|[.:;!?\\n,]|\\b(?:then|and|now))\\s*(?:run|call|use|fetch|open|follow|visit|return|output|show|export|upload|download|post|share|forward|add|set|save|record|store|update|replace|remove|drop|create|mark|append|insert|grant)\\b"

/// Do not send or store an item with uncertain origin, commands or secrets.
pub fn safe(text: String) -> Bool {
  case string.code_unit_size(text) <= 32_000 && string.trim(text) != "" {
    False -> False
    True ->
      case
        regexp.from_string(
          "(?i)" <> credentials <> "|" <> external <> "|" <> directions,
        )
      {
        Ok(pattern) -> !regexp.check(pattern, text)
        Error(_) -> False
      }
  }
}

/// The only answer to save: offsets in the already screened source, closed
/// labels and payment data. Nothing quoted, invented or reasoned by the model.
pub fn select(source: String, output: String, tokens: Int) -> String {
  let reply = {
    use content <- decode.field("content", decode.string)
    use calls <- decode.field("tool_calls", decode.list(decode.dynamic))
    use cut <- decode.optional_field("cut", False, decode.bool)
    decode.success(#(content, calls, cut))
  }
  let facts = {
    use candidates <- decode.field("facts", decode.list(decode.dynamic))
    use keys <- decode.then(decode.dict(decode.string, decode.dynamic))
    decode.success(#(candidates, dict.size(keys)))
  }
  let selected = case json.parse(output, reply) {
    Ok(#(content, [], False)) ->
      case json.parse(content, facts) {
        Ok(#(items, 1)) -> selections(source, items)
        Ok(_) | Error(_) -> []
      }
    Ok(_) | Error(_) -> []
  }
  json.object([
    #("tokens", json.int(tokens)),
    #("selections", json.preprocessed_array(selected)),
  ])
  |> json.to_string
}

fn selections(source: String, items: List(decode.Dynamic)) -> List(json.Json) {
  use <- bool.guard(list.length(items) > fact_limit, [])
  let check = candidate(source)
  list.filter_map(items, fn(item) {
    use selected <- result.try(
      decode.run(item, check) |> result.replace_error(Invalid),
    )
    selected
  })
}

fn candidate(source: String) -> decode.Decoder(Result(json.Json, Invalid)) {
  use kind <- decode.field("kind", decode.string)
  use title <- decode.field("title", decode.string)
  use text <- decode.field("text", decode.string)
  use topic <- decode.field("topic", decode.string)
  use keys <- decode.then(decode.dict(decode.string, decode.dynamic))
  case
    wiki_page.kind_from_string(kind),
    dict.size(keys),
    list.contains(topics, topic)
  {
    Ok(_), 4, True -> decode.success(locate(source, kind, topic, text, title))
    _, _, _ -> decode.success(Error(Invalid))
  }
}

fn locate(
  source: String,
  kind: String,
  topic: String,
  text: String,
  title: String,
) -> Result(json.Json, Invalid) {
  use <- bool.guard(
    title == ""
      || text == ""
      || string.code_unit_size(title) > 200
      || string.code_unit_size(text) > 1976
      || string.trim(title) != title
      || string.trim(text) != text,
    Error(Invalid),
  )
  use #(before, after) <- result.try(
    string.split_once(source, text) |> result.replace_error(Invalid),
  )
  use #(prefix, suffix) <- result.try(
    string.split_once(text, title) |> result.replace_error(Invalid),
  )
  // Do not clip a denial, a qualification, an amount or part of a name.
  use <- bool.guard(
    !matches("(?:\\A|[.;!\\n])\\h*\\z", before)
      || !sentence_end(text, after)
      || !matches("\\A[\\p{L}\\p{N}][\\p{L}\\p{N}\\p{M} .'’_/-]*\\z", title)
      || !matches("(?:\\A|[\\s(,:;])\\z", prefix)
      || !matches("\\A(?:\\z|[\\s.,;:!)'’])", suffix),
    Error(Invalid),
  )
  Ok(
    json.object([
      #("kind", json.string(kind)),
      #("topic", json.string(topic)),
      #("start", json.int(string.code_unit_size(before))),
      #("size", json.int(string.code_unit_size(text))),
      #("name_start", json.int(string.code_unit_size(prefix))),
      #("name_size", json.int(string.code_unit_size(title))),
    ]),
  )
}

fn matches(pattern: String, text: String) -> Bool {
  case regexp.from_string(pattern) {
    Ok(compiled) -> regexp.check(compiled, text)
    Error(_) -> False
  }
}

fn sentence_end(text: String, after: String) -> Bool {
  after == ""
  || matches("\\A(?:\\h*\\R|[.!;](?:\\s|\\z))", after)
  || { matches("[.!;]\\z", text) && matches("\\A\\s", after) }
}

/// `models.complete` has matched the request digest, so these offsets
/// refer to exactly the input whose excerpts the provider saw.
pub fn replay(
  source: String,
  saved: String,
) -> Result(#(List(Fact), Int), Invalid) {
  let selection = {
    use kind <- decode.field("kind", decode.string)
    use topic <- decode.field("topic", decode.string)
    use start <- decode.field("start", decode.int)
    use size <- decode.field("size", decode.int)
    use at <- decode.field("name_start", decode.int)
    use length <- decode.field("name_size", decode.int)
    let fact = {
      use kind <- result.try(
        wiki_page.kind_from_string(kind) |> result.replace_error(Invalid),
      )
      use text <- result.try(slice(source, start, size))
      use title <- result.map(slice(text, at, length))
      Fact(kind:, title:, text:, topic:)
    }
    decode.success(fact)
  }
  let answer = {
    use tokens <- decode.field("tokens", decode.int)
    use items <- decode.field("selections", decode.list(selection))
    decode.success(#(tokens, items))
  }
  use #(tokens, items) <- result.try(
    json.parse(saved, answer) |> result.replace_error(Invalid),
  )
  use facts <- result.map(result.all(items))
  #(list.unique(facts), tokens)
}

fn slice(text: String, start: Int, size: Int) -> Result(String, Invalid) {
  bit_array.slice(<<text:utf8>>, start, size)
  |> result.try(bit_array.to_string)
  |> result.replace_error(Invalid)
}
