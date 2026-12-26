//// What the routes need, and how the hub connects its modules for it.

import airflow
import audit
import gleam/erlang/process
import gleam/list
import gleam/option.{type Option, None, Some}
import history
import hub/autonomy.{type Autonomy}
import hub/claimed_meter
import hub/clock
import hub/company
import hub/config.{type Config}
import hub/directory_sync
import hub/gateway.{type Gateway}
import hub/key_owner
import hub/launcher_setting
import hub/mattermost/chat
import hub/mattermost/settings as mattermost_settings
import hub/mattermost/teams_bot
import hub/media
import hub/memory_setting
import hub/message_intake
import hub/model_meter
import hub/model_profile.{type ModelProfile}
import hub/model_setting
import hub/observe
import hub/reports
import hub/skill_source
import hub/turn_events/watcher
import hub/web_ui
import hub/webhook/report
import identity
import mattermost
import mcp_calls
import mcp_hub
import memory
import models
import objects
import people
import pog
import rights
import sessions
import storage
import tasks
import usage
import webhooks

/// The one budget of the single local user.
pub const account = "local"

/// The budget has no end: one period holds all spend.
pub const period = "all"

/// The longest that a model waits for a tool of an MCP server.
const mcp_timeout_ms = 120_000

/// The message route: session id, request key, text, name of person's sandbox.
pub type AcceptMessage =
  fn(String, String, String, String) ->
    Result(sessions.Receipt, sessions.Refusal)

/// A message that chooses its model or a named agent.
pub type AcceptWithChoice =
  fn(String, String, String, String, message_intake.Choice) ->
    Result(sessions.Receipt, sessions.Refusal)

/// The launcher of the sandboxes, one for each person.
pub type Sandbox {
  /// `name_of` gives the name of the sandbox of a person, `key` the key that
  /// opens the sandbox of this name and no other.
  Sandbox(
    url: String,
    name_of: fn(String) -> String,
    key: fn(String) -> String,
    offered: launcher_setting.Offered,
  )
}

/// The chat bot; `api.surface` says of which chat.
pub type Mattermost {
  Mattermost(store: mattermost.Store, api: mattermost.Api)
}

/// The tools behind the gateway to MCP servers.
pub type McpTools {
  McpTools(
    catalog: mcp_hub.Catalog,
    keys: mcp_hub.Keys,
    gateway: mcp_calls.Gateway,
    callback: Option(String),
  )
}

/// A conversation of a person: the id of its session, its name and the scope of
/// its team, none for a personal one.
pub type Owned =
  #(String, String, Option(String))

/// Whose conversation is whose: the functions of `rights` for sessions.
pub type Conversations {
  Conversations(
    /// Person, name and the id of a new session.
    open: fn(String, String, String) -> Result(String, rights.Refusal),
    /// Person and name.
    find: fn(String, String) -> Result(String, rights.Refusal),
    owner: fn(String) -> Result(String, rights.Refusal),
    /// Person, team, name and the id of a new session.
    open_team: fn(String, String, String, String) ->
      Result(String, rights.Refusal),
    /// Person, team and name.
    find_team: fn(String, String, String) -> Result(String, rights.Refusal),
    /// The owner of a session, its team and what the owner may use now. A
    /// session without an owner belongs to the local user.
    right: fn(String) -> Result(rights.SessionRight, rights.Refusal),
    /// Person and scope: may they work there now.
    may_use: fn(String, String) -> Result(Nil, rights.Refusal),
    /// Every scope where the person may work now.
    scopes: fn(String) -> Result(List(String), rights.Refusal),
    of_person: fn(String) -> Result(List(Owned), storage.Failure),
    /// Everybody's, each with its person.
    of_all: fn() -> Result(List(#(String, Owned)), storage.Failure),
    /// Adds the entry of a change to the action log, in its transaction.
    record_change: fn(pog.Connection, audit.Action) ->
      Result(Nil, storage.Failure),
  )
}

/// One value for all routes. Tests replace single fields with fakes.
pub type Context {
  Context(
    access_token: String,
    people: people.Store,
    /// The provider of the company, or none for one local user.
    company: Option(people.Provider),
    /// Whom the company lets in without an approval.
    door: people.Door,
    /// Without it the company directory has no address here.
    scim: Option(company.Scim),
    /// Segments of the address where the provider sends the browser back.
    callback_path: List(String),
    conversations: Conversations,
    /// Adds an entry to the action log that describes no change of its own.
    record: fn(audit.Action) -> Result(Nil, storage.Failure),
    /// This and `may_start` can ask the provider: not inside a transaction.
    /// May work go on for a person who is not here.
    is_active: fn(String) -> Result(Bool, people.Refusal),
    /// May new work start for a person who is not here.
    may_start: fn(String) -> Result(people.Start, people.Refusal),
    engine_token: String,
    /// Authority for launcher callbacks only, never included in engine grants.
    launcher_token: Option(String),
    accept_message: AcceptMessage,
    accept_with_choice: AcceptWithChoice,
    turns: sessions.TurnStore,
    /// For a write of two modules in one transaction.
    db: pog.Connection,
    /// Holds the content of files.
    bucket: objects.Bucket,
    history: history.HistoryStore,
    /// What a model request may hold: its messages and its tools.
    input_tokens: Int,
    journal: audit.Journal,
    /// The process that wakes the open event streams.
    watcher: process.Name(watcher.Message),
    /// The boards of tasks.
    tasks: tasks.Store,
    /// The same boards for changes that go into the action log, as whose.
    board_store: fn(audit.Actor) -> tasks.Store,
    documents: mcp_hub.DocumentStore,
    meter: fn(identity.Grant) -> models.Meter,
    answers: models.Answers,
    /// Without an adapter no model call reserves or sends anything.
    provider: Option(models.Provider),
    additional_models: List(model_setting.Model),
    model: String,
    /// Sent to the engine with a claim. No token holds it.
    model_profile: ModelProfile,
    route: models.Route,
    turn_limit_micro: Int,
    turn_request_limit: Int,
    /// How often and how long a refused model request may be sent again.
    retry: models.Policy,
    /// The clock and the pause of the attempts between sends.
    timer: models.Timer,
    turn_key: identity.SigningKey,
    clock: identity.Clock,
    turn_seconds: Int,
    /// The lease of a claim, and of each renewal.
    claim_seconds: Int,
    /// Names of the documents that a turn compares.
    reports: List(String),
    sandbox: Option(Sandbox),
    web_ui: Option(web_ui.Ui),
    /// What turns cost, asked once for all. One without requests is left out.
    turn_costs: fn(List(String)) ->
      Result(List(#(String, usage.TurnCost)), storage.Failure),
    /// What a person is asked about before a call goes out.
    autonomy: Autonomy,
    /// The receiver of `send`; without it the tool is not offered.
    send: Option(Gateway),
    mcp: Option(McpTools),
    /// Where skills can be imported from.
    skill_sources: skill_source.Sources,
    /// MCP servers of the hub itself, which work in Airflow.
    airflow: airflow.Servers,
    /// Without one nobody searches the memory records.
    memory_engine: Option(memory.Engine),
    /// What is not set up there is not offered.
    media: media.Media,
    /// How long a question to a person stays open.
    approval_seconds: Int,
    /// The second surface of the personal agent, if it is configured.
    mattermost: Option(Mattermost),
    /// Set with the bot of WhatsApp, which calls the hub.
    whatsapp: Option(mattermost_settings.Webhook),
    /// Only with the bot of Teams, which Microsoft calls.
    teams: Option(teams_bot.Intake),
    /// Without it no program hears of its turns.
    webhooks: Option(webhooks.Settings),
    event_secret: Option(String),
    /// The budget that all turns are paid from.
    account: String,
    period: String,
    /// Counts errors of the model for the operator.
    model_failed: fn(observe.ModelError, Int) -> Nil,
  )
}

/// Connects the modules to database and settings; sends and writes nothing.
pub fn build(
  db: pog.Connection,
  config: Config,
  provider: Option(models.Provider),
) -> Context {
  let turns_per_person = config.turns_per_person
  let #(turns, board_store) = case config.webhooks {
    Some(_) -> #(
      sessions.postgres_turns_telling(db, turns_per_person:, tell: report.ended),
      tasks.postgres_telling(db, _, tell: report.card),
    )
    None -> #(
      sessions.postgres_turns_limited(db, turns_per_person),
      tasks.postgres_recorded(db, _),
    )
  }
  let person_store = people.postgres(db)
  let provider_of_company = directory_sync.provider(db, config.company)
  let background = people.background(person_store, provider_of_company)
  let operator = config.model
  let available = model_names(operator, config.additional_models)
  let accept = fn(id, key, text, sandbox, choice) {
    message_intake.accept(
      db,
      operator,
      available,
      id,
      key,
      text,
      sandbox,
      choice,
    )
  }
  Context(
    access_token: config.access_token,
    people: person_store,
    company: provider_of_company,
    door: company.door(config.company),
    scim: company.scim(config.company),
    callback_path: company.callback_path(config.company),
    conversations: conversations(db),
    record: audit.record_action(db, _),
    is_active: key_owner.or_service(background.may_go_on, service: True),
    may_start: key_owner.or_service(
      background.may_start,
      service: people.MayStart,
    ),
    engine_token: config.engine_token,
    launcher_token: option.map(config.launcher, fn(launcher) { launcher.token }),
    accept_message: fn(id, key, text, sandbox) {
      accept(
        id,
        key,
        text,
        sandbox,
        message_intake.Choice(message_intake.Operator, None, None),
      )
    },
    accept_with_choice: accept,
    turns:,
    db:,
    bucket: config.bucket,
    history: history.postgres(db),
    input_tokens: config.input_tokens,
    journal: audit.postgres(db),
    watcher: process.new_name("turn_watcher"),
    tasks: tasks.postgres(db),
    board_store:,
    documents: mcp_hub.postgres(db),
    meter: model_meter.claimed(db, _),
    answers: models.postgres(db),
    provider:,
    additional_models: config.additional_models,
    model: config.model,
    model_profile: config.model_profile,
    route: config.route,
    turn_limit_micro: config.turn_limit_micro,
    turn_request_limit: config.turn_request_limit,
    retry: config.retry,
    timer: models.timer(),
    turn_key: config.turn_key,
    clock: identity.clock(now: clock.unix_seconds),
    turn_seconds: config.turn_seconds,
    claim_seconds: config.claim_seconds,
    reports: list.map(config.report_files, reports.name),
    web_ui: config.web_ui,
    sandbox: option.map(config.launcher, fn(launcher) {
      Sandbox(
        url: launcher.url,
        name_of: fn(person_id) { person_id },
        key: identity.sandbox_key(secret: launcher.token, name: _),
        offered: launcher.offered,
      )
    }),
    turn_costs: usage.turn_costs(db, _),
    autonomy: config.autonomy,
    send: option.map(config.send_url, gateway.http),
    mcp: option.map(config.mcp, fn(settings) {
      McpTools(
        catalog: autonomy.catalog(db, config.autonomy),
        keys: mcp_hub.keys(db, settings.vault, mcp_hub.ask_provider),
        gateway: mcp_calls.gateway(
          url: settings.gateway_url <> "/mcp",
          timeout_ms: mcp_timeout_ms,
        ),
        callback: settings.callback,
      )
    }),
    airflow: config.airflow,
    memory_engine: option.map(config.memory, memory_setting.engine(_, db)),
    media: config.media,
    approval_seconds: config.approval_seconds,
    skill_sources: skill_source.sources(config.skill_hosts),
    mattermost: option.map(config.mattermost, fn(settings) {
      Mattermost(mattermost.postgres(db), chat.api(db, settings))
    }),
    whatsapp: chat.webhook(config.mattermost),
    teams: option.then(config.mattermost, teams_bot.intake(db, _)),
    webhooks: config.webhooks,
    event_secret: config.event_secret,
    account:,
    period:,
    model_failed: fn(_, _) { Nil },
  )
}

pub fn model_names(
  first: String,
  others: List(model_setting.Model),
) -> List(String) {
  [first, ..list.map(others, fn(model) { model.model })]
}

fn conversations(db: pog.Connection) -> Conversations {
  let store = rights.postgres(db)
  Conversations(
    open: fn(person, name, new_id) {
      rights.open_session(store, person:, name:, new_id:)
    },
    find: fn(person, name) { rights.find_session(store, person:, name:) },
    owner: fn(session_id) { rights.session_owner(store, session_id:) },
    open_team: fn(person, team, name, new_id) {
      rights.open_team_session(store, person:, team:, name:, new_id:)
    },
    find_team: fn(person, team, name) {
      rights.find_team_session(store, person:, team:, name:)
    },
    right: claimed_meter.session_right(store, _),
    may_use: fn(person, scope) {
      rights.check(store, person:, action: rights.Use, scope:)
    },
    scopes: fn(person) { rights.scopes(store, person:, action: rights.Use) },
    of_person: rights.sessions_of_person(db, _),
    of_all: fn() { rights.sessions_of_all(db) },
    record_change: audit.record_action,
  )
}

/// Writes the configured limit of the budget.
pub fn set_budget(
  db: pog.Connection,
  config: Config,
) -> Result(Nil, usage.Refusal) {
  usage.set_budget(
    usage.postgres(db),
    account:,
    period:,
    limit_micro: config.budget_micro,
  )
}
