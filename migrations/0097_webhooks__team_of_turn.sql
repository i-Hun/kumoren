-- Owner: packages/webhooks. Applied migrations are never edited; add a new file.

-- A person hears of their own conversations too. Such a notice about a turn
-- names the team, when the conversation is with the agent of one.
alter table webhooks.notice
  drop constraint notice_names_its_subject,
  add constraint notice_names_its_subject check (
    case when state in ('task_done', 'task_review', 'task_blocked')
      then num_nonnulls(team, task_id, revision) = 3
        and num_nonnulls(turn_id, conversation) = 0
      else num_nonnulls(turn_id, conversation) = 2
        and num_nonnulls(task_id, revision) = 0
    end
  );
