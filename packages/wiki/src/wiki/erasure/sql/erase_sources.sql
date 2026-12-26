-- Takes every statement of these sources out of every version. A page that no
-- person wrote and that has nothing left goes whole.
with gone as (
  delete from wiki.statement where source = any($1::text[]) returning page_id
)
select distinct page_id from gone;
