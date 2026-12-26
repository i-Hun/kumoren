//// The route, provider and limits of one model. Only the setting names vary
//// between the first model and the additional ones.

import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/company.{type Problem, Invalid, Missing}
import hub/model_profile.{type ModelProfile}
import hub/model_retry
import hub/provider_setting
import hub/route_setting
import models

pub type Model {
  Model(
    model: String,
    spare_for: Option(String),
    model_profile: ModelProfile,
    route: models.Route,
    input_tokens: Int,
    provider: models.Provider,
    turn_limit_micro: Int,
    turn_request_limit: Int,
    retry: models.Policy,
  )
}

type Get =
  fn(String) -> Option(String)

/// Room for the tools, the task and a few steps beside the answer.
const input_tokens_minimum = 8192

/// A request is JSON inside JSON, at most twice as long, and has to stay under
/// the body limit of the engine routes.
const context_tokens_maximum = 450_000

/// The engine waits longer than this for the answer of the hub.
const model_seconds_maximum = 600

/// A lower limit would refuse every turn of this model. Gives the name of the
/// setting that is too low and what it needs.
pub fn limits(
  model: Model,
  prefix: String,
  budget_micro: Int,
) -> Result(Nil, #(String, Int)) {
  let needed = models.smallest_request_micro(model.route)
  use <- bool.guard(
    budget_micro < needed,
    Error(#("KUMONREN_BUDGET_MICRO", needed)),
  )
  use <- bool.guard(
    model.turn_limit_micro < needed,
    Error(#(prefix <> "TURN_LIMIT_MICRO", needed)),
  )
  Ok(Nil)
}

/// The memory service also needs to know which provider keys not to share.
pub fn additional_prefixes(
  value: fn(String) -> String,
) -> Result(List(String), Problem) {
  let name = "KUMONREN_ADDITIONAL_MODELS"
  case value(name) {
    "" -> Ok([])
    text -> {
      let ids = string.split(text, ",")
      use <- bool.guard(
        !list.all(ids, valid_id) || list.unique(ids) != ids,
        Error(Invalid(name)),
      )
      Ok(list.map(ids, fn(id) { "KUMONREN_" <> id <> "_" }))
    }
  }
}

/// CACHED_INPUT_PRICE already names a price of the first model. An underscore
/// inside an ID would allow the same collision between two additional models.
fn valid_id(id: String) -> Bool {
  let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  case string.to_graphemes(id) {
    [] -> False
    [first, ..rest] ->
      id != "CACHED"
      && string.contains(letters, first)
      && list.all(rest, string.contains(letters <> "0123456789", _))
  }
}

/// Only the primary can nominate a spare. Additional model IDs are not names.
pub fn spare(
  get: Get,
  primary: String,
  others: List(Model),
) -> Result(List(Model), Problem) {
  let setting = "KUMONREN_MODEL_SPARE"
  case get(setting) {
    None | Some("") -> Ok(others)
    Some(name) -> {
      use <- bool.guard(
        !list.any(others, fn(model) { model.model == name }),
        Error(Invalid(setting)),
      )
      Ok(
        list.map(others, fn(model) {
          case model.model == name {
            True -> Model(..model, spare_for: Some(primary))
            False -> model
          }
        }),
      )
    }
  }
}

pub fn spare_for(models: List(Model), primary: String) -> Option(Model) {
  list.find(models, fn(model) { model.spare_for == Some(primary) })
  |> option.from_result
}

/// Use exactly the first model's validators. Errors name the actual setting,
/// never its value, even when it is the key of a provider.
pub fn additional(
  get: Get,
  prefix: String,
  secrets: List(String),
) -> Result(Model, Problem) {
  let qualify = fn(name) { string.replace(name, "KUMONREN_", prefix) }
  read(fn(name) { get(qualify(name)) }, secrets)
  |> result.map_error(fn(problem) {
    case problem {
      Missing(name) -> Missing(qualify(name))
      Invalid(name) -> Invalid(qualify(name))
      company.Served(name) -> company.Served(qualify(name))
    }
  })
}

pub fn read(get: Get, secrets: List(String)) -> Result(Model, Problem) {
  use model <- result.try(required(get, "KUMONREN_MODEL"))
  let profile = "KUMONREN_MODEL_PROFILE"
  use value <- result.try(required(get, profile))
  use model_profile <- result.try(
    model_profile.read(value) |> result.replace_error(Invalid(profile)),
  )
  use #(route, output) <- result.try(priced_route(get, model))
  use input_tokens <- result.try(input_tokens(get, output))
  use route <- result.try(route_setting.read(get, route, input_tokens:))
  let timeout = "KUMONREN_MODEL_TIMEOUT_SECONDS"
  use timeout_seconds <- result.try(positive(get, timeout))
  use <- bool.guard(
    timeout_seconds > model_seconds_maximum,
    Error(Invalid(timeout)),
  )
  use #(provider, endpoint) <- result.try(provider_setting.read(
    get,
    secrets,
    timeout_seconds,
  ))
  // A cached answer of one endpoint says nothing about another.
  let route = case models.cacheable(route) {
    True -> models.scoped(route, endpoint, 0)
    False -> route
  }
  use retry <- result.try(
    model_retry.policy(timeout_seconds)
    |> result.replace_error(Invalid(timeout)),
  )
  use turn_limit_micro <- result.try(positive(get, "KUMONREN_TURN_LIMIT_MICRO"))
  use turn_request_limit <- result.map(positive(
    get,
    "KUMONREN_TURN_REQUEST_LIMIT",
  ))
  Model(
    model:,
    spare_for: None,
    model_profile:,
    route:,
    input_tokens:,
    provider:,
    turn_limit_micro:,
    turn_request_limit:,
    retry:,
  )
}

fn required(get: Get, name: String) -> Result(String, Problem) {
  get(name) |> option.to_result(Missing(name))
}

fn positive(get: Get, name: String) -> Result(Int, Problem) {
  use value <- result.try(required(get, name))
  case int.parse(value) {
    Ok(number) if number > 0 -> Ok(number)
    _ -> Error(Invalid(name))
  }
}

/// Prices are microdollars per million tokens. None of them has a default.
fn priced_route(
  get: Get,
  model: String,
) -> Result(#(models.Route, Int), Problem) {
  use price_version <- result.try(required(get, "KUMONREN_PRICE_VERSION"))
  use input_price <- result.try(positive(get, "KUMONREN_INPUT_PRICE"))
  use output_price <- result.try(positive(get, "KUMONREN_OUTPUT_PRICE"))
  use max_output_tokens <- result.try(positive(
    get,
    "KUMONREN_MAX_OUTPUT_TOKENS",
  ))
  models.route(
    name: model,
    price_version:,
    input_price:,
    output_price:,
    max_output_tokens:,
  )
  |> result.map_error(fn(invalid) {
    case invalid.field {
      "price_version" -> Invalid("KUMONREN_PRICE_VERSION")
      _ -> Invalid("KUMONREN_MODEL")
    }
  })
  |> result.map(fn(route) { #(route, max_output_tokens) })
}

fn input_tokens(get: Get, output: Int) -> Result(Int, Problem) {
  use context <- result.try(positive(get, "KUMONREN_CONTEXT_TOKENS"))
  let input = context - output
  case input >= input_tokens_minimum && context <= context_tokens_maximum {
    True -> Ok(input)
    False -> Error(Invalid("KUMONREN_CONTEXT_TOKENS"))
  }
}
