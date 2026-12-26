insert into wiki.switch (scope, enabled)
values ($1, $2)
on conflict (scope) do update set enabled = excluded.enabled;
