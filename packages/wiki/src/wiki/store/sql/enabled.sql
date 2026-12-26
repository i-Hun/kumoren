select scope from wiki.switch where enabled and scope = any($1::text[]);
