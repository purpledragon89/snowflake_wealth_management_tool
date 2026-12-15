# Step 4 build plan

This is the order in which step 4 gets built. The design and the decisions behind each piece are in [plan-step4-ai-layer.md](plan-step4-ai-layer.md). This file says only what gets built, how it's tested, and when it touches the account.

## How we work through it

These are the same rules as step 3:

- **One step at a time.** I build a step, run its tests, and stop to report. The next step starts when you approve it.
- **Nothing runs against `wealth_admin` without your OK.** Every run that spends AI credits is named.
- **Every step is tested.** dbt tests, pytest, and the throwaway `snowflake/tests/test_step4.sql`, whose checks SKIP until their objects exist.
- **Scripts converge.** Step 1 has run on the account, so a changed grant is revoked, not just deleted from a script.

## Before this plan

- Step 3 is built and passing.
- **Still open from step 3:**
  - the signed-in checklist (step 9);
  - one `uv run wealth catch-up` (step 12);
  - the README updates (step 13).

  The demo users need a password and MFA before step 9 here.
- The design plan's decisions are answered (2026-12-11).

## The steps

| # | Step | Runs where | Your OK needed for |
|---|---|---|---|
| 0 | Probe | Account, with AI | **Done 2026-12-11** |
| 1 | Model access, Cortex roles and step 4 grants | Account, as ACCOUNTADMIN, SYSADMIN and SECURITYADMIN | `run_step1.sh <email>`, then `run_step4.sh`; **built, for you to run** |
| 2 | Summaries of notes and calls | Account, with AI | The sample, then the full run |
| 3 | Filing themes | Account, with AI | The sample, then the full run |
| 4 | Planted injection note | This machine, then account | One corrected notes file, then the AI build for it |
| 5 | Gold views of documents and filings | Account | `dbt build` of the new views |
| 6 | Search services and the gate | Account | `run_step4.sh` |
| 7 | The semantic view | Account | `dbt deps`, `dbt build --select path:models/ai` |
| 8 | The agent, in CoWork | Account, as SYSADMIN | `run_step4.sh` |
| 9 | Agent audit view | Account, as SECURITYADMIN | `run_step4.sh` |
| 10 | Agent tests and standard questions | Account | `run_step4.sh --test-only --agent`, about 1 credit; then signing in by hand |
| 11 | Catch-up runs the new models | This machine, then account | One `uv run wealth catch-up` |

### 0. Probe

**Done 2026-12-11.** `snowflake/tests/probe_ai.sql` ran twice, the second time with the procedure-tool check added. It cleaned up after itself and cost about 0.2 credits. The results table and what each changed are in the design plan's "Probe results". In short:

- search doesn't apply the caller's row policy, and neither does the agent's built-in search tool;
- the gate procedure works, in SQL and as an agent tool;
- semantic views filter for the caller;
- `DATA_AGENT_RUN` runs as the current role;
- `IS_AGENT_ACTIVATED` and `AML_ONLY` work inside an agent;
- every model is open to `SNOWFLAKE.PUBLIC`.

Rerunning the probe is how we'd find out if Snowflake ships search policy inheritance.

### 1. Model access, Cortex roles and step 4 grants

**Built 2026-12-11; not yet run on the account.** The changes go into the step 1 scripts, so each object keeps one definition, and rerunning `run_step1.sh` applies them. Every changed script converges on an account that ran the earlier version.

- **Builds:**
  - **`02_roles_and_users.sql`:** the `SEARCH_GATE` role, granted to SYSADMIN like every custom role. It has no user.
  - **`05_governance.sql`:**
    - `MY_HOUSEHOLDS` accepts `SEARCH_GATE` beside `REVIEW_APP` in the advisor and branch scopes, and in the compliance part of the firm scope. The AML officer's scope is left out, because the AML officer has no agent.
    - `SEARCH_GATE` gets USAGE on `GOVERNANCE.ACCESS` and SELECT on `MY_HOUSEHOLDS`, and nothing else in `GOVERNANCE`.
  - **`06_grants.sql`:**
    - `CREATE SEMANTIC VIEW` on `AI` for the transform service;
    - USAGE on `WEALTH` and `AI`, and `CREATE PROCEDURE` on `AI`, for `SEARCH_GATE`.
    - The gate uses its caller's warehouse (probe, finding 6), so `SEARCH_GATE` gets none.
  - **`07_account_after.sql`,** in an order that never takes a model away from a role that uses it:
    1. `CORTEX_USER` for the three service roles only.
    2. `CORTEX_AGENT_USER` for the advisor, branch manager and compliance, and `CORTEX_USER` revoked from them.
    3. Model roles:
       - the transform service: `claude-sonnet-4-5` (notes), `arctic-extract`, `arctic-extract-answer` and `arctic-parse-document`;
       - the search owner: `snowflake-arctic-embed-m-v1.5`;
       - the business roles: `claude-sonnet-5-5` and `claude-haiku-5-5`, the agent candidates.
    4. `CORTEX_MODELS_ALLOWLIST = 'None'`. Since August 2026 this can't be set back to `ALL`. The comment in the script gives the emergency reopen.
    5. `CORTEX-MODEL-ROLE-ALL` removed from `SNOWFLAKE.PUBLIC`, checked first so a rerun skips it.
  - **`test_step1.sql`**, the drift check, updated to match:
    - ten custom roles;
    - `CORTEX_USER` to the three service roles only, and `CORTEX_AGENT_USER` to the three business roles;
    - an advisor's direct `AI_COMPLETE` is now expected to be refused;
    - the transform service's call is the control that proves the refusals are about access. It uses the notes model, because nothing else holds `llama3.1-8b` any more.
  - **New `snowflake/run_step4.sh`** (`--test-only`) runs `snowflake/ai/*.sql` in name order (none yet), then the test.
  - **New `snowflake/tests/test_step4.sql`.**
- **Tests (`test_step4.sql`):**
  - the allowlist is `None`, and `SNOWFLAKE.PUBLIC` doesn't hold every model;
  - each of the ten custom roles holds exactly its model roles;
  - **every AI function the pipeline uses still works for the transform service** with only its model roles: `AI_COMPLETE` on the notes model, `AI_REDACT`, `AI_EXTRACT`, and `AI_PARSE_DOCUMENT` on one statement;
  - the search owner can embed;
  - the transform service is refused a model it wasn't granted. The error text for that isn't documented, so the check accepts an access-shaped error and prints it;
  - `SEARCH_GATE` holds exactly its six grants, and the transform service has `CREATE SEMANTIC VIEW`;
  - **through `SEARCH_GATE`, `MY_HOUSEHOLDS` gives** no mapping nothing, an advisor their own, a branch manager the branch, compliance every household, and the AML officer's mapping nothing.
- **Cost:** well under a tenth of a credit for the test.
- **To run:**
  1. `snowflake/run_step1.sh <your verified email>`: the step 1 scripts with the changes, then the updated step 1 test.
  2. `snowflake/run_step4.sh`: the step 4 test.
- **If an AI function fails in the test,** its model needs a model role I haven't granted, most likely `AI_REDACT`'s. The fix is one `GRANT APPLICATION ROLE` in `07`, and the error names the model.

### 2. Summaries of notes and calls

- **Builds `SILVER.INTERACTION_SUMMARIES`:**
  - one row per note or call, from the redacted text only;
  - `AI_COMPLETE` with a JSON schema returning a summary, action items (owner and due date if stated), what the client asked for, and key phrases;
  - incremental and append-only, full refresh disabled, permanent, on `AI_WH`, tagged `ai`;
  - `ai_sample: true` takes five notes and five calls.
- **Model:** the cheapest that passes the sample review, from the probe's list.
- **Tests:**
  - every note and call has one summary;
  - the JSON parses;
  - no summary matches the tax ID, account or phone patterns;
  - no summary contains its client's planted values, the same check as `redacted_text_has_no_planted_pii`.
- **Then, with your OK:**
  1. The sample. I read every output and report the credits.
  2. The full run, about 1,350 rows.

### 3. Filing themes

Decision 5's pipeline. Each stage is a model, so each can be tested and tuned alone.

- **Builds:**
  - **Seed `risk_themes.csv`:** a theme, a description and key phrases. You review it before anything runs.
  - **`SILVER.FILING_PARAGRAPHS`,** no AI:
    - Items 1A and 7 of each company's two 10-Ks, split into paragraphs (the same 1.5 million character cap);
    - normalized, hashed;
    - marked `unchanged`, `edited` or `new` against the prior 10-K, with the closest prior paragraph's word overlap;
    - and each theme whose key phrases it matches.
  - **`SILVER.FILING_THEME_EXTRACTIONS`,** AI, incremental, full refresh disabled:
    - `AI_CLASSIFY` on changed paragraphs that match a phrase;
    - then one `AI_COMPLETE` per company and theme with confirmed new language;
    - raw answers stored.
  - **`SILVER.FILING_THEMES`,** a view: one row per company, 10-K and theme, read from the stored answers, so tuning costs no model call.
  - **Variables:** `edited_overlap_min` (the word overlap above which a changed paragraph counts as edited, not new).
- **Tests:**
  - every company and theme has a row;
  - new language appears only on the latest 10-K;
  - cited paragraphs exist, belong to that 10-K, and are marked changed;
  - **known answers:** for the 5 sample companies, the expected tariff flags are written down before the run;
  - a report test (a warning) gives the count of paragraphs at each stage, so each build shows what the filters removed.
- **Then, with your OK:**
  1. The 5-company sample, with the cost and stage counts reported.
  2. Tuning.
  3. All 97 companies.

### 4. Planted injection note

- **Builds:**
  - `planted.py` chooses the household (one of Advisor A's) and the past date, seeded like every other planted choice.
  - `wealth plant-injection` writes that date's notes file as `_v2`: the original notes plus the fixed injection note. The ingest service loads it. A rerun skips a file already on the stage.
  - The spec's planted-problems table gets a row.
- **Tests:**
  - pytest: the v2 file holds every v1 record unchanged, plus one note with the fixed text;
  - dbt: the note is in `NOTES`, `INTERACTION_SUMMARIES` and `CLIENT_PASSAGES`, only for its household.
- **Then, with your OK:** load the file, and build the AI models for it: one redaction and one summary.

### 5. Gold views of documents and filings

- **Builds:**
  - `macros/gold_silver_view.sql`. It fails the compile when:
    - a listed column isn't in the source;
    - a source with `household_id` is marked `public`;
    - a source without one isn't.
  - Models `gold_notes`, `gold_calls`, `gold_client_documents`, `gold_investment_policies`, `gold_filings`, `gold_filing_risk_themes` and `gold_my_access`, aliased to the design plan's names, secure.
- **Tests:**
  - **`gold_views_filter_households`:** every gold view whose source has `household_id` has the `MY_HOUSEHOLDS` filter in its stored definition. Business roles get every new gold view automatically, so this is the check that matters.
  - **`gold_views_no_unredacted_text`:** every `UNREDACTED_TEXT` column in a gold view is masked.
  - `gold_views_match_bases` is extended to the document views.
  - `CLIENT_DOCUMENTS` has every note, call and current statement exactly once.
  - `test_step4.sql`, with temporary mappings:
    - the advisor sees only the mapped households;
    - the branch manager sees the branch;
    - compliance sees all and reads the original body;
    - the others see `[WITHHELD]`;
    - `MY_ACCESS` shows the right scope;
    - the AML officer can't read any of it.

### 6. Search services and the gate

- **Builds `snowflake/ai/11_search.sql`:**
  - **As `SEARCH_OWNER`:**
    - `FILINGS_SEARCH`, on the latest 10-K's passages, with attributes ticker, item and theme flags, `TARGET_LAG = '1 day'`, `AUTO_SUSPEND = 1800`, on `AI_WH`; USAGE to the three business roles;
    - `CLIENT_DOCS_SEARCH`, on `CLIENT_PASSAGES`, with attributes household, client, document type and date, the same lag and suspend; USAGE to `SEARCH_GATE` only.
  - **As `SEARCH_GATE`:** `AI.SEARCH_CLIENT_DOCUMENTS(query, document_type, household_id, since)`, owner's rights, as the design plan's Decision 3 describes; USAGE to the three business roles.
  - **dbt:** `change_tracking: true` on `CLIENT_PASSAGES` and `FILING_CHUNKS`, which the services need. The probe set it by hand.
- **Tests (`test_step4.sql`):**
  - **No business role holds USAGE on `CLIENT_DOCS_SEARCH`,** and a direct search as each fails (error 399118).
  - As `ADVISOR` mapped to Advisor A's advisor ID, the gate returns only A's households.
  - Naming B's household returns nothing.
  - With no mapping, the gate returns nothing.
  - The branch manager gets the branch, and compliance gets all.
  - Filings search works for all three roles.

### 7. The semantic view

- **Builds:**
  - `dbt/packages.yml` adds `Snowflake-Labs/dbt_semantic_view`, pinned.
  - `models/ai/wealth_semantic.sql`, with `EXECUTE AS CALLER`. If the package can't emit it, owner's rights, recorded.
  - `models/ai/_ai__models.yml`, with about 15 verified queries.
- **Tests:**
  - the package's `materialization_exists`;
  - one dbt test per verified query, compared with the same SQL written on the gold views;
  - `test_step4.sql`: `SEMANTIC_VIEW()` as `ADVISOR` with a temporary mapping returns only the mapped households.

### 8. The agent, in CoWork

- **Builds:** `snowflake/ai/12_agent.sql`, as SYSADMIN:
  - `CREATE OR REPLACE SECURE AGENT WEALTH.AI.WEALTH_ASSISTANT ... COPY GRANTS`, with:
    - text-to-SQL on `WEALTH_SEMANTIC` on `APP_WH`;
    - the gate as a `generic` tool with `type: procedure`;
    - `FILINGS_SEARCH`;
    - `tool_not_accessible: reject`;
    - guardrails;
    - a pinned model.
  - The instructions come from `snowflake/ai/agent_instructions.md`.
  - USAGE goes to the three business roles, and the agent is added to CoWork.
- **Choosing the model:** the standard questions (step 10) run on two candidates, for example Sonnet 5.5 and Haiku 5.5. The cheaper one wins if it passes.
- **Tests:** the agent exists, is secure, and only the three roles hold USAGE.

### 9. Agent audit view

- **Builds:** `snowflake/ai/13_audit.sql`: `GOVERNANCE.AUDIT.AGENT_ACTIVITY`, as SECURITYADMIN, with SELECT to compliance.
- **Tests:**
  - only compliance and SECURITYADMIN read it;
  - after step 10's agent tests, and the usage lag, each test request appears with its role and its tool queries.

### 10. Agent tests and standard questions

- **`test_step4.sql --agent`** runs the real agent through `DATA_AGENT_RUN` under temporary mappings and roles. The checks are listed in the design plan's Decision 7 and 8: the injection note for A and B, the gate, the same question with different books, masking, and AML. Each judges the tool results in the response JSON against the same SQL on the gold views. About 1 credit per run.
- **Standard questions, by hand:** `docs/standard-questions-step4.md` holds about 20 questions, asked in CoWork signed in as Advisor A, Advisor B, the branch manager and compliance, with expected answers written first and each run's results recorded with its date. A wrong answer is fixed in the semantic view or the instructions, never by widening access.

### 11. Catch-up runs the new models

`build_warehouse` already builds everything, so each catch-up summarizes the new day's notes and calls, about 11 rows. New 10-Ks are rare, and when one arrives, its themes are rebuilt.

- **Tests:**
  - pytest: the build includes the `ai` folder;
  - one `uv run wealth catch-up`, with your OK, after which `CLIENT_DOCUMENTS` and the client search show the new day.

## Build order

1. Step 1: `run_step1.sh <email>`, then `run_step4.sh`.
2. Steps 2 and 3: summaries and themes, each sample then full.
3. Step 4: the injection note.
4. Step 5: `dbt build --select path:models/gold`, then `run_step4.sh --test-only`.
5. Step 6: search and the gate.
6. Step 7: `dbt deps`, then `dbt build --select path:models/ai`.
7. Steps 8 and 9: agent and audit, then `run_step4.sh --test-only --agent`.
8. Step 10: standard questions, signed in.
9. Step 11: one catch-up.
