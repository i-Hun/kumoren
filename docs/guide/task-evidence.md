# Team board

A team lead or administrator adds people to a team under **Teams**. Each team has a board.

1. **New task:** a title, what to do, and who does it: a member or the agent.
2. For the agent choose the mode. **Classic** is one turn. **Goal** works until a check passes: you give the criterion and, if you like, a command, a cycle limit, a budget and a deadline ([ADR-0076](../adr/0076-classic-and-goal-cards.md)).
3. **Waits for** holds a task back until others are done.
4. **Start** it, or **Schedule** it for later.

A task in review waits for a person: **Accept** it, or **Send back** with what to change. At the highest autonomy level, ordinary agent tasks finish without review.

## Review a task with evidence

For a Classic or Goal task that needs human review, select **Require evidence**. Write the acceptance criteria in the body or the goal. In the API, put `[evidence-required]` alone on the first line of the body. This reserves the task for the agent and requires `read` or `reversible` autonomy at assignment. Changing autonomy later does not remove review.

The agent must include at least one separate line like these in its result:

```text
Test result: All 12 export tests passed.
Screenshot: https://files.example.org/export.png
Pull request: https://git.example.org/team/reports/pull/42
```

Use nonblank test output or a single HTTPS link with a domain name and no credentials. Links open only when clicked. Without evidence, even a passed goal is blocked: **Unblock** and **Start** again. Compare the evidence with the criteria before accepting. **Send back** requires a note; the next **Start** on this task gives the agent that note and its previous work.
