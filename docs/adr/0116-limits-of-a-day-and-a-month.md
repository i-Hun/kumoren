# ADR-0116: Limits of a day and a month

Status: proposed 2026-12-26, together with its code. Needed by [#451](https://github.com/i-Hun/kumonren/issues/451). Changes what [ADR-0105](0105-who-sees-spend.md) says about windows.

## Context
A limit of a person or a team covered everything since the installation began, so an administrator raised it by hand. Each account already has a kept total that a reservation checks.

## Decision
- **Three limits for each person and team:** of each day, of each month, and one that never starts over. Each acts on its own.
- **Days and months are those of UTC.** A request counts in the day and month of its reservation, also when it is settled later.
- **The same kept totals,** one more row for each day and month. The database moves them, as before, so a reservation reads one row for each limit and sums no history.
- **The installation budget does not change:** it never starts over.
- **Cost stays an estimate** from the tokens and the prices set for each route. The web page says so and shows spend by day and by month, for a chosen span.

## Alternatives
- **The period of the budget becomes the month.** A request has one period, so a day and a month could not both act, and every month would need a new budget.
- **Sum the reservations of the window at each request.** No new rows, and the time grows with the history.
- **A week, and windows in the time zone of the company.** Nobody asked, and each adds a choice to every limit.
- **A list of public prices.** The operator already states the price of every route.

## Consequences
- Each account gets a row for each day and month in which it spends.
- Measured on PostgreSQL 18 without `fsync`, 400 reservations with all six limits of a person and a team: median 3.4 ms on an empty history, 3.8 ms after 1,000,000 settled requests.
- Upgrade writes wait while the migration sums the history.
