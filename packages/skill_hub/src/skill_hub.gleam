//// Public entry of the skill module. Other packages import only this file.
////
//// A skill is a directory of text files with a `SKILL.md`. The registry keeps
//// its versions and labels; this module decides which text may become one. A
//// text that does not pass the check is neither reviewed nor published, and
//// `read_skill` gives only texts that passed it. A skill is data: nothing here
//// runs any part of it, and it gives no right. An agent that people write is
//// kept the same way, with `AGENT.md` for `SKILL.md`.
////
//// `scopes` are the scopes in which the person may take this step, as in the
//// registry. History and labels of a skill are read and moved through the
//// registry with the record `Record(scope, registry.Skill, name)`.
////
//// A skill belongs to one scope. Its owner can let other scopes use it: they
//// find it and read the version under a label, and see neither drafts nor
//// history. When the owner takes that back, the skill is absent for them again.
////
//// Whoever may use a skill can propose a change to it. The owner compares it
//// with the version it was made from, and takes it as the next draft or
//// declines it. A taken one still has to be reviewed.
////
//// The types are repeated in `skill_hub/domain`, because the slices need them
//// and cannot import this file.

import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option}
import gleam/result
import pog
import registry
import skill_hub/adapters
import skill_hub/agent as agent_text
import skill_hub/change_access/handler as change_access_handler
import skill_hub/change_state/handler as change_state_handler
import skill_hub/check
import skill_hub/choose_agent/postgres as choose_agent_postgres
import skill_hub/decide_proposal/handler as decide_proposal_handler
import skill_hub/domain
import skill_hub/find_skills/handler as find_skills_handler
import skill_hub/import_package/handler as import_package_handler
import skill_hub/inspect/handler as inspect_handler
import skill_hub/list_access/handler as list_access_handler
import skill_hub/list_proposals/handler as list_proposals_handler
import skill_hub/outside
import skill_hub/package
import skill_hub/ports
import skill_hub/propose/handler as propose_handler
import skill_hub/read_proposal/handler as read_proposal_handler
import skill_hub/read_skill/handler as read_skill_handler
import skill_hub/save_draft/handler as save_draft_handler

/// The path is relative to the skill, with `/` between its parts.
pub type File {
  File(path: String, text: String)
}

/// What keeps a text from being a skill. `file` is empty when it is about the
/// whole. `code` is a name in `domain.describe`, `detail` the field or limit.
pub type Finding {
  Finding(file: String, code: String, detail: String)
}

/// One version in any state. Without findings it can be submitted.
pub type Inspection {
  Inspection(sha256: String, files: List(File), findings: List(Finding))
}

/// A published version that passed the check.
pub type Skill {
  Skill(
    name: String,
    description: String,
    version: Int,
    sha256: String,
    files: List(File),
    /// Whether it is an agent.
    agent: Bool,
  )
}

/// A skill in the list, without its files.
pub type Found {
  Found(
    scope: String,
    name: String,
    description: String,
    version: Int,
    sha256: String,
    /// Whether it is an agent.
    agent: Bool,
  )
}

/// What an agent works with: `tools` of the hub by name and `server/tool` or
/// `server/*` of MCP servers, `skills` as `scope/name`, `hosts` that narrow those
/// of its sandbox, and its `instructions`. It has nothing that it does not name.
pub type Agent =
  domain.Agent

/// The tools of the hub that an agent can name.
pub const hub_tools = agent_text.hub_tools

/// `scope`, `name` and `chosen_at` of the agent of a conversation.
pub type ChosenAgent =
  choose_agent_postgres.Chosen

/// One change of the access: `with` which scope, `number`, `grant`,
/// `changed_by`, `changed_at`. Changes for one scope are numbered from 1, and
/// the last one decides. The record only comes out, so nobody else makes one.
pub type AccessChange =
  domain.AccessChange

/// A proposal without its files, for reading like `AccessChange`. `decided` is
/// `None` while it waits, then it says `by` whom and the `result`: `Ok` with
/// the version it became, or `Error` with the answer.
pub type Proposal =
  domain.Proposal

/// What the owner says to a proposal. `answer` goes to the person who proposed
/// it.
pub type Decision {
  /// The files become the draft with this number.
  Take(version: Int)
  Decline(answer: String)
}

/// Why nothing was done. A skill that the person may not see is refused as one
/// that does not exist.
pub type Refusal {
  CheckFailed(findings: List(Finding))
  /// The label shows a version that was published past this module. A defect:
  /// nobody may use it.
  NeverChecked
  /// Somebody changed the access after the person saw it.
  AccessChanged
  /// The id belongs to another proposal.
  ProposalIdReused
  /// Somebody decided about the proposal before.
  AlreadyDecided
  /// The answer of the registry, or one of this module in its words.
  Refused(registry.Refusal)
}

/// Its functions are for this module; other packages only pass it on.
pub type Store =
  ports.Store(registry.Refusal)

/// Skills in the registry of the same database, with sharing and proposals.
pub fn postgres(db: pog.Connection) -> Store {
  adapters.postgres(db)
}

/// Lets agents ask for these images and sizes. Without it they can ask for none.
pub fn offering(store: Store, names: #(List(String), List(String))) -> Store {
  ports.Store(..store, offered: domain.Offered(names.0, names.1))
}

/// Starts the next version or changes the draft, by the rules of
/// `registry.save_draft`. Together the files take up to a megabyte, stored as
/// JSON; more is `Refused(registry.Invalid("body"))`.
pub fn save_draft(
  store: Store,
  scopes scopes: List(String),
  scope scope: String,
  name name: String,
  version version: Int,
  files files: List(File),
  seen seen: Option(String),
  person person: String,
) -> Result(registry.Outcome, Refusal) {
  save_draft_handler.handle(
    store,
    save_draft_handler.Command(
      skill: domain.Key(scopes:, scope:, name:),
      version:,
      files: list.map(files, file_to_domain),
      seen:,
      person:,
    ),
  )
  |> answer(outcome)
}

/// The files of one version and what the check says about them, for its owner.
pub fn inspect(
  store: Store,
  scopes scopes: List(String),
  scope scope: String,
  name name: String,
  version version: Int,
) -> Result(Inspection, Refusal) {
  inspect_handler.handle(
    store,
    inspect_handler.Command(skill: domain.Key(scopes:, scope:, name:), version:),
  )
  |> answer(fn(found) {
    Inspection(
      sha256: found.sha256,
      files: list.map(found.files, file),
      findings: list.map(found.findings, finding),
    )
  })
}

/// What the check of submit and publish finds in files that are not stored.
pub fn findings(name: String, files: List(File)) -> List(Finding) {
  check.unstored(name, list.map(files, file_to_domain)) |> list.map(finding)
}

/// A step of `registry.change_state`. Submit and publish check the text first
/// and give `CheckFailed` with everything they found; the version stays where
/// it was. A version in review that fails can only be rejected.
pub fn change_state(
  store: Store,
  scopes scopes: List(String),
  scope scope: String,
  name name: String,
  version version: Int,
  sha256 sha256: String,
  step step: registry.Step,
  person person: String,
) -> Result(registry.Outcome, Refusal) {
  change_state_handler.handle(
    store,
    change_state_handler.Command(
      skill: domain.Key(scopes:, scope:, name:),
      version:,
      sha256:,
      step: case step {
        registry.Submit -> domain.Submit
        registry.Publish -> domain.Publish
        registry.Reject -> domain.Reject
      },
      person:,
    ),
  )
  |> answer(outcome)
}

/// The skill under a label, for whoever puts it to use: in one of `scopes`, or
/// shared with one of them.
pub fn read_skill(
  store: Store,
  scopes scopes: List(String),
  scope scope: String,
  name name: String,
  label label: String,
) -> Result(Skill, Refusal) {
  read_skill_handler.handle(
    store,
    read_skill_handler.Command(
      skill: domain.Key(scopes:, scope:, name:),
      label:,
    ),
  )
  |> answer(fn(skill) {
    Skill(
      name: skill.card.name,
      description: skill.card.description,
      version: skill.version,
      sha256: skill.sha256,
      files: list.map(skill.files, file),
      agent: skill.card.agent,
    )
  })
}

/// The agent in the files of a version that passed the check; a skill has none.
pub fn agent(files: List(File)) -> Option(Agent) {
  check.agent_of(list.map(files, file_to_domain))
}

/// This agent answers in the conversation from now on. A conversation has one
/// agent for good, so the answer says whether it is this one. The caller checks
/// that the person may use it.
pub fn choose_agent(
  db: pog.Connection,
  conversation conversation: String,
  scope scope: String,
  name name: String,
) -> Result(Bool, registry.Refusal) {
  choose_agent_postgres.choose(db, conversation, scope, name)
}

/// The agent that people chose for each of these conversations that has one,
/// in one query.
pub fn chosen_agents(
  db: pog.Connection,
  conversations: List(String),
) -> Result(Dict(String, ChosenAgent), registry.Refusal) {
  choose_agent_postgres.chosen(db, conversations)
}

/// The skills under a label that the person may use. `words` are looked for in
/// the name and the description, without regard to case; an empty text finds
/// all.
pub fn find_skills(
  store: Store,
  scopes scopes: List(String),
  label label: String,
  words words: String,
) -> Result(List(Found), Refusal) {
  find_skills_handler.handle(
    store,
    find_skills_handler.Command(scopes:, label:, words:),
  )
  |> answer(
    list.map(_, fn(found) {
      let #(domain.Listed(scope:, name:, version:, sha256:), card) = found
      let domain.Card(description:, agent:, ..) = card
      Found(scope:, name:, description:, version:, sha256:, agent:)
    }),
  )
}

/// Whether a scope may use a skill.
pub type Grant =
  domain.Grant

pub const given = domain.Given

pub const not_given = domain.NotGiven

/// Lets the scope `with` use the skill, or takes that back. `seen` is the
/// number of the last change for this scope that the person saw, 0 when there
/// was none: of two people who saw the same, the second gets `AccessChanged`.
pub fn change_access(
  store: Store,
  scopes scopes: List(String),
  scope scope: String,
  name name: String,
  with with: String,
  grant grant: Grant,
  seen seen: Int,
  person person: String,
) -> Result(registry.Outcome, Refusal) {
  change_access_handler.handle(
    store,
    change_access_handler.Command(
      skill: domain.Key(scopes:, scope:, name:),
      with:,
      grant:,
      seen:,
      person:,
    ),
  )
  |> answer(outcome)
}

/// Every change of the access, by scope and number, for the owner.
pub fn list_access(
  store: Store,
  scopes scopes: List(String),
  scope scope: String,
  name name: String,
) -> Result(List(AccessChange), Refusal) {
  list_access_handler.handle(store, domain.Key(scopes:, scope:, name:))
  |> answer(fn(changes) { changes })
}

/// Proposes, for the scope `from` of `scopes`, other files for a skill that the
/// person may use in one of the scopes `using`. `base` is the version that they
/// changed: one that a label shows or has shown. The caller chooses `id`, so a
/// repeat proposes nothing twice. A text that the check refuses gives
/// `CheckFailed`, and equal files `Refused(registry.Invalid("files"))`.
pub fn propose(
  store: Store,
  scopes scopes: List(String),
  using using: List(String),
  from from: String,
  scope scope: String,
  name name: String,
  id id: String,
  base base: Int,
  files files: List(File),
  note note: String,
  person person: String,
) -> Result(registry.Outcome, Refusal) {
  propose_handler.handle(
    store,
    propose_handler.Command(
      skill: domain.Key(scopes:, scope:, name:),
      using:,
      from:,
      id:,
      base:,
      files: list.map(files, file_to_domain),
      note:,
      person:,
    ),
  )
  |> answer(outcome)
}

/// The proposals to the skills of `scopes`, and those that `scopes` sent for a
/// skill that may still be used in one of `using`, the oldest first.
pub fn list_proposals(
  store: Store,
  scopes scopes: List(String),
  using using: List(String),
) -> Result(List(Proposal), Refusal) {
  list_proposals_handler.handle(store, scopes, using)
  |> answer(fn(found) { found })
}

/// One of the same proposals with its files.
pub fn read_proposal(
  store: Store,
  scopes scopes: List(String),
  using using: List(String),
  id id: String,
) -> Result(#(Proposal, List(File)), Refusal) {
  read_proposal_handler.handle(
    store,
    read_proposal_handler.Command(scopes:, using:, id:),
  )
  |> answer(fn(found) { #(found.0, list.map(found.1, file)) })
}

/// The owner decides once. A wrong number or a draft that stands already is
/// refused as in `save_draft`, and the proposal stays open. The base may be
/// older than the version in use: the owner settles that in the draft.
pub fn decide_proposal(
  store: Store,
  scopes scopes: List(String),
  id id: String,
  decision decision: Decision,
  person person: String,
) -> Result(registry.Outcome, Refusal) {
  decide_proposal_handler.handle(
    store,
    ports.NewDecision(scopes:, id:, person:, result: case decision {
      Take(version:) -> Ok(version)
      Decline(answer:) -> Error(domain.Declined(answer:))
    }),
  )
  |> answer(outcome)
}

/// One file of an outside package, made by `file_entry` or `link_entry`.
pub type Entry =
  outside.Entry

/// The `skills` to draft, what is `left_out` with a reason, and the remote MCP
/// `servers` that the package names.
pub type Package =
  outside.Package

/// Where a package came from, made by `git_source` or `archive_source`.
pub type Source =
  outside.Source

/// One stored import: `scope`, `source`, the drafts it made as `skills`,
/// `left_out`, `servers`, `imported_by` and `imported_at`.
pub type Imported =
  outside.Imported

/// Why nothing of a package is imported. `code` is "path_escape", "same_path",
/// "too_many_skills", "unreadable_path" or "nothing_to_import".
pub type PackageRefusal {
  PackageRefusal(code: String, path: String, left_out: List(LeftOut))
}

/// A file of a package that was not imported: its `path` and the `reason`.
pub type LeftOut =
  outside.LeftOut

/// "git" or "archive".
pub fn source_kind(source: Source) -> String {
  case source.kind {
    outside.Git -> "git"
    outside.Archive -> "archive"
  }
}

/// The same entry without its first directory; an entry at the top has none.
pub fn below_top(entry: Entry) -> Option(Entry) {
  outside.below_top(entry)
}

pub fn file_entry(path: String, bytes: BitArray) -> Entry {
  outside.Entry(path, outside.Regular(bytes))
}

/// A link or anything else that is not a file. It is never followed.
pub fn link_entry(path: String) -> Entry {
  outside.Entry(path, outside.Link)
}

pub fn git_source(
  url url: String,
  commit commit: String,
  path path: String,
  sha256 sha256: String,
) -> Source {
  outside.Source(kind: outside.Git, url:, commit:, path:, sha256:)
}

pub fn archive_source(path path: String, sha256 sha256: String) -> Source {
  outside.Source(kind: outside.Archive, url: "", commit: "", path:, sha256:)
}

/// Reads the files of a package, in the directory `under` or all of them. Pure:
/// nothing of the package is run and nothing is stored.
pub fn read_package(
  entries: List(Entry),
  under under: String,
) -> Result(Package, PackageRefusal) {
  package.read(entries, under:)
  |> result.map_error(fn(refusal) {
    case refusal {
      outside.Escape(path:) -> PackageRefusal("path_escape", path, [])
      outside.UnreadablePath -> PackageRefusal("unreadable_path", "", [])
      outside.SameFile(path:) -> PackageRefusal("same_path", path, [])
      outside.TooManySkills(_) -> PackageRefusal("too_many_skills", "", [])
      outside.NothingToImport(left_out:) ->
        PackageRefusal("nothing_to_import", "", left_out)
    }
  })
}

/// Makes a draft of each skill of the package, and keeps with each version
/// where it came from, in one transaction. A skill with a draft already is left
/// out. A draft is checked and reviewed like any other; nothing is put in use.
/// The caller chooses `id` and checks that the person writes the scope.
pub fn import_package(
  store: Store,
  id id: String,
  scope scope: String,
  source source: Source,
  package package: Package,
  person person: String,
) -> Result(Imported, Refusal) {
  import_package_handler.handle(
    store,
    ports.NewImport(id:, scope:, source:, package:, person:),
  )
  |> answer(fn(imported) { imported })
}

/// The newest imports of these scopes.
pub fn list_imports(
  store: Store,
  scopes scopes: List(String),
) -> Result(List(Imported), Refusal) {
  store.list_imports(scopes)
  |> result.map_error(Refused)
}

/// Where a version came from and the digest of the text as imported, `None`
/// for a version that people wrote. The caller checks that the person writes
/// the scope.
pub fn origin(
  store: Store,
  scope scope: String,
  name name: String,
  version version: Int,
) -> Result(Option(#(Source, String)), Refusal) {
  store.origin(domain.Key(scopes: [scope], scope:, name:), version)
  |> result.map_error(Refused)
}

fn file_to_domain(file: File) -> domain.File {
  domain.File(path: file.path, text: file.text)
}

fn file(file: domain.File) -> File {
  File(path: file.path, text: file.text)
}

fn finding(finding: domain.Finding) -> Finding {
  let #(code, detail) = domain.describe(finding.problem)
  Finding(file: finding.file, code:, detail:)
}

fn outcome(outcome: domain.Outcome) -> registry.Outcome {
  case outcome {
    domain.Done -> registry.Done
    domain.Repeated -> registry.Repeated
  }
}

fn answer(
  result: Result(a, domain.Refusal(registry.Refusal)),
  convert: fn(a) -> b,
) -> Result(b, Refusal) {
  case result {
    Ok(value) -> Ok(convert(value))
    Error(domain.CheckFailed(findings:)) ->
      Error(CheckFailed(list.map(findings, finding)))
    Error(domain.Invalid(field:)) -> Error(Refused(registry.Invalid(field:)))
    Error(domain.NotFound) -> Error(Refused(registry.NotFound))
    Error(domain.ProposalIdReused) -> Error(ProposalIdReused)
    Error(domain.AlreadyDecided) -> Error(AlreadyDecided)
    Error(domain.AccessChanged) -> Error(AccessChanged)
    Error(domain.TextChanged) -> Error(Refused(registry.TextChanged))
    Error(domain.NeverChecked) -> Error(NeverChecked)
    Error(domain.Refused(refusal)) -> Error(Refused(refusal))
  }
}
