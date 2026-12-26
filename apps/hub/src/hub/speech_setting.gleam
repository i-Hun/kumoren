//// The server that reads text aloud. `hub/config` reads the environment and
//// calls this with its reader.

import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/company.{type Problem, Invalid, Missing}
import model_media

type Get =
  fn(String) -> Option(String)

const url_name = "KUMONREN_SPEECH_URL"

const key_name = "KUMONREN_SPEECH_KEY"

const model_name = "KUMONREN_SPEECH_MODEL"

const voice_name = "KUMONREN_SPEECH_VOICE"

const price_name = "KUMONREN_SPEECH_PRICE"

/// A long answer may take a server without a graphics card a while.
const timeout_ms = 120_000

/// Nothing set means that nothing is read aloud. With a part of the settings
/// the hub does not start. An empty value counts as not set, because Compose
/// passes those.
pub fn read(
  get: Get,
  other_secrets: List(String),
) -> Result(Option(model_media.Speaker), Problem) {
  let value = fn(name) { get(name) |> option.unwrap("") }
  let names = [url_name, key_name, model_name, voice_name, price_name]
  use <- bool.guard(
    list.all(names, fn(name) { value(name) == "" }),
    return: Ok(None),
  )
  use Nil <- result.try(
    list.try_each(names, fn(name) {
      case value(name) {
        "" -> Error(Missing(name))
        _ -> Ok(Nil)
      }
    }),
  )
  let key = value(key_name)
  use <- bool.guard(
    list.contains(other_secrets, key),
    return: Error(Invalid(key_name)),
  )
  use price <- result.try(
    int.parse(value(price_name)) |> result.replace_error(Invalid(price_name)),
  )
  model_media.openai_speaker(
    url: value(url_name),
    key:,
    model: value(model_name),
    voice: value(voice_name),
    // The version of the operator's prices, which the models require.
    price_version: value("KUMONREN_PRICE_VERSION"),
    character_price: price,
    timeout_ms:,
  )
  |> result.map(Some)
  |> result.map_error(fn(invalid) {
    case invalid.field {
      "url" -> Invalid(url_name)
      "key" -> Invalid(key_name)
      "input_price" | "output_price" -> Invalid(price_name)
      "price_version" -> Invalid("KUMONREN_PRICE_VERSION")
      // `name`, the only field left.
      _ -> Invalid(model_name)
    }
  })
}
