"""The rules of correctness: one row in the database for everything that the runner and the
peers saw."""

import json
import math
from collections import Counter, defaultdict

import script
from company import COST, MODEL, TEAM
from memory import MEMO, MEMORY
from record import PRIVATE
from streams import ENDINGS, MOST_ENDED, STREAMS

ONE_TURN = "each accepted message has one turn"
ANSWERS = "each answer is whole and belongs to its question"
FAILED = "no turn failed or was left open"
MOST_SKIPPED = 0.01  # Of the turns that the schedule asked in the steady phase.
STOPS = "a turn that a person stopped is stopped"
ENGINES = "only the killed engine lost its turns"
MONEY = "each request has one charge of the right size"
HELD = "nothing stays reserved"
BUDGET = "the budget is the sum of its requests"
ONCE = "no request reached the model twice"
BOARDS = "one task for each personal turn, on the right board"
SANDBOXES = "each command ran in the sandbox of its turn"
OPERATIONS = "no sandbox operation is open and no team sandbox is left"
ERRORS = "failed requests"
RECOVERY = "engines recover after the burst"
LOOKUPS = "each personal turn called the MCP tool once and its model got the result"
HUB = "the hub stays alive"


TURNS = """
select m.request_key, m.sequence, substring(m.body from 'load-[0-9a-f]{16}') as marker,
  t.turn_id, t.state, journal.events,
  t.failure_code, t.claim_number, t.stop_requested_at is not null as stop_asked,
  t.sandbox_name, sessions.turn_sandbox(t.turn_id) as own_sandbox,
  t.sandbox_removed_at is not null as sandbox_removed, a.body as answer,
  s.person, s.name, s.team, extract(epoch from m.created_at) as accepted_at,
  journal.claimed_at, journal.final_at, operations.open as open_operations, operations.starts
from sessions.message m
left join sessions.turn t on t.session_id = m.session_id and t.message_sequence = m.sequence
left join sessions.answer a on a.turn_id = t.turn_id
left join rights.session s on s.session_id = m.session_id
left join lateral (
  select count(*) as events,
    extract(epoch from min(created_at) filter (where kind = 'turn.claimed')) as claimed_at,
    extract(epoch from max(created_at)
      filter (where kind in ('turn.done', 'turn.failed', 'turn.stopped'))) as final_at
  from audit.event e where e.turn_id = t.turn_id
) journal on true
left join lateral (
  select count(*) filter (where finished_at is null) as open,
    count(*) filter (where action = 'start') as starts
  from sessions.sandbox_operation o where o.turn_id = t.turn_id
) operations on true
where m.body like 'Work on load-%'"""

REQUESTS = """
select r.request_id, r.turn_id, r.state, c.model_actual, c.input_tokens, c.output_tokens,
  c.cost_micro
from usage.reservation r left join usage.charge c on c.request_id = r.request_id
where r.turn_id in (
  select t.turn_id from sessions.turn t join sessions.message m
    on m.session_id = t.session_id and m.sequence = t.message_sequence
  where m.body like 'Work on load-%')"""

def budgets(totals):
    """The one row of the budget. `totals`: the source has the table of the share totals."""
    wrong_shares = SHARES if totals else "0"
    return f"""
select b.settled_micro, b.reserved_micro,
  (select coalesce(sum(cost_micro), 0)::bigint from usage.charge) as charged,
  (select coalesce(sum(maximum_micro), 0)::bigint from usage.reservation
   where state in ('reserved', 'sent')) as held,
  (select count(*) from usage.reservation r where (state = 'settled') is distinct from
    exists (select 1 from usage.charge c where c.request_id = r.request_id)) as unexplained,
  {wrong_shares} as wrong_shares
from usage.budget b where account = 'local' and period = 'all'"""


# A request counts in its period and, where the source has windows, in its day and month.
SHARES = """(select count(*) from usage.share_total total full join (
     select s.account, w.period, sum(case r.state when 'released' then 0
       when 'settled' then c.cost_micro else r.maximum_micro end) as used
     from usage.share s join usage.reservation r on r.request_id = s.request_id
     cross join lateral (
       select r.period
       union all
       select v.period from (values
         ('day/' || to_char(r.created_at at time zone 'UTC', 'YYYY-MM-DD')),
         ('month/' || to_char(r.created_at at time zone 'UTC', 'YYYY-MM'))) v (period)
       where to_regprocedure('usage.window_key(text, text, timestamptz)') is not null
     ) w
     left join usage.charge c on c.request_id = r.request_id group by 1, 2
   ) found using (account, period)
   where total.used_micro is distinct from found.used)"""


MEMORIES = "select record_id, person, team, text, author from memory.record"


class Judge:
    """Compares what was asked with what is there. Every rule keeps its broken cases."""

    def __init__(self, asked, wrong):
        self.asked = {turn.marker: turn for turn in asked}
        self.rules = {rule: [] for rule in (
            ONE_TURN, ANSWERS, FAILED, STOPS, ENGINES, MONEY, HELD, BUDGET, ONCE, BOARDS,
            SANDBOXES, OPERATIONS, LOOKUPS, STREAMS, ENDINGS, MEMORY,
            PRIVATE, ERRORS, RECOVERY, HUB)}
        for rule, texts in wrong.items():
            self.rules.setdefault(rule, []).extend(texts)
        self.apart = defaultdict(list)  # What the kill or a stop explains.

    def broken(self, rule, text):
        self.rules[rule].append(text)

    def turns(self, rows, killed_at):
        """Gives the rows by marker and the markers of turns that the kill or a stop touched."""
        found = defaultdict(list)
        for row in rows:
            found[row["marker"]].append(row)
        for marker in found.keys() - self.asked.keys():
            self.broken(ONE_TURN, f"{marker} was never asked")
        for marker, turn in self.asked.items():
            if len(found[marker]) != 1 and (turn.accepted or found[marker]):
                self.broken(ONE_TURN, f"{marker} is there {len(found[marker])} times")
        single = {marker: row for marker, [row, *_] in
                  ((marker, rows) for marker, rows in found.items() if rows)
                  if marker in self.asked}
        killed, stopped = set(), set()
        for marker, row in single.items():
            turn = self.asked[marker]
            if not row["turn_id"]:
                self.broken(ONE_TURN, f"{marker} has no turn")
                continue
            team = f"team/{TEAM}" if turn.kind == "team" else None
            if (row["person"], row["team"], row["name"], row["request_key"]) != (
                    turn.person, team, turn.name, turn.key):
                self.broken(PRIVATE, f"{marker} is a message of {row['person']} in {row['team']}")
            if (turn.sequence, turn.turn_id) != (row["sequence"], row["turn_id"]):
                self.broken(ONE_TURN, f"{marker}: history and stored turn disagree")
            if turn.events != row["events"]:
                self.broken(STREAMS, f"{marker}: got {turn.events} of {row['events']} events")
            if row["claim_number"] > 1:
                if killed_at and row["claimed_at"] <= killed_at <= (row["final_at"] or math.inf):
                    killed.add(marker)
                    self.apart["turns of the killed engine"].append(
                        f"{marker}: {row['state']} after {row['claim_number']} claims")
                else:
                    self.broken(ENGINES, f"{marker} was claimed {row['claim_number']} times")
            if row["stop_asked"]:
                stopped.add(marker)
            self.state(turn, row)
        self.conversations(single)
        return single, killed, stopped

    def state(self, turn, row):
        marker = turn.marker
        if row["stop_asked"] and row["state"] != "stopped":
            self.broken(STOPS, f"{marker} is {row['state']}")
        elif turn.stop_answered_at and row["state"] != "stopped" and not (
                row["final_at"] and row["final_at"] <= turn.stop_answered_at):
            self.broken(STOPS, f"{marker} is {row['state']}, the stop was lost")
        elif row["state"] not in ("done", "stopped") or (
                row["state"] == "stopped" and not turn.stop_answered_at):
            self.broken(FAILED, f"{marker} is {row['state']} {row['failure_code'] or ''}")
        if turn.state != row["state"]:
            self.broken(ANSWERS, f"{marker} is {row['state']}, its person saw {turn.state}")
        if row["state"] != "done":
            return
        text, seen = answer_of(row)
        if (turn.answer != text or text != script.answer_text(marker, seen)
                or len(set(seen)) != len(seen)
                or not all(map(script.MARKER.fullmatch, seen))):
            self.broken(ANSWERS, f"{marker} has the answer {text[:80]!r}...{text[-80:]!r}")
        if foreign := set(script.MARKER.findall(text)) - turn.earlier:
            self.broken(PRIVATE, f"the model of {marker} was given {', '.join(foreign)}")

    def conversations(self, turns):
        """The model of a turn got the questions of the done turns before it. The hub gives
        no question of a stopped or failed one: list_exchanges.sql of packages/sessions."""
        talks = defaultdict(list)
        for marker, row in turns.items():
            talks[self.asked[marker].person, self.asked[marker].name].append((marker, row))
        for talk in talks.values():
            talk.sort(key=lambda found: found[1]["accepted_at"])
            for number, (marker, row) in enumerate(talk):
                if row["state"] != "done":
                    continue
                done = [found for found in talk[:number] if found[1]["state"] == "done"]
                demanded = {marker} | {
                    earlier for earlier, before in done
                    if before["final_at"] <= row["claimed_at"]}
                allowed = {marker} | {earlier for earlier, _ in done}
                seen = set(answer_of(row)[1])
                if missing := demanded - seen:
                    self.broken(ANSWERS, f"the model of {marker} was not given "
                                         f"{', '.join(sorted(missing))}")
                # What is of another conversation is a matter of privacy, see `state`.
                if extra := (seen & self.asked[marker].earlier) - allowed:
                    self.broken(ANSWERS, f"the model of {marker} was given "
                                         f"{', '.join(sorted(extra))}, not done before it")

    def money(self, rows, turns, killed, stopped, provider):
        touched = killed | stopped
        by_turn = {row["turn_id"]: marker for marker, row in turns.items()}
        settled, unknown = Counter(), Counter()
        right = (MODEL, script.PROMPT_TOKENS, script.COMPLETION_TOKENS, COST)
        for row in rows:
            marker = by_turn.get(row["turn_id"], row["turn_id"])
            charge = tuple(row[name] for name in (
                "model_actual", "input_tokens", "output_tokens", "cost_micro"))
            if row["state"] == "settled":
                settled[marker] += 1
                if charge != right:
                    self.broken(MONEY, f"{row['request_id']} is charged {charge}")
                continue
            if any(charge):
                self.broken(MONEY, f"{row['request_id']} is {row['state']} and charged")
            if row["state"] in ("reserved", "sent"):
                unknown[marker] += 1
                line = f"{row['request_id']} of {marker} is {row['state']}"
                # A request that was never sent has no price to wait for.
                if row["state"] == "sent" and marker in touched:
                    self.apart["requests of unknown price"].append(line)
                else:
                    self.broken(HELD, line)
        arrivals = Counter(provider["arrivals"])
        for marker in arrivals.keys() | settled.keys() | unknown.keys():
            came, paid, open_ = arrivals[marker], settled[marker], unknown[marker]
            if not paid <= came <= paid + open_:
                self.broken(MONEY, f"{marker}: {came} requests reached the model, "
                                   f"{paid} are charged and {open_} unknown")
        for marker, step, count in provider["repeated"]:
            line = f"step {step} of {marker} came {count} times"
            if marker in killed:
                self.apart["requests repeated by another engine"].append(line)
            else:
                self.broken(ONCE, line)
        for marker, row in turns.items():
            wanted = len(script.STEPS[self.asked[marker].kind])
            if row["state"] == "done" and marker not in touched and arrivals[marker] != wanted:
                self.broken(ONCE, f"{marker} asked the model {arrivals[marker]} times")
        return {"charged": settled.total(), "reached the model": provider["calls"]}

    def budget(self, row):
        if (row["settled_micro"], row["reserved_micro"], row["unexplained"],
                row["wrong_shares"]) != (row["charged"], row["held"], 0, 0):
            self.broken(BUDGET, json.dumps(row))

    def boards(self, rows, turns, killed):
        found = defaultdict(list)
        for row in rows:
            found[row["title"]].append(row["board_id"])
            if row["review_required"]:
                self.broken(BOARDS, f"{row['title']} unexpectedly requires review")
        for marker in found.keys() - turns.keys():
            self.broken(BOARDS, f"a task for {marker}, which has no turn")
        for marker, row in turns.items():
            boards = found[marker]
            personal = self.asked[marker].kind == "personal"
            if set(boards) - {f"person/{row['person']}"} or (boards and not personal):
                self.broken(PRIVATE, f"the task of {marker} is on {', '.join(boards)}")
            whole = row["state"] == "done" and personal
            if len(boards) == int(whole) or (not whole and personal and len(boards) == 1):
                continue
            # The engine died between the start of a call and its result: the next one tells
            # the model that nobody knows, and does not repeat it.
            if marker in killed and not boards:
                self.apart["task that the killed engine did not add"].append(marker)
            else:
                self.broken(BOARDS, f"{marker} has {len(boards)} tasks")

    def lookups(self, turns, touched, calls, looked_up):
        """`calls` counts what reached the MCP server, `looked_up` what came back to a model."""
        for marker in calls.keys() - turns.keys():
            self.broken(LOOKUPS, f"a call for {marker}, which has no turn")
        for marker, row in turns.items():
            count = calls.get(marker, 0)
            wanted = row["state"] == "done" and self.asked[marker].kind == "personal"
            if count > 1 or (count and self.asked[marker].kind == "team"):
                self.broken(LOOKUPS, f"{marker} called it {count} times")
            elif wanted and not (count and marker in looked_up):
                line = f"{marker} called it {count} times, " + (
                    "with a result" if marker in looked_up else "without a result")
                # Nobody repeats a call whose engine died before it had the result.
                if marker in touched:
                    self.apart["lookup that the killed engine lost"].append(line)
                else:
                    self.broken(LOOKUPS, line)

    def admissions(self, turns, lost, steady):
        """The lost ones of the launcher. `steady` says whether a moment is in the steady phase.
        Gives the markers of turns whose command could not run because of one, and how many
        lost ones count as failed requests."""
        by_turn = {row["turn_id"]: marker for marker, row in turns.items()}
        without, failed = set(), 0
        for one in lost:
            marker = by_turn.get(one["turn_id"], one["turn_id"])
            line = f"{one['action']} of {marker}"
            if one["withdrawal"] != "confirmed":
                self.broken(OPERATIONS, f"{line}: the withdrawal is {one['withdrawal']}")
                continue
            if one["action"] in ("command", "start"):
                without.add(marker)
            if steady(one["at"]):
                failed += 1
            else:
                self.apart["admissions withdrawn"].append(line)
        return without, failed

    def skipped(self, skipped, asked):
        """Turns that were not asked because everybody was busy: the hub was too slow."""
        if skipped > asked * MOST_SKIPPED:
            self.broken(ERRORS, f"{skipped} of {asked} turns not asked, everybody was busy")

    def stops(self, turns, wanted):
        stopped = sum(row["state"] == "stopped" and self.asked[marker].kind == "personal"
                      for marker, row in turns.items())
        if stopped < wanted:
            self.broken(STOPS, f"{stopped} personal turns were stopped, not {wanted}")

    def streams(self, counts):
        ended, people = counts["people, ended by the hub"], counts["people"]
        if ended > people * MOST_ENDED:
            self.broken(ENDINGS, f"the hub ended {ended} of {people} streams of browsers")

    def memories(self, rows, memos):
        """The records in the database against those that people wrote and shared."""
        found = defaultdict(list)
        for row in rows:
            marker = MEMO.search(row["text"])
            memo = memos.get(marker[0]) if marker else None
            if not memo:
                self.broken(MEMORY, f"nobody wrote {row['text'][:80]!r}")
            elif (row["text"], row["author"]) != (memo.text, memo.author):
                self.broken(MEMORY, f"{memo.marker} is changed: {row}")
            elif row["person"] is None:
                found[memo.marker, "team"].append(row["record_id"])
                if row["team"] != f"team/{memo.team}" or not memo.shares:
                    self.broken(PRIVATE, f"{memo.marker} is in {row['team']}")
            else:
                found[memo.marker, "person"].append(row["record_id"])
                if row["person"] != memo.author:
                    self.broken(PRIVATE, f"{memo.marker} belongs to {row['person']}")
        for memo in memos.values():
            for place, number in (("person", memo.id), ("team", memo.copy)):
                there = found[memo.marker, place]
                # Without an answer of the hub it may be there or not, but not twice.
                if there != [number] and (number or len(there) > 1):
                    self.broken(MEMORY, f"{memo.marker} of a {place} is {there}, not {number}")

    def sandboxes(self, turns, touched, launcher, without=frozenset(), killed=frozenset()):
        """`without` are turns whose command the hub did not admit in time. Only the turns of
        the `killed` engine may keep an operation open."""
        for marker in launcher["commands"].keys() - turns.keys():
            self.broken(SANDBOXES, f"a command of {marker}, which has no turn")
        for marker, row in turns.items():
            team = self.asked[marker].kind == "team"
            own = row["own_sandbox"] if team else row["person"]
            names = launcher["commands"].get(marker, [])
            if set(names) - {own} or row["sandbox_name"] not in (own, None):
                self.broken(SANDBOXES, f"{marker} ran in {names}, not in {own}")
            if marker in without and not names:
                self.apart["turns without their withdrawn command"].append(marker)
            elif row["state"] == "done" and marker not in touched and len(names) != 1:
                self.broken(SANDBOXES, f"{marker} ran {len(names)} commands")
            if row["open_operations"]:
                line = f"{marker} has {row['open_operations']} open operations"
                if marker in killed:
                    self.apart["open sandbox operations"].append(line)
                else:
                    self.broken(OPERATIONS, line)
            if team and not row["sandbox_removed"] and not row["open_operations"]:
                self.broken(OPERATIONS, f"the sandbox of {marker} is not removed")
        for overlap in launcher["overlaps"]:
            self.broken(SANDBOXES, f"two commands at once in {overlap[0]}")
        for kind, count in launcher["callback_failures"].items():
            # A refusal is the right answer to an engine whose turn is stopped or taken over.
            # The lost ones are judged one by one in `admissions`.
            if kind != "admit_refused" or count > len(touched):
                self.broken(OPERATIONS, f"{count} callbacks: {kind}")


def answer_of(row):
    """The stored answer and the markers that it says its model saw."""
    text = json.loads(row["answer"])["text"] if row["answer"] else ""
    return text, text.partition("Seen: ")[2].removesuffix(" End.").split()
