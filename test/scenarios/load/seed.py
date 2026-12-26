"""The history of the company, as the hub would have left it."""

from company import (
    BUDGET,
    COST,
    ISSUER,
    MODEL,
    REQUESTS_OF_TURN,
    TEAM,
    TURNS_OF_SESSION,
    sessions_of,
)
from script import COMPLETION_TOKENS, PROMPT_TOKENS

# The number of the person who may publish for the company.
ADMINISTRATOR = 1


def seed_sql(profile, totals):
    """`totals`: the source has the table of the share totals."""
    # The source says which totals one request has, so its own function writes them.
    shares = "\nselect usage.fill_share_totals();" if totals else ""
    return f"""
begin;
-- Triggers that move one total a hundred thousand times in one transaction take minutes.
-- The totals are written below as the triggers would leave them.
set local session_replication_role = replica;
insert into people.person (id, issuer, subject, name, confirmed_at)
select md5('person-' || n), '{ISSUER}', 'person-' || n, 'Person ' || n, clock_timestamp()
from generate_series(1, {profile.registered}) n;

insert into rights.scope (scope, created_by)
select 'team/t-' || t, 'installation' from generate_series(1, {profile.teams}) t
union all select 'team/{TEAM}', 'installation';

insert into rights.role_change (scope, person, change, role, changed_by)
select 'team/t-' || ((n - 1) / {profile.team_size} + 1), md5('person-' || n), 1,
  case when n % {profile.team_size} = 1 then 'lead' else 'member' end, 'installation'
from generate_series(1, {profile.teams * profile.team_size}) n
union all select 'team/{TEAM}', 'local', 1, 'lead', 'installation'
union all select 'company', md5('person-{ADMINISTRATOR}'), 1, 'lead', 'installation';

create temp table old_session on commit drop as
select s, md5('old-session-' || s) as session_id, 'old-' || s as name, owner.*,
  now() - interval '1 day' - random() * interval '30 days' as started_at
from generate_series(1, {sessions_of(profile)}) s
cross join lateral (select (s - s / 5 - 1) % {profile.registered} + 1 as n) who
cross join lateral (
  select 'local' as person, 'team/{TEAM}' as account, 'team/{TEAM}' as team where s % 5 = 0
  union all
  select md5('person-' || who.n), 'team/t-' || ((who.n - 1) / {profile.team_size} + 1), null
  where s % 5 <> 0
) owner;

create temp table old_turn on commit drop as
select o.*, k, md5('old-turn-' || o.s || '-' || k) as turn_id,
  started_at + k * interval '10 minutes' as at
from old_session o cross join generate_series(1, {TURNS_OF_SESSION}) k;

create temp table old_request on commit drop as
select t.*, r, turn_id || '/model-' || r as request_id, at + r * interval '3 seconds' as sent
from old_turn t cross join generate_series(1, {REQUESTS_OF_TURN}) r;

insert into rights.session (session_id, person, name, team, created_at)
select session_id, person, name, team, started_at from old_session;
insert into sessions.session (session_id, last_sequence, created_at, sandbox_name)
select session_id, {TURNS_OF_SESSION}, started_at,
  case when team is null then person else ':turn' end from old_session;
insert into sessions.message (session_id, sequence, request_key, body, created_at)
select session_id, k, 'old-' || k, 'An old question ' || k || '.', at from old_turn;
insert into sessions.turn (turn_id, session_id, message_sequence, state, claim_key,
  claim_number, lease_expires_at, sandbox_name, sandbox_removed_at, created_at, finished_at)
select turn_id, session_id, k, 'done', 'old-' || turn_id, 1, at + interval '1 minute',
  case when team is null then person else sessions.turn_sandbox(turn_id) end,
  case when team is not null then at + interval '1 minute' end, at, at + interval '20 seconds'
from old_turn;
insert into sessions.claim_request (claim_key, turn_id)
select 'old-' || turn_id, turn_id from old_turn;
insert into sessions.answer (turn_id, body, private_draft, created_at)
select turn_id, '{{"text":"An old answer."}}', '', at + interval '20 seconds' from old_turn;

-- The hub adds the limit at its start and keeps the counters.
insert into usage.budget (account, period, limit_micro, settled_micro)
select 'local', 'all', {BUDGET}, count(*) * {COST} from old_request;
insert into usage.turn (turn_id) select turn_id from old_turn;
insert into usage.reservation (request_id, turn_id, account, period, route, request_digest,
  price_version, maximum_micro, state, created_at, sent_at)
select request_id, turn_id, 'local', 'all', '{MODEL}', md5(request_id), 'load', 50000,
  'settled', sent, sent from old_request;
insert into usage.share (request_id, account)
select request_id, 'person/' || person from old_request
union all select request_id, account from old_request;
insert into usage.charge (request_id, model_actual, input_tokens, output_tokens, cost_micro,
  created_at)
select request_id, '{MODEL}', {PROMPT_TOKENS}, {COMPLETION_TOKENS}, {COST}, sent
from old_request;{shares}

insert into audit.turn_counter (turn_id, last_sequence, final_sequence)
select turn_id, 3 + 3 * {REQUESTS_OF_TURN}, 3 + 3 * {REQUESTS_OF_TURN} from old_turn;
insert into audit.event (turn_id, sequence, kind, facts, created_at)
select turn_id, 1, 'turn.opened',
  jsonb_build_object('session_id', session_id, 'message_sequence', k), at from old_turn
union all
select turn_id, 2, 'turn.claimed',
  jsonb_build_object('claim_key', 'old-' || turn_id, 'claim_number', 1), at from old_turn
union all
select turn_id, 3 * r + e.step, e.kind, jsonb_build_object('request_id', request_id) || e.facts,
  sent from old_request cross join lateral (values
    (0, 'usage.reserved', jsonb_build_object('route', '{MODEL}', 'maximum_micro', 50000)),
    (1, 'usage.sent', jsonb_build_object('maximum_micro', 50000)),
    (2, 'usage.settled', jsonb_build_object('model_actual', '{MODEL}', 'cost_micro', {COST}))
  ) e (step, kind, facts)
union all
select turn_id, 3 + 3 * {REQUESTS_OF_TURN}, 'turn.done', '{{}}', at + interval '20 seconds'
from old_turn;
commit;
create extension if not exists pg_stat_statements;
analyze;
"""
