insert into wiki.switch (scope, enabled, paused) values ($1, false, $2)
on conflict (scope) do update set paused = excluded.paused;
