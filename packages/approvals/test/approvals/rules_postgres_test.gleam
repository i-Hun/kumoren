//// Who may allow a tool, and the open questions of one approver, on a real
//// PostgreSQL.

import approval_rules.{Rule}
import approvals
import approvals/db
import gleam/list
import gleam/option.{None, Some}

pub fn the_rule_of_a_tool_counts_before_the_one_of_its_server_test() -> Nil {
  let rules = [
    Rule("crm/*", ["ann"]),
    Rule("crm/drop", ["ben"]),
    Rule("send", ["cy"]),
  ]
  assert approval_rules.approvers(rules, "crm/find") == Some(["ann"])
  assert approval_rules.approvers(rules, "crm/drop") == Some(["ben"])
  assert approval_rules.approvers(rules, "send") == Some(["cy"])
  assert approval_rules.approvers(rules, "erp/drop") == None
}

pub fn a_rule_is_written_over_and_removed_test() -> Nil {
  use conn <- db.with_db
  let tool = db.fresh("crm") <> "/drop"
  let written = fn() {
    let assert Ok(rules) = approval_rules.list(conn)
    approval_rules.approvers(rules, tool)
  }
  let assert Ok(Nil) =
    approval_rules.put(conn, tool:, approvers: ["ben", "ann"], person: "root")
  assert written() == Some(["ann", "ben"])
  let assert Ok(Nil) =
    approval_rules.put(conn, tool:, approvers: ["cy"], person: "root")
  assert written() == Some(["cy"])
  assert approval_rules.remove(conn, tool) == Ok(True)
  assert approval_rules.remove(conn, tool) == Ok(False)
  assert written() == None
}

pub fn a_rule_names_a_tool_and_somebody_test() -> Nil {
  use conn <- db.with_db
  let put = fn(tool, approvers) {
    approval_rules.put(conn, tool:, approvers:, person: "root")
  }
  use tool <- list.each(["", "drop", "crm/", "/drop", "*/drop", "crm/dr*p"])
  assert put(tool, ["ann"]) == Error(approval_rules.Invalid("tool"))
  assert put("crm/drop", []) == Error(approval_rules.Invalid("approvers"))
  assert put("crm/drop", ["a b"]) == Error(approval_rules.Invalid("approvers"))
}

pub fn a_person_sees_the_open_questions_that_name_them_test() -> Nil {
  use conn <- db.with_db
  let store = approvals.postgres(conn)
  let #(first, second, other) = #(
    db.fresh("rule"),
    db.fresh("rule"),
    db.fresh("rule"),
  )
  let ann = db.fresh("ann")
  let ask = fn(id, approvers) {
    let assert Ok(approvals.Waiting(digest)) =
      approvals.request(
        store,
        mode: approvals.AlwaysAsk,
        request_id: id,
        turn_id: db.fresh("turn"),
        tool: "crm/drop",
        arguments: "{}",
        approvers:,
        ttl_seconds: 600,
      )
    digest
  }
  let digest = ask(first, [ann, "ben"])
  let _ = ask(second, [ann])
  let _ = ask(other, ["ben"])
  let waiting = fn() {
    let assert Ok(found) = approval_rules.waiting_for(conn, ann)
    list.map(found, fn(one) { one.request_id })
  }
  assert waiting() == [first, second]
  assert approval_rules.asked_of(conn, other) == Ok(["ben"])
  assert approval_rules.asked_of(conn, "none") == Ok([])
  let assert Ok(_) = db.decide(store, first, "ben", digest, approvals.Approve)
  assert waiting() == [second]
  db.expire(conn, second)
  assert waiting() == []
}
