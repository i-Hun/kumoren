delete from wiki.page p
where p.id = any($1::text[])
  and not exists (select 1 from wiki.statement s where s.page_id = p.id)
  and not exists (
    select 1 from wiki.version v where v.page_id = p.id and v.author <> ''
  );
