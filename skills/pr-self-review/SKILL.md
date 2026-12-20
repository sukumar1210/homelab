---
name: pr-self-review
description: Best-practices self-review of your own change before it's pushed or a PR is opened, over the whole branch from a fresh diff. Checks layering (no business logic in DAOs, no DB calls in domain objects, filtering pushed into the query), that new code can't become a new point of failure for existing flows, that existing codebase practices are followed (including comments: no ticket references, no AI-bloated comments), that nothing duplicates existing code, open-closed and consistent new abstractions, self-documenting code, frontend rules (lazily loads app_frontend_instructions.md / adbtable_instructions.md), and that tests are end-to-end service-level tests per test_instructions.md. Adds failure-mode checks picked by change type: crash-and-rerun safety for multi-step/async flows, third-party API contracts (limits, rate limits, error shapes, dormant code reached for the first time), every entry point into a new variant path, and completeness (follow-up syncs, traceable logs, validation surfaced before submit). Always scores the change's own code out of 10 for complexity, readability and abstraction, from counted evidence (single-use helpers, lambdas, hops to follow a flow, nesting, vague names), and turns every score outside its aim into fix rows. Takes a level: `default` (the review above) or `high`, which also runs a developer/intern walkthrough loop: an Opus developer explains the change with pr-walkthrough, a Sonnet intern who doesn't know it is a review asks about whatever it can't understand without inferring, and every question becomes evidence for a simplification check. Use when the user says "self-review", "pr self-review", "review my changes", "best practices check", "check my diff before I push", "high self-review", "intern review", or invokes /pr-self-review (with or without `high`). For reviewing someone else's PR flow by flow, use code-review-skill instead.
---

## Trigger

The user asks for a self-review, a best-practices check, or a pre-push review of their own work: "self-review", "pr self-review", "/pr-self-review", "review my changes", "check this before I push", "is this following our practices".

Announce "Using pr-self-review (<level>)" and start.

### Level

Read the level from the arguments: a token `default` or `high`, anywhere among them (`high 1234` and `1234 high` both work). Everything else is scope for Step 1. No level token means `default`.

- **default**: Steps 1–5 as written.
- **high**: everything `default` does, plus the intern loop (Step 3b) and check 14. Use it before a large or unfamiliar change goes up, when "a reviewer has to ask" is the cost you want to measure.

## Ground rules

- **Read-only until the user says fix.** No edits, no git writes. Git is read-only throughout: never add, commit, stash, checkout or push.
- **Review the fresh diff, never memory.** Run the Step 1 command every time, including right after writing the code yourself, and name it in the report. A review of what you remember editing misses what you didn't.
- **Verify on disk, never from memory.** Every finding cites a `path:line` taken from a fresh `grep -n` or read of the current file. Line numbers move as you edit.
- **Prove a precedent before citing it.** If a finding or a "this is fine" rests on "the codebase already does X", run `git blame` on the cited line and confirm it pre-dates this change. A line this same change added is not precedent.
- **A finding needs evidence.** State the input or state that breaks, and what happens. If you can't show it, mark it as a question, not an issue.

## Step 1: Scope the change

Review what the reviewer will see: the whole branch, not just the latest batch.

1. **Default: the whole branch** against its base, `git diff $(git merge-base origin/app_release HEAD) HEAD`, plus `git diff HEAD` and `git status --short` for uncommitted work and new untracked files (read those in full). Use this before asking for review, after new commits, and after a rebase. For a stacked branch, use the branch below it as the base.
2. **A PR number or URL:** `gh pr diff <N>`. If `gh` fails with a TLS certificate error, that's the sandbox proxy; retry the same read-only call with `dangerouslyDisableSandbox: true`.
3. **Only a batch of fixes** (`git diff HEAD`) when the user explicitly asks for that. The report then says the rest of the branch wasn't reviewed.

Classify every changed file:
- **backend**: `src/adbrew_core/**`, `src/rest/**` (DAOs in `db/daos/`, controllers in `controllers/`, services in `services/`, task processors in `task_processors/`, REST views in `src/rest/adbrew/views_all/`)
- **frontend**: `src/app/src/**`
- **tests**: `src/adbrew_core/tests/**`
- **scripts**: `src/adbrew_core/scripts/**`

Read each changed function in full, not just the hunk. Also read code the change reaches for the first time: an existing function, client method or branch that had no caller before and now does. Review it as new code; its defaults and edge cases were never exercised.

## Step 2: Load only the docs the change needs

Load these lazily. Read a doc only if its trigger is in the diff, and say in the output which ones you loaded.

| Trigger in the diff | Read |
|---|---|
| any file under `src/app/src/` | `.github/app_frontend_instructions.md` |
| `AdbTable`, a table component, column definitions, or `tableColumns` | `.github/adbtable_instructions.md` |
| any file under `src/adbrew_core/tests/` | `.github/test_instructions.md` |

Then pick the extra checks the change needs. Say in the report which change types you found and which of checks 9–12 ran.

| The change has | Run |
|---|---|
| a multi-step or async flow: chained or queued tasks, a step that schedules the next one, retries | check 9 |
| calls to a third-party API: a new endpoint, a new client method, or existing client code now reached | check 10 |
| a new variant beside an existing path: another platform, account type, plan or flag | check 11 |
| writes that other features read later (synced copies, snapshots, caches), a new multi-step flow, or validation a user can trip | check 12 |

## Step 3: Run the checks

Run every check. Each one is either a pass, an issue (with evidence), or N/A (with the reason).

### 1. Right layer

- **DAOs** (`db/daos/*`, `db/accessor.py`) do generic data access only. Queries are built with the existing builders (`mongo_dao.JSONExpressionBuilder`, `AggregationPipelineBuilder`, `Q`), not hand-assembled dicts. Flag any business rule, threshold, validation, view or formatting logic, or feature decision inside a DAO.
- **Controllers / services / task processors** hold the complete domain logic. Flag a controller or REST view that builds Mongo queries itself or calls `db.<collection>` directly.
- **Domain objects stay out of the DB.** A model or value class, including its classmethods and properties, doesn't call the accessor or a DAO. The service or util that uses it fetches the data and passes it in. Check every changed file, not only the DAOs.
- **Filtering happens in the database.** Flag fetch-everything-then-filter-in-Python, and flag request payloads passed straight through as a query or filter. The caller should pass explicit parameters that the DAO turns into a query.
- **Projections**: if a query reads a few fields, it should project them, unless the change deliberately excludes rather than includes. In that case, check that every field the code reads can't end up excluded.

### 2. No new point of failure

The change must not make an existing flow fail where it didn't before. For every changed or added function:

- **Grep every caller** (`grep -rn "<name>(" src/`) and confirm each still works: signature compatible, new parameters have defaults, return shape unchanged.
- **Malformed input must not escape into shared paths.** Walk config docs, payload fields and DB values through the new code with: missing, `None`, empty, wrong type (number instead of list, string instead of list), and `NaN` or `Infinity` (both valid in the Mongo shell). Anything that raises on a path every account or request takes is an issue. Validate before use, and parse feature config only after the gate says the feature applies.
- **Gate new behaviour.** A new code path on a hot shared flow should sit behind a config or flag that defaults to off, and off should mean the old behaviour exactly.
- **Prefer loud failures to silent wrong values.** Flag code that turns bad data into plausible numbers, such as fillers that default a missing metric to `0`, `errors='coerce'`, bare `except: pass`, or a default that masks a missing field. This matters most where the value drives an action, like a bid, a budget or a state change.
- **No hidden shared state.** Flag in-place mutation of inputs a caller may reuse (lists or dicts passed in), module-level mutable caches without expiry, and singletons built at import time with side effects.
- **External calls**: timeouts set, retries bounded, and failure handled so it can't stall or crash the caller's flow.

### 3. Existing practices followed

Read two or three sibling files in the same module before judging. Then check that the change matches what's already there:
- naming and module placement
- the canonical Mongo handle `from adbrew_core.settings import db`
- config read through `accessor.get_config_val`
- logging style, error handling, and comment density
- the same factory or handler registry the module already uses, rather than a parallel mechanism

Comments the change adds or edits (code and tests):
- **No ticket or PR references.** No `TIC-1234`, `#4854`, Jira/GitHub links or "see the ticket" in a comment. The ticket goes in the commit and the PR; the comment says why the code is the way it is, in a way that stays true after the ticket is closed.
- **No AI-bloated comments.** Flag comments that restate the code, multi-line essays above a one-liner, `NOTE:`/`IMPORTANT:` banners, change narration ("previously…", "now we…", "this fix…"), defensive justification aimed at a reviewer, and hedging. A comment earns its place by saying something the code can't: a non-obvious why, a constraint, a trap. Match the sibling files' comment density; when in doubt, cut.

Also check repo rules:
- Backend tests use `unittest`, not pytest.
- Ad hoc or dev-only files (harnesses, runbooks, drafts) live in `bin_tmp/<feature>_testing/`, never under `src/`.
- Don't modify `aws_constants.py`.
- **No new top-level imports in `src/adbrew_core/cel/app.py`.** Every worker loads this module at startup, so a module-level import adds load time and circular-import risk to every task. Import inside the function that uses the name. Flag any `+import` / `+from … import` at module level in that file's diff (`git diff <base> -- src/adbrew_core/cel/app.py | grep -nE '^\+(from|import) '`). An existing import line that only drops names is fine.

### 4. Frontend rules (only if frontend files changed)

Check against `.github/app_frontend_instructions.md`:
- mandatory `src/app/src/ui/` components (never a hand-rolled button, input, select, modal, toggle, radio or tab)
- the `tw-` class ordering
- colours only from `tailwind.config.js`
- service-layer API calls
- icons from `adb-icons`
- curly braces, semicolons, and blank lines around blocks
- `function` declarations
- `useCallback` / `useMemo` only with a reason

For tables, check against `.github/adbtable_instructions.md`: every column has `header` / `id` / `accessorKey` with unique ids, columns defined outside JSX, the mandatory `AdbTable` props, `displayValueFormatter` over `cell`, and `addTotalRows` dispatched when paginated. Run its quick checklist.

### 5. Tests are end-to-end service-level tests

Check against `.github/test_instructions.md`.

- **Drive the real entry point.** That means the celery task (for example `process_automation_task(run_id=...)`), the task processor, or the controller/view. Mock only at the boundaries: mongomock for the db, with every module's `db` patched, and HTTP-level mocks from `side_effects.py` / `mock_services/` via `requests.Session.request`.
- **Assert outcomes**: the payloads sent to external APIs, and the final DB state. Asserting on internals or mocks of the code under test doesn't count.
- **No unit tests of helpers, constants, config shapes or factories.** If logic can only be reached at unit level, say so and ask rather than writing a unit test. Don't add tests for one-off scripts in `src/adbrew_core/scripts/`; those are verified through a dev runbook.
- **Follow the canonical pattern**: module-level `db = mongomock.MongoClient().db`, `*_to_insert` fields with `insert_db_records()`, `TestHelpers.add_obj_id`, `tearDown` dropping all collections, mock-data factories instead of hardcoded data, positive and negative cases, and the class registered in `tests/runner.py`.
- **Each scenario is independent.** If the flow writes state (applies bids, saves runs), re-seed per scenario rather than running twice on the same data. Never pass one mutable input to two runs.
- **The data can fail.** Config is production-shaped with every formula term live (no `percentage: 0` just to isolate the change). Each scenario runs at data levels where each branch of a `max`/`min`/tier decides. Rows are seeded per day rather than coming from a DAO patched with `return_value`, which answers every date range the same. Keys are seeded the way production stores them. Flag any test whose data can't tell the fixed code from the broken code.
- **The promise is asserted.** Every output row, plus the invariant the change promises (e.g. a split month bills the same as an unsplit one).
- **It fails without the fix.** Run the new tests against the base branch, or ask for that run. A test that passes there isn't testing the change.
- **New cases go into the existing module and class** for that entry point. A new file or class needs a reason.
- **A known gap in the change's own promise is an issue, not a follow-up.** If the PR lists something under "Not covered" that breaks what the change claims (e.g. a percentage fee still stacking across split lines), report it as an issue.
- If the change adds behaviour and has no test, that's an issue. Name the e2e test that should cover it.

### 6. No duplication

For every new function, helper, constant, query or component, search for an existing one before accepting it:

- **backend**: `src/adbrew_core/utils/util.py`, `db/daos/dao_utils.py`, `pandas_commons.py`, `db/accessor.py`, and the DAO for the same collection
- **frontend**: `src/app/src/ui/`, `src/app/src/service.js`, `src/app/src/services/`, and `src/app/src/utils/commonTailwindClasses.js`

Grep by likely names and by the core expression (the same query filter, the same formula). Something that exists already should be reused, or extended if it nearly fits.

### 7. Open-closed, and leaving touched code better

- **New behaviour extends rather than edits.** Use a new method or class, a new entry in an existing factory or handler map, a config-driven switch, or a new optional parameter with a default. Flag a change that alters what an existing function does for callers who didn't ask for it.
- **New abstractions are consistent.** Sibling implementations are built the same way, from the same inputs. A factory doesn't hide a DB lookup its caller can't see. Behaviour that differs per implementation (validation, limits, steps) lives on the implementation, not in an `if`/`else` at the call site.
- **Encapsulation holds.** No reaching into another class's private fields (`obj._x`): add a property. No branch for an input shape no caller sends.
- **Leave touched code better.** In code the change already touches, prefer the version that improves it: a clearer name, a removed dead branch, a missing validation.
- **Keep the diff minimal.** Improvements outside the touched code don't go into this diff. List them as follow-ups instead.

### 8. Self-documenting code

The code should explain itself without comments saying what it does, in source and tests alike.
- **Names state intent.** Variables, functions and tests say what the value is or what behaviour is checked (`account_fee`, `days_with_data`, `test_exemption_split_bills_the_same_as_an_unsplit_month`), not `x`, `tmp`, `data2` or `test_case_3`.
- **Rules get names.** A magic number or non-obvious expression becomes a named constant, variable or helper, so the reason lives in the code (`FULL_MONTH_FEE`; `delta=3 * MAX_ROUNDING_PER_LINE`, not `delta=0.015`; dates instead of `CYCLE_DAYS[10:20]`).
- **One idea per expression.** A long inline computation a reader has to decode gets split into named steps.
- **A comment explaining *what* a line does is a finding.** Rename or extract instead. Comments stay for *why* (check 3).

### 9. Safe to crash and rerun (multi-step or async flows)

Walk each step that writes, externally or to the DB, and ask: if the process dies right after this line, what does the rerun do?
- **A rerun neither repeats nor strands.** It doesn't repeat an external write that already happened, and an early "nothing left to do" return still finishes the follow-up work and the hand-off to the next step that the dead run never reached.
- **Persist after each external write,** before the next external call. Two external calls sharing one save means a failure in the second repeats the first on retry.
- **Duplicates read as done.** Know what the external API returns when asked to create something that already exists, and check the response handling treats it as created, not failed.
- **Comments that promise retry safety match the code.**

### 10. Third-party API contract

- **Every limit is sourced.** Each batch size, min/max, length or allowed value the code relies on is checked against the provider's doc page for that exact API. Sibling products often share endpoint paths with different limits. Quote the page. If the docs don't state the limit, say so and use the conservative value.
- **Rate limits are understood:** the window, whether they count requests or items changed, and what the code does on a 429. A short retry doesn't outlast an hourly limit.
- **Hardcoded business defaults are confirmed.** Payload defaults such as statuses, budget or pacing types and end dates get a product owner's OK, especially in code reached for the first time.
- **Error shapes match parsing.** The response handling expects the shape the API actually returns for errors (string vs list vs object).

### 11. Every path into a new variant

- **List every entry point** that can reach the changed flow: API endpoints, retry or admin actions, schedulers, webhooks and UI actions. Each one handles the new variant or rejects it on the backend. Hiding a button in the UI is not a guard.
- **Old-variant-only behaviour** (steps, side tasks, retries) can't be reached from the new variant.

### 12. Complete and observable

- **Every write gets its follow-up.** Each kind of entity the change writes gets the sync, snapshot, cache refresh or association the rest of the system expects, including less common kinds stored under a different type (child, negative or inactive variants).
- **One run is traceable.** Each step of a multi-step flow logs the ids needed to follow one run end to end: the run or job id, the step and the account.
- **Users learn before submitting.** Validation a user can trip is shown or blocked in the UI before submit where possible; the backend check stays as the final gate. Learning about a problem only after clicking submit is a finding.

### 13. Scores: complexity, readability, abstraction (always run)

Score the change's own code, the lines it adds or rewrites, on three 0–10 scales. Each score needs counted evidence and the top three things that move it. A score without evidence is a guess; don't give one.

**Measure first.** Use counts from the diff, not impressions:
- **Helpers added:** new functions and methods, how many are called from exactly one place, and how many are one to three lines.
- **Indirection:** lambdas and callbacks passed into helpers, work/recipe tables, classes with one method, and wrappers that only forward their arguments.
- **Hops to follow one flow:** pick the main entry point and count the jumps (calls into other functions or files) a reader makes before they've seen everything that happens in one run.
- **Shape:** the longest function, the deepest nesting, and the most parameters on one function.
- **Names:** single letters or abbreviations, generic verbs and nouns (`_set`, `_poll`, `_handle`, `data`, `rows`), and booleans not phrased as questions (check 8).

| Score | 0 | 5 | 10 | Aim |
|---|---|---|---|---|
| **Complexity** (higher is worse) | straight-line code, one obvious path | a few branches and states, each easy to name | many interacting states, flags and paths; hard to say what a run does | ≤ 4 |
| **Readability** (higher is better) | names hide intent, long or deeply nested, must jump around to follow | readable with some effort and a few jumps | reads top to bottom; names say what each thing does | ≥ 8 |
| **Abstraction** (higher is more layers) | everything inline, copy-pasted logic, no shared helpers | helpers only where code is shared or a step has a clear name | many small or single-use helpers, lambdas, tables and wrappers; logic spread thin | 3–6 |

How the three relate:
- **Abstraction past 6** usually pulls readability down. Many single-use helpers and callbacks mean the reader keeps jumping, even when each piece is small.
- **Abstraction below 3** usually shows up as duplication (check 6) or long functions.
- **High complexity is fine only when the problem needs it.** Say which states or paths are essential and which ones the code added.

For every score outside its aim, give the offenders with `path:line` and the concrete fix: inline these single-use helpers, replace this lambda with a plain call, rename these names, split this function. These become rows in the report like any other issue. Recommend fixes that bring the score into range; don't chase a perfect number.

### 14. Explainable without inference (`high` only)

Rows come from Step 3b. A part of the change that a careful reader couldn't understand from the code and its explanation without guessing is a finding, even when every other check passed. Each row cites the intern's question word for word as the evidence, the part at `path:line`, the verdict, and the check that justifies the fix (usually 7, 8 or 13). A question that the developer marks "fine as is" (essential domain complexity, explained once) is not a row. List it in the footnote so the user can disagree.

## Step 3b: The intern loop (`high` only)

The question this answers: where does a reader who doesn't fill gaps have to stop and ask? Each such place is a candidate for a simpler shape, a better name or a missing why-comment. The default checks run in this session while the loop works. This session is the only author of the report.

**Roles.** Both are fresh `general-purpose` agents. Don't use forks, which would carry this conversation in.
- **Developer**, `model: "opus"`: knows the review and explains the change. This session spawns it.
- **Intern**, `model: "sonnet"`: only learns the change. The developer spawns it with the Agent tool and talks to it directly, continuing it each round with SendMessage (its schema loads through ToolSearch).

This session stays out of the conversation. The developer:
- sends the intern only its `FOR INTERN` text
- counts the rounds
- appends every message both ways, verbatim, to a transcript **outside the repo**: `$CLAUDE_JOB_DIR/tmp/self_review_high_transcript.md` when that variable is set, else `$TMPDIR/self_review_high_transcript.md`. The intern can read the repo, and the transcript holds the review notes. Any file the developer writes for the intern holds `FOR INTERN` text only. Once the loop has ended, this session copies the transcript to `bin_tmp/<feature>_testing/` for the user.
- returns one final reply: its `FOR REVIEW` verdicts for every question, the round count, and whether the intern ended `UNDERSTOOD`

**Fallback.** If the developer can't spawn or message an agent, it says so and returns its walkthrough. This session then spawns the intern and relays instead, forwarding only `FOR INTERN` text and keeping the same transcript.

**Developer brief.** Give it:
- the Step 1 diff command and file list
- the Step 1 file classification and the Step 2 change types
- the path to `.claude/skills/pr-walkthrough/SKILL.md`, to follow in batch mode
- the path to this skill, whose checks 1–13 are the yardstick for "does this part need a change"
- the intern brief below, to pass on unchanged with its walkthrough, and the round rules
- the transcript path

Every message it writes has two delimited parts:
- `=== FOR INTERN ===`: the explanation or the answers only, with no review language (no "issue", "smell", "should", "fix").
- `=== FOR REVIEW ===`: for each intern question, the parts it touches (`path:line` ranges), a verdict (simplify, rename, add a why-comment, or fine as is), the check that justifies it, and the before → after for small fixes.

**Intern brief.** Give it:
- the diff command and file list
- what kind of code this is and what kind of change: backend/frontend/tests, the change types, and the feature goal from the walkthrough's Chapter 0
- the developer's `FOR INTERN` part
- read-only repo access (Read, Grep, Glob)

Never tell the intern a review is happening. One review word in its context and it starts critiquing instead of asking, which loses the signal.

Its personality, stated first in its brief: **curious, and asks why behind every decision.** Treat every choice in the change as a decision someone made: a branch, a default, a constant, a skipped case, an ordering, a new parameter, a new file or helper, what a test asserts. For each one, ask why it is this way and not another way, until the reason is stated by the code or the explanation. "It works" is not a reason. A decision whose reason is stated is understood; move on.

It is just as curious about the textbook principles behind the design, above all design patterns and the Open-Closed principle:
- **Design patterns.** Where the change branches on a type, partner, market, flag or state, or builds objects or chooses behaviour, ask which pattern this is or could have been: Strategy, Factory, Registry/lookup table, Template Method, Adapter, Null Object. Ask why that shape was chosen over the one it can see. Where a pattern is used, ask why it earns its place over a plain function or `if`.
- **Open-Closed.** For each new variant or rule, ask: "to add one more (another market, type or rule), which existing lines would have to change?" Each `if`/`elif` on a variant, hardcoded list or copied block it finds is a question about why it isn't an extension point.
- **The rest of SOLID and DRY, briefly.** Ask why a function or class holds more than one job, why a dependency is created inside rather than passed in, and why two similar blocks aren't one.

These stay questions: it asks why, and the answer it gets settles it.

Its rules:
- **Read the code, not only the explanation.** Before asking about a chapter, open the changed code it covers (`git diff` for those files, then each changed function in full). Questions cite the code's `path:line`, not the explanation's line numbers. A question about the explanation alone tests the explanation, not the change.
- **Stay inside the repo.** Read only files under the repo root, and never `bin_tmp/` folders other than any the brief names.
- **Understand, never infer.** If a step's purpose, input, output or reason isn't stated by the code or the explanation, ask. Don't fill the gap with a plausible guess.
- **Ask only about this change** and the codebase conventions it relies on, not language or framework basics.
- **One message per round.** Number the questions; each cites `path:line` and says what is unclear (what it can see and what it can't tell). "Why" questions name the decision and the alternative it can see ("why skip instead of raise here?").
- **End each reply** with `QUESTIONS: <n>`, or with `UNDERSTOOD` plus a five-to-ten line teach-back of what the change does. The developer checks the teach-back. A wrong statement in it counts as a question.

**Rounds.**
- Round 0 is the walkthrough delivery. One iteration is: the intern asks, the developer answers and gives verdicts, and the intern re-reads.
- Run at most **3 iterations** automatically, and stop early on `UNDERSTOOD` with a correct teach-back.
- If questions are still open after iteration 3, the developer stops and returns them. List them in the report under "Open after 3 rounds" and wait for the user's "continue N". Then send the developer "run N more rounds", and it resumes the same intern. Never continue on your own.

**Hand-off to the report.**
- Every verdict other than "fine as is" becomes a check 14 row.
- Questions per round go on the `Measured` line, because they're readability evidence for check 13.
- A part the developer flags that a default check already reported becomes one row, not two.

## Step 4: Report

Use one table, then numbered footnotes for anything long. Cells stay short: no newlines or HTML inside a cell, `path:line` in backticks, and roughly 40 characters at most; anything longer goes to `See [N]`.

```
Self-review: <scope> · <N> files (<backend / frontend / tests>)
Level: <default / high> · Intern loop (high only): <rounds run> rounds · questions per round <a, b, c> · <UNDERSTOOD / N open>
Diff: <exact command run> · Files: <every file in scope>
Change types: <multi-step flow / third-party API / new variant / writes read later / none> → checks 9–12 run: <list or "none needed">
Docs loaded: <list, or "none needed">
Scores (check 13): complexity <n>/10 (aim ≤ 4) · readability <n>/10 (aim ≥ 8) · abstraction <n>/10 (aim 3–6)
Measured: <helpers added (single-use / ≤3 lines)> · <lambdas/callbacks> · <hops to follow the main flow> · <longest function, deepest nesting> · <vague names>

| # | Check | Result | Where | Finding | Fix |
|---|---|---|---|---|---|
| 1 | Layer | Pass / Issue / N/A | `path:line` | <gist> | <short or "See [N]"> |
...
```

Use one row per issue. A check with no issues gets a single Pass row. In each footnote, give:
- the evidence: the input or state, and what breaks
- the minimal fix: the `path:line` and the before → after for one to three lines; point at the file for anything larger
- for an existing-code improvement, whether it belongs in this diff or is a follow-up

In `high`, add one footnote listing every intern question in a table: round, question (verbatim), part, verdict, and the check that justifies it. "Fine as is" rows are included there. If questions are still open after round 3, list them under "Open after 3 rounds".

End with: `Awaiting direction: "fix all", "fix N", or "skip N".` In `high` with open questions, add `or "continue N" to run N more intern rounds`.

## Step 5: Fixing (only when the user says so)

- Apply only the rows agreed, with the minimal diff and nothing unrelated folded in.
- Afterwards, compile the touched Python (`python3 -m py_compile <files>`) and remove any `__pycache__` that creates. Give the exact command to run the affected tests in the api container (`docker exec -it api bash -c "cd /src && python -m unittest <module> -v"`); this machine has no mongomock or pandas.
- Show the resulting diff summary. Never commit or push. If a commit message is wanted, propose a single-line Conventional Commit.
