with switched as (
  delete from wiki.switch where scope = $1
)
delete from wiki.page where scope = $1;
