//// The only place in the hub that reads the environment.

import airflow
import approvals
import envoy
import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/airflow_setting
import hub/audit_export/settings as audit_settings
import hub/autonomy.{type Autonomy}
import hub/claim_setting
import hub/company
import hub/gateway
import hub/launcher_setting
import hub/mattermost/settings as mattermost_settings
import hub/mcp/settings as mcp_settings
import hub/media
import hub/memory_setting
import hub/model_profile.{type ModelProfile}
import hub/model_setting.{type Model}
import hub/objects_setting
import hub/reports
import hub/scim_setting
import hub/skill_source
import hub/traces/settings as traces_settings
import hub/turn_key_setting
import hub/web_ui
import hub/webhook/settings as webhook_settings
import identity
import models
import objects
import webhooks

/// The settings of the hub.
pub type Config {
  Config(
    database_url: String,
    /// How many connections this hub holds.
    database_connections: Int,
    /// Bearer token of the local user.
    access_token: String,
    /// Where the people of a company sign in and who may enter. Without it the
    /// browser too takes the token of the local user.
    company: Option(company.Company),
    /// Bearer token with which an engine claims turns.
    engine_token: String,
    /// Signs the token of one turn, and accepts one more key while keys change.
    turn_key: identity.SigningKey,
    turn_seconds: Int,
    /// How long a claimed turn stays with an engine that is silent.
    claim_seconds: Int,
    /// How many turns of one person work at once.
    turns_per_person: Int,
    /// Models beside the one chosen by the operator for existing clients.
    additional_models: List(Model),
    /// The operator's model and its price.
    model: String,
    /// How much the personal agent guides that model.
    model_profile: ModelProfile,
    /// Its price, and how many tokens one image takes if it sees images.
    route: models.Route,
    /// What a model request may hold: the context of the model without the
    /// room for its answer. A byte counts as a token.
    input_tokens: Int,
    /// The OpenAI-compatible endpoint that serves the model.
    provider: models.Provider,
    budget_micro: Int,
    turn_limit_micro: Int,
    /// Model requests of one turn.
    turn_request_limit: Int,
    /// How often and how long a refused model request may be sent again.
    retry: models.Policy,
    /// The files of the two reports to compare, or none.
    report_files: List(String),
    launcher: Option(launcher_setting.Launcher),
    /// Where the content of files is.
    bucket: objects.Bucket,
    web_ui: Option(web_ui.Ui),
    /// Where the `send` tool posts, or no such tool.
    send_url: Option(String),
    approval_seconds: Int,
    autonomy: Autonomy,
    mattermost: Option(mattermost_settings.Settings),
    mcp: Option(mcp_settings.Settings),
    /// Hosts besides the public ones that skills may be imported from.
    skill_hosts: List(#(String, skill_source.Forge)),
    airflow: airflow.Servers,
    /// Where programs may hear of their turns, or nobody hears.
    webhooks: Option(webhooks.Settings),
    /// Triggers take events of other programs only with it.
    event_secret: Option(String),
    memory: Option(memory_setting.Setting),
    media: media.Media,
    /// Where the traces of ended turns go.
    traces: Option(traces_settings.Settings),
    /// Where the entries of the action log go.
    audit_url: Option(String),
    bind: String,
    port: Int,
  )
}

/// The setting that is wrong. Its value is not told.
pub type ConfigError {
  Missing(name: String)
  Invalid(name: String)
  TooLow(name: String, needed: Int)
  Served(name: String)
}

const token_minimum = 32

/// The longest lifetime that `identity` issues.
const turn_seconds_maximum = 900

type Get =
  fn(String) -> Option(String)

/// A command that does its work and ends needs no service credentials or current
/// model settings.
pub fn command_database() -> Result(String, ConfigError) {
  required(environment, "DATABASE_URL")
}

/// Reads what a command needs beside the database, with the reader of its module.
pub fn command_setting(read: fn(Get) -> value) -> value {
  read(environment)
}

fn environment(name: String) -> Option(String) {
  envoy.get(name) |> option.from_result
}

fn problem(problem: company.Problem) -> ConfigError {
  case problem {
    company.Missing(name:) -> Missing(name:)
    company.Invalid(name:) -> Invalid(name:)
    company.Served(name:) -> Served(name:)
  }
}

/// Reads the environment of the process.
pub fn load() -> Result(Config, ConfigError) {
  read(environment)
}

/// Gives the first setting that is missing or wrong.
pub fn read(get: Get) -> Result(Config, ConfigError) {
  use database_url <- result.try(required(get, "DATABASE_URL"))
  use database_connections <- result.try(within(
    get,
    "KUMONREN_DATABASE_CONNECTIONS",
    default: 20,
    from: 1,
    to: 200,
  ))
  use access_token <- result.try(token(get, "KUMONREN_TOKEN"))
  use company <- result.try(company.read(get) |> result.map_error(problem))
  use engine_token <- result.try(token(get, "KUMONREN_ENGINE_TOKEN"))
  // One secret for both would let the user act as an engine.
  use _ <- result.try(case engine_token == access_token {
    True -> Error(Invalid("KUMONREN_ENGINE_TOKEN"))
    False -> Ok(Nil)
  })
  use #(turn_key, secrets) <- result.try(
    turn_key_setting.read(get, [access_token, engine_token])
    |> result.map_error(problem),
  )
  use #(company, secrets) <- result.try(
    scim_setting.read(get, company, secrets) |> result.map_error(problem),
  )
  use turn_seconds <- result.try(within(
    get,
    "KUMONREN_TURN_SECONDS",
    default: turn_seconds_maximum,
    from: 1,
    to: turn_seconds_maximum,
  ))
  use claim_setting.Claims(seconds: claim_seconds, turns_per_person:) <- result.try(
    claim_setting.read(get) |> result.map_error(problem),
  )
  use approval_seconds <- result.try(within(
    get,
    "KUMONREN_APPROVAL_SECONDS",
    default: 3600,
    from: 1,
    to: approvals.max_ttl_seconds,
  ))
  use autonomy <- result.try(
    autonomy.read(get) |> result.map_error(fn(error) { Invalid(error.name) }),
  )
  use send_url <- result.try(
    gateway.url(get("KUMONREN_SEND_URL"))
    |> result.replace_error(Invalid("KUMONREN_SEND_URL")),
  )
  use #(launcher, secrets) <- result.try(
    launcher_setting.read(get, secrets, token_minimum)
    |> result.map_error(problem),
  )
  use first <- result.try(
    model_setting.read(get, secrets) |> result.map_error(problem),
  )
  use mattermost <- result.try(
    mattermost_settings.read(get)
    |> result.map_error(fn(error) { Invalid(error.name) }),
  )
  use traces <- result.try(
    traces_settings.read(get) |> result.map_error(problem),
  )
  use audit_url <- result.try(
    audit_settings.read(get) |> result.map_error(problem),
  )
  use mcp <- result.try(
    mcp_settings.read(get, secrets) |> result.map_error(problem),
  )
  use skill_hosts <- result.try(
    skill_source.parse_hosts(
      get("KUMONREN_SKILL_GIT_HOSTS") |> option.unwrap(""),
    )
    |> result.replace_error(Invalid("KUMONREN_SKILL_GIT_HOSTS")),
  )
  use airflow <- result.try(
    airflow_setting.read(get) |> result.map_error(problem),
  )
  use webhooks <- result.try(
    webhook_settings.read(get, secrets) |> result.map_error(problem),
  )
  use event_secret <- result.try(
    webhook_settings.event_secret(get, secrets) |> result.map_error(problem),
  )
  use memory <- result.try(
    memory_setting.read(get) |> result.map_error(problem),
  )
  use media <- result.try(media.read(get, secrets) |> result.map_error(problem))
  use budget_micro <- result.try(positive(get, "KUMONREN_BUDGET_MICRO"))
  use _ <- result.try(limits(first, "KUMONREN_", budget_micro))
  use additional_models <- result.try(additional_models(
    get,
    secrets,
    first.model,
    budget_micro,
  ))
  use report_files <- result.try(
    reports.pair(get, "KUMONREN_REPORT_A", "KUMONREN_REPORT_B")
    |> result.map_error(fn(problem) {
      case problem {
        reports.NotSet(name) -> Missing(name)
        reports.SameName(name) -> Invalid(name)
      }
    }),
  )
  use bucket <- result.try(
    objects_setting.read(get) |> result.map_error(problem),
  )
  use web_ui <- result.try(
    web_ui.setting(get("KUMONREN_UI_DIR"))
    |> result.replace_error(Invalid("KUMONREN_UI_DIR")),
  )
  use port <- result.map(case get("PORT") {
    Some(port) -> int.parse(port) |> result.replace_error(Invalid("PORT"))
    None -> Ok(4000)
  })
  let bind = get("BIND") |> option.unwrap("127.0.0.1")
  Config(
    database_url:,
    database_connections:,
    access_token:,
    company:,
    engine_token:,
    turn_key:,
    turn_seconds:,
    claim_seconds:,
    turns_per_person:,
    additional_models:,
    model: first.model,
    model_profile: first.model_profile,
    route: first.route,
    input_tokens: first.input_tokens,
    provider: first.provider,
    budget_micro:,
    turn_limit_micro: first.turn_limit_micro,
    turn_request_limit: first.turn_request_limit,
    retry: first.retry,
    report_files:,
    launcher:,
    bucket:,
    web_ui:,
    send_url:,
    approval_seconds:,
    autonomy:,
    mattermost:,
    mcp:,
    airflow:,
    webhooks:,
    event_secret:,
    memory:,
    media:,
    traces:,
    audit_url:,
    skill_hosts:,
    bind:,
    port:,
  )
}

fn required(get: Get, name: String) -> Result(String, ConfigError) {
  get(name) |> option.to_result(Missing(name))
}

fn token(get: Get, name: String) -> Result(String, ConfigError) {
  use value <- result.try(required(get, name))
  case string.length(value) >= token_minimum {
    True -> Ok(value)
    False -> Error(Invalid(name))
  }
}

fn positive(get: Get, name: String) -> Result(Int, ConfigError) {
  use value <- result.try(required(get, name))
  case int.parse(value) {
    Ok(number) if number > 0 -> Ok(number)
    _ -> Error(Invalid(name))
  }
}

fn additional_models(
  get: Get,
  secrets: List(String),
  first: String,
  budget_micro: Int,
) -> Result(List(Model), ConfigError) {
  use prefixes <- result.try(
    model_setting.additional_prefixes(fn(name) {
      get(name) |> option.unwrap("")
    })
    |> result.map_error(problem),
  )
  list.try_fold(prefixes, [], fn(others, prefix) {
    use model <- result.try(
      model_setting.additional(get, prefix, secrets)
      |> result.map_error(problem),
    )
    use <- bool.guard(
      model.model == first
        || list.any(others, fn(other: Model) { other.model == model.model }),
      Error(Invalid(prefix <> "MODEL")),
    )
    use _ <- result.map(limits(model, prefix, budget_micro))
    [model, ..others]
  })
  |> result.try(fn(models) {
    model_setting.spare(get, first, models) |> result.map_error(problem)
  })
  |> result.map(list.reverse)
}

fn limits(
  model: Model,
  prefix: String,
  budget_micro: Int,
) -> Result(Nil, ConfigError) {
  model_setting.limits(model, prefix, budget_micro)
  |> result.map_error(fn(low) { TooLow(low.0, low.1) })
}

fn within(
  get: Get,
  name: String,
  default default: Int,
  from minimum: Int,
  to maximum: Int,
) -> Result(Int, ConfigError) {
  case get(name) {
    None -> Ok(default)
    Some(raw) ->
      case int.parse(raw) {
        Ok(value) if value >= minimum && value <= maximum -> Ok(value)
        _ -> Error(Invalid(name))
      }
  }
}

/// For the log of a start that failed.
pub fn describe(error: ConfigError) -> String {
  case error {
    Missing(name:) -> name <> " is not set"
    Invalid(name:) -> name <> " has an invalid value"
    TooLow(name:, needed:) ->
      name
      <> " is too low for any turn: one model request may cost "
      <> int.to_string(needed)
      <> " microdollars"
    Served(name:) -> name <> " is a path that the hub already serves"
  }
}
