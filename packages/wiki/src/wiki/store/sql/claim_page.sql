-- A first writer can lose on either the page id or the subject key.
insert into wiki.page (id, scope, kind, agent, subject_digest, title, version, deleted)
values ($1, $2, $3, $4, $5, $6, 0, false)
on conflict do nothing
returning id, title, version, deleted;
