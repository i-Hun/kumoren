-- Take both locks before counting, so a waiter sees the preceding commit.
select 1 as locked
from pg_advisory_xact_lock(hashtextextended('triggers.wake.person/' || $1::text, 0)) as person,
     pg_advisory_xact_lock(hashtextextended('triggers.wake.session/' || $2::text, 0)) as session;
