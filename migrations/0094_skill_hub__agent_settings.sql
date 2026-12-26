-- Owner: packages/skill_hub. Between turns a person can replace or clear the choice.
drop trigger chosen_agent_is_append_only on skill_hub.chosen_agent;
create trigger chosen_agent_no_truncate before truncate on skill_hub.chosen_agent
for each statement execute function skill_hub.refuse_change();
