//// The one table of the paths that the hub serves. The router sends a request
//// along it, and `hub/company` checks with it that the callback path of the
//// settings is free.

import gleam/option.{type Option, None, Some}

/// Who serves a path. The method is not looked at here.
pub type Route {
  PublicApi(path: List(String))
  WebUi(path: List(String))
  Bookmark(address: String)
  CompanySignIn
  /// Where the provider of an MCP server sends the browser of a person back.
  ConnectionCallback(server: String)
  Health
  /// What the company directory sends.
  Scim(path: List(String))
  /// Kumonren as an MCP server, for assistants outside it (ADR-0085).
  Mcp
  /// The API that clients of OpenAI speak (ADR-0117). Mist serves it, before
  /// the router.
  OpenAi(path: List(String))
  /// Where another program sends an event to a trigger (ADR-0094).
  Hook(trigger: String)
  /// Where Microsoft sends what people write to the bot of Teams (ADR-0099).
  TeamsActivities
  /// Where WhatsApp posts what was written to the bot (ADR-0098).
  WhatsAppWebhook
  PublicKeys
  SandboxOperation(step: String)
  ClaimTurn
  Turn(id: String, action: String)
}

/// `None` for a path that the hub does not serve.
pub fn find(path: List(String)) -> Option(Route) {
  case path {
    // First, so that no other clause can serve a public route.
    ["api", "v1", ..path] -> Some(PublicApi(path:))
    ["app", ..path] -> Some(WebUi(path:))
    [] -> Some(Bookmark("/app/"))
    ["session", name] -> Some(Bookmark("/app/c/" <> name))
    ["teams"] -> Some(Bookmark("/app/teams"))
    ["teams", team] -> Some(Bookmark("/app/teams/" <> team))
    ["mattermost"] -> Some(Bookmark("/app/mattermost"))
    ["background"] -> Some(Bookmark("/app/background"))
    ["login", "company"] | ["login", "background"] | ["login", "terminal"] ->
      Some(CompanySignIn)
    ["connections", "callback", server] -> Some(ConnectionCallback(server:))
    ["healthz"] -> Some(Health)
    ["scim", "v2", ..path] -> Some(Scim(path:))
    ["mcp"] -> Some(Mcp)
    ["v1", ..path] -> Some(OpenAi(path:))
    ["hooks", trigger] -> Some(Hook(trigger:))
    ["webhooks", "teams"] -> Some(TeamsActivities)
    ["webhooks", "whatsapp"] -> Some(WhatsAppWebhook)
    [".well-known", "jwks.json"] -> Some(PublicKeys)
    ["internal", "v1", "sandbox-operations", step]
      if step == "admit"
      || step == "withdraw"
      || step == "finish"
      || step == "denied"
    -> Some(SandboxOperation(step:))
    ["internal", "v1", "turns", "claim"] -> Some(ClaimTurn)
    ["internal", "v1", "turns", id, action] -> Some(Turn(id:, action:))
    _ -> None
  }
}
