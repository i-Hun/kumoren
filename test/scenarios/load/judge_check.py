"""The rules of judge.py and the report of proof.py by cases made by hand, each with a broken
one."""

import json
from collections import Counter

import proof
from company import PROFILES, Turn
from judge import (
    ANSWERS,
    BOARDS,
    ERRORS,
    HELD,
    LOOKUPS,
    ONE_TURN,
    OPERATIONS,
    SANDBOXES,
    STOPS,
    Judge,
    budgets,
)
from memory import MEMORY, Memo
from record import PRIVATE, Record
from script import answer_text
from seed import seed_sql
from stack import same
from streams import ENDINGS, STREAMS, compare

MARKER, OTHER = "load-" + "a" * 16, "load-" + "b" * 16
THIRD = "load-" + "c" * 16


def check_judge():
    same(proof.percentile([4, 1, 3, 2], 50), 2, "the median")
    same(proof.percentile(range(1, 101), 99), 99, "p99")
    check_readers()
    check_board()
    turn = {"state": "done"}
    for calls, looked_up, touched, broken in (
            ({MARKER: 1}, {MARKER}, set(), 0), ({}, set(), set(), 1), ({}, set(), {MARKER}, 0),
            ({MARKER: 1}, set(), set(), 1), ({MARKER: 2}, {MARKER}, {MARKER}, 1),
            ({MARKER: 1, OTHER: 1}, {MARKER}, set(), 1)):
        judge = Judge([Turn("personal", "steady", "p", "n", set(), MARKER)], {})
        judge.lookups({MARKER: turn}, touched, calls, looked_up)
        same(len(judge.rules[LOOKUPS]), broken, f"broken for the calls {calls}")
    check_admissions()
    check_memories()
    check_answers()
    check_persisted()
    check_conversations()
    check_held()
    check_open_operations()
    check_skipped()
    check_stops()
    check_old_source()
    for ended, broken in ((1, 0), (2, 1)):
        judge = Judge([], {})
        judge.streams(Counter({"people": 10, "people, ended by the hub": ended}))
        same(len(judge.rules[ENDINGS]), broken, f"broken for {ended} of 10 ended streams")


def check_readers():
    turn = Turn("personal", "steady", "p", "n", {MARKER}, MARKER, state="done", turn_id="t")
    turn.sequence, turn.answer = 1, "first second"
    opened = {"kind": "turn.opened", "facts": {"message_sequence": 1}}
    text = {"kind": "reply.text", "facts": {"request_id": "r", "text_part": 1}, "text": "first "}
    last = {**text, "facts": {"request_id": "r", "text_part": 2}, "text": "second"}
    done = {"kind": "turn.done", "facts": {}}

    def events(*parts):
        return [(str(n), json.dumps({"turn_id": "t", "sequence": n, **part}))
                for n, part in enumerate(parts, 1)]

    good = events(opened, text, last, done)
    for first, other, broken in (
            (good, good, False), (good, good[1:], True), (good[1:], good[1:], True),
            (events(opened, text, done), None, True),
            (events(opened, text, text, last, done), None, True),
            (events(opened, text, {**last, "turn_id": "u"}, done), None, True),
            (events(opened, text, {**last, "facts": text["facts"]}, done), None, True),
            (events(opened, text, last, {"kind": "turn.stopped"}), None, True)):
        record = Record(None)
        compare(record, turn, [first, other or first])
        same(bool(record.wrong[STREAMS]), broken, "the complete answer of the right turn")


def check_board():
    for review in (False, True):
        judge = Judge([Turn("personal", "steady", "p", "n", set(), MARKER)], {})
        judge.boards([{"board_id": "person/p", "title": MARKER, "review_required": review}],
                     {MARKER: {"person": "p", "state": "done"}}, set())
        same(bool(judge.rules[BOARDS]), review, "a personal task needs no review")


def check_admissions():
    """Only a confirmed withdrawal explains a turn without its command."""
    row = {"turn_id": "1", "state": "done", "person": "p", "sandbox_name": "p",
           "open_operations": 0, "sandbox_removed": False}
    for action, withdrawal, at, sandboxes, operations, failed in (
            ("command", "confirmed", 9, 0, 0, 0), ("start", "confirmed", 1, 0, 0, 1),
            ("state", "confirmed", 9, 1, 0, 0), ("command", "pending", 9, 1, 1, 0),
            ("command", "refused with 404", 9, 1, 1, 0)):
        judge = Judge([Turn("personal", "steady", "p", "n", set(), MARKER)], {})
        lost = [{"at": at, "turn_id": "1", "action": action, "withdrawal": withdrawal}]
        without, count = judge.admissions({MARKER: row}, lost, lambda at: at < 5)
        judge.sandboxes({MARKER: row}, set(), {
            "commands": {}, "overlaps": [], "callback_failures": {}}, without)
        same((len(judge.rules[SANDBOXES]), len(judge.rules[OPERATIONS]), count),
             (sandboxes, operations, failed), f"broken for a {action}, {withdrawal}")


def check_memories():
    memo = Memo("memo-" + "c" * 16, "p", 1, "t-1", id="m1", shares=True, copy="m2")
    own = {"record_id": "m1", "person": "p", "team": None, "text": memo.text, "author": "p"}
    copy = {**own, "record_id": "m2", "person": None, "team": "team/t-1"}
    for rows, memory, private in (
            ([own, copy], 0, 0), ([own], 1, 0), ([own, own, copy], 1, 0),
            ([own, {**copy, "team": "team/t-2"}], 0, 1), ([{**own, "person": "q"}, copy], 0, 1),
            ([{**own, "text": memo.text + "!"}, copy], 2, 0)):
        judge = Judge([], {})
        judge.memories(rows, {memo.marker: memo})
        same((len(judge.rules[MEMORY]), len(judge.rules[PRIVATE])), (memory, private),
             f"broken for the records {rows}")


def row(marker, at, state="done", text=None, seen=(), **more):
    """A turn as TURNS gives it, accepted at `at` and ended two seconds later."""
    answer = text if text is not None else answer_text(marker, seen or [marker])
    return {"marker": marker, "turn_id": marker, "state": state, "failure_code": None,
            "claim_number": 1, "stop_asked": state == "stopped", "person": "p", "name": "n",
            "request_key": marker, "team": None, "sequence": 1, "events": 3,
            "accepted_at": at, "claimed_at": at + 0.5,
            "final_at": at + 2, "answer": '{"text": "%s"}' % answer} | more


def judged(rows):
    """The answers of a conversation of these turns, in the order of the markers."""
    conversation = {found["marker"] for found in rows}
    asked = [Turn("personal", "steady", "p", "n", conversation, found["marker"],
                  key=found["marker"], state=found["state"],
                  stop_answered_at=1.0 if found["stop_asked"] else None,
                  turn_id=found["marker"], answer=json.loads(found["answer"])["text"], events=3)
             for found in rows]
    judge = Judge(asked, {})
    judge.turns(rows, None)
    return judge


def check_answers():
    whole = answer_text(MARKER, [MARKER])
    lost = " ".join(f"word{number}" for number in range(2, 60))
    for text, broken in (
            (whole, 0), (whole.replace(lost, ""), 1),
            (whole.replace("word7 ", "word7 word7 "), 1),
            (whole.replace(f"Seen: {MARKER}", f"Seen: {MARKER} {MARKER}"), 1),
            (whole.replace(f"Seen: {MARKER}", "Seen: "), 1)):
        same(bool(judged([row(MARKER, 1, text=text)]).rules[ANSWERS]), bool(broken),
             f"broken for the answer {text[:60]!r}...{text[-30:]!r}")


def check_persisted():
    same(any(judged([row(MARKER, 1)]).rules.values()), False, "one matching history and stream")
    for change, rule in (({"sequence": 2}, ONE_TURN), ({"turn_id": "other"}, ONE_TURN),
                         ({"team": "team/readers"}, PRIVATE), ({"events": 4}, STREAMS)):
        judge = judged([row(MARKER, 1, **change)])
        same(len(judge.rules[rule]), 1, f"stored turn disagrees with the reader: {change}")


def check_conversations():
    """The model of a follow-up gets the earlier questions whose turns were done."""
    both, own = [MARKER, OTHER], [OTHER]
    for first, seen, broken in (
            (row(MARKER, 1), both, 0), (row(MARKER, 1), own, 1),
            # Ended only after the second began: it may be there or not.
            (row(MARKER, 1, final_at=9), both, 0), (row(MARKER, 1, final_at=9), own, 0),
            # The hub gives only the questions of done turns, see list_exchanges.sql.
            (row(MARKER, 1, "stopped"), own, 0), (row(MARKER, 1, "stopped"), both, 1)):
        judge = judged([first, row(OTHER, 5, seen=seen)])
        same(len(judge.rules[ANSWERS]), broken,
             f"broken for {seen} after a {first['state']} turn until {first['final_at']}")
    # A later question of the conversation cannot be known yet.
    same(len(judged([row(MARKER, 1, seen=both), row(OTHER, 5, seen=both)]).rules[ANSWERS]), 1,
         "a later question")
    judge = judged([row(MARKER, 1, seen=[MARKER, THIRD])])
    same(len(judge.rules[PRIVATE]), 1, "a question of another conversation")


def check_held():
    """Only a request that was sent, of a turn that was killed or stopped, may stay."""
    for state, killed, stopped, broken in (
            ("sent", {MARKER}, set(), 0), ("sent", set(), {MARKER}, 0),
            ("sent", set(), set(), 1), ("reserved", {MARKER}, set(), 1),
            ("reserved", set(), {MARKER}, 1)):
        judge = Judge([Turn("personal", "steady", "p", "n", set(), MARKER)], {})
        request = dict.fromkeys(
            ("model_actual", "input_tokens", "output_tokens", "cost_micro"))
        request |= {"request_id": "r", "turn_id": "1", "state": state}
        judge.money([request], {MARKER: {"turn_id": "1", "state": "stopped"}}, killed, stopped,
                    {"arrivals": {}, "repeated": [], "calls": 0})
        same(len(judge.rules[HELD]), broken,
             f"broken for a {state} request, killed {killed}, stopped {stopped}")


def check_open_operations():
    for killed, stopped, broken in (({MARKER}, set(), 0), (set(), {MARKER}, 1)):
        judge = Judge([Turn("personal", "steady", "p", "n", set(), MARKER)], {})
        found = {"state": "stopped", "person": "p", "sandbox_name": "p",
                 "open_operations": 1, "sandbox_removed": False}
        judge.sandboxes({MARKER: found}, killed | stopped,
                        {"commands": {}, "overlaps": [], "callback_failures": {}}, killed=killed)
        same(len(judge.rules[OPERATIONS]), broken,
             f"broken for an open operation, killed {killed}, stopped {stopped}")


def check_skipped():
    for skipped, broken in ((1, 0), (2, 1)):
        judge = Judge([], {})
        judge.skipped(skipped, 100)
        same(len(judge.rules[ERRORS]), broken, f"broken for {skipped} of 100 turns not asked")


def check_stops():
    for states, broken in ((("stopped", "stopped"), 0), (("stopped", "done"), 1)):
        asked = [Turn("personal", "steady", "p", "n", set(), marker)
                 for marker in (MARKER, OTHER)]
        judge = Judge(asked, {})
        judge.stops({turn.marker: {"state": state} for turn, state in zip(asked, states)}, 2)
        same(len(judge.rules[STOPS]), broken, f"broken for {states}, two stops wanted")
    same((PROFILES["short"].stops, PROFILES["company"].stops), (2, 0), "stops wanted")


def check_old_source():
    """A source before the share totals: neither the seed nor the proof names their table."""
    for totals in (True, False):
        same(("fill_share_totals" in seed_sql(PROFILES["short"], totals),
              "usage.share_total" in budgets(totals)), (totals, totals), "the share totals named")
