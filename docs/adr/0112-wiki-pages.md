# ADR-0112: A wiki of pages over the memory records

Status: proposed 2026-12-26, together with its code. Builds on [ADR-0020](0020-memory-layer.md), [ADR-0024](0024-private-team-agent-state-single-steward.md), [ADR-0059](0059-agent-is-one-text-file.md), [ADR-0065](0065-keys-for-programs.md) and [ADR-0103](0103-deletion-and-retention.md).

## Context
Memory holds short facts that an agent finds when it searches. A person who wants to know what is true about a project or a colleague, and why, needs them put together, with their sources, where they can correct it.

## Decision
1. **A page is about one project or one person.** It is a list of statements, and every statement names its source. Memory stays the store of facts; a page only says what was drawn from them. `packages/wiki` owns the tables.
2. **A personal wiki** has pages about projects and people, and only its person sees them. **A team wiki** has pages about projects alone, and those who work in the team see them. No role opens the wiki of somebody else, not the lead of a team and not an administrator.
3. **The wiki of an agent is a section of a personal wiki**, not a third store: a page may name a written agent. Its person sees every section; in a turn an agent gets the pages of every agent and its own section.
4. **Every change is a version**, and a page says when it was last confirmed. Content that the page has already only confirms it.
5. **What a person wrote stays.** A statement that they added or changed is theirs, and no automatic writer replaces it. A source whose statement they changed or removed gives that page nothing again. A page that they deleted is not made again by itself.
6. **Three switches, all off at first**: the installation (an administrator), a team (its lead) and a person. A page is there only with the installation switch and the one of its wiki on. Pages stay while a wiki is off.
7. **Rights.** Members of a team read and write its pages; its lead deletes them. An agent searches and reads (`wiki_search`, `wiki_read`) with the rights of the person who asks, checked at each call; the agent of a team conversation gets the pages of that team alone. A program with a key of a person gets no wiki, as it gets no memory. No tool writes a page.
8. **Erasing a person** deletes their wiki, their name as an author and the statements whose source is their own words.

## Alternatives
- **Only memory records.** They have no history, no source for each claim and nothing that a person can read as a whole.
- **Markdown text for each page.** An automatic writer could not tell what a person wrote from what it wrote itself.
- **A store of its own for each agent.** The person would have to look in many places, and a move of a fact between them would be a copy.
- **Switches in the settings of the hub.** A team or a person could not change theirs.

## Consequences
- With both switches on, the hub collects personal pages automatically. Pausing collection does not hide pages. Team pages remain manual.
- A supervised reader takes new private human messages and personal records written by the person. File labels, tool and agent output, imports, programs and scheduled messages carry no authority. The hub screens for secrets and instructions before queuing or sending text. Personal facts such as salary and one-to-ones are not excluded.
- A paid model without tools selects exact excerpts and names, not prose, dates or citations. The hub supplies the source and date. A newer value for the same attribute marks earlier evidence superseded without changing the original. A replay needs only offsets, labels and counts.
- A pass advances one memory cursor and leases at most one input. Recovery uses the same payment key. Publication rechecks the lease, switches and memory revision. Deleting a conversation or record removes dependent evidence across versions and pending work in the deletion transaction. An answer still in flight cannot restore it.
- Last-run links come from current personal pages that still cite that input, not a separate copy of titles or quotes. Change and token counts describe the run even when a page is gone.
- A search looks for every word in titles and statements, without ranking. A large team wiki will need an index.
