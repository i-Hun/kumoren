-- A new trigger. An empty text stands for none, and a time of 0 for no time.
insert into triggers.trigger (
  id, person_id, team, name, prompt, conversation, cron, zone, next_at, next_wall,
  check_kind, check_header, salt, script, only_field, only_values, report
)
values (
  $1, $2, nullif($3, ''), $4, $5, nullif($6, ''), nullif($7, ''),
  nullif($8, ''), to_timestamp(nullif($9::bigint, 0)), nullif($10::bigint, 0),
  nullif($11, ''), nullif($12, ''), nullif($13, ''), nullif($14, ''),
  nullif($15, ''), nullif($16::text[], '{}'), $17
)
on conflict (id) do nothing;
