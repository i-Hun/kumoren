import cli/command
import gleam/option.{None, Some}

pub fn a_message_is_read_with_its_options_test() -> Nil {
  assert command.parse(["send", "orders", "Which", "are", "late?"])
    == Ok(command.Send(
      command.Place(None, "orders"),
      "Which are late?",
      None,
      None,
      None,
      command.Follow,
      command.Text,
    ))
  assert command.parse([
      "--json", "send", "orders", "--team", "ops", "--no-wait",
      "--idempotency-key", "k", "--", "--help",
    ])
    == Ok(command.Send(
      command.Place(Some("ops"), "orders"),
      "--help",
      None,
      Some("k"),
      None,
      command.NoWait,
      command.Json,
    ))
}

pub fn a_card_is_answered_by_its_id_and_digest_test() -> Nil {
  assert command.parse(["approve", "orders", "a1", "d1"])
    == Ok(command.Decide(
      command.Place(None, "orders"),
      "a1",
      "d1",
      command.Approve,
      command.Text,
    ))
  assert command.parse(["approve", "orders"])
    == Error(command.WrongArguments("approve"))
}

pub fn an_editor_is_served_for_a_team_and_a_model_test() -> Nil {
  assert command.parse(["acp"]) == Ok(command.Acp(None, None))
  assert command.parse(["acp", "--team", "ops", "--model", "m"])
    == Ok(command.Acp(Some("ops"), Some("m")))
  assert command.parse(["acp", "now"]) == Error(command.WrongArguments("acp"))
}

pub fn what_says_nothing_is_refused_test() -> Nil {
  assert command.parse(["dance"]) == Error(command.UnknownCommand("dance"))
  assert command.parse(["send", "a/b", "x"]) == Error(command.WrongName("a/b"))
  assert command.parse(["show", "a", "--team", "x y"])
    == Error(command.WrongName("x y"))
  assert command.parse(["show", "a", "--team"])
    == Error(command.MissingValue("--team"))
  assert command.parse(["show", "a", "--yes"])
    == Error(command.UnknownOption("--yes"))
  assert command.parse([]) == Ok(command.Help)
}

pub fn the_list_takes_a_cursor_test() -> Nil {
  assert command.parse(["list"])
    == Ok(command.Conversations(None, command.Text))
  assert command.parse(["list", "--cursor", "n1", "--json"])
    == Ok(command.Conversations(Some("n1"), command.Json))
  assert command.parse(["list", "--cursor"])
    == Error(command.MissingValue("--cursor"))
}
