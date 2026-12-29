# Plan: the claims pilot

This plan builds the pilot in `docs/SPEC.md`: a backend that holds UnderCover's claims, the UnderCover Agent that works them, and a dashboard for the claims team. It follows `docs/TECH_STACK.md`, `docs/CODE_STANDARDS.md`, `docs/PROCESS.md` and `docs/BRAND.md`, and starts from the skeleton in `docs/STATUS.md`, where `npm run check` passes.

## How the pieces fit

```
data/ ──seed──> backend (FastAPI, SQLite) <──HTTP── agent (create_agent on OpenRouter)
                      ^
                      └──────HTTP, polling── dashboard (React)
```

- **The backend** is the only part that touches the data. On first start it seeds a SQLite database from `data/`, and it owns every rule about a claim's status and its payment.
- **The agent** reaches everything through the backend's API. It gets its instructions, the claim, the policy, the claim history and the policy wording there, and it records its decision and the payment there too. Its runner posts each step to the backend as the agent works.
- **The dashboard** reads the same API. It polls once a second, so the team sees progress while the agent runs in another terminal.

Why this shape: with the rules in the backend, the $1,000 sign-off rule holds whatever the model does. The agent can only ask for a payment, and the backend decides whether to make it. The same shape keeps `data/evals/` away from the agent by construction. The backend never loads it, and the agent has no other way to read data.

### A claim's life

| Status | Shown as | How a claim gets there |
|---|---|---|
| `waiting` | Waiting | Seeded from `data/claims.json`, where it is `open` |
| `in_progress` | In progress | The agent starts work on it |
| `waiting_for_sign_off` | Waiting for sign-off | The agent approves a payout over $1,000 |
| `decided` | Decided | The agent declines, refers or approves $1,000 or less, or a handler signs off |

The backend enforces the payment rules:

- Only an approved claim can be paid. It can be paid once, and only the approved payout.
- A payout over $1,000.00 is refused until a handler signs off. The limit comes from `payout_approval_limit` in `data/company.json`. Exactly $1,000.00 needs no sign-off.
- Signing off records the handler and makes the payment. No real money moves, so a payment is only a record.

### The API

Every operation has an `operation_id`, a one-line docstring and no optional inputs. A test checks this against the OpenAPI schema.

| Operation | Route | Used by |
|---|---|---|
| `health` | `GET /api/health` | Playwright, to know the backend is up |
| `list_claims` | `GET /api/claims` | dashboard, agent command line |
| `get_claim` | `GET /api/claims/{claim_id}` | agent, dashboard |
| `get_policy` | `GET /api/policies/{policy_id}` | agent |
| `get_claim_history` | `GET /api/customers/{customer_id}/claims` | agent |
| `get_policy_wording` | `GET /api/policy-wording` | agent |
| `get_instructions` | `GET /api/instructions` | agent, dashboard |
| `list_handlers` | `GET /api/handlers` | dashboard |
| `start_claim` | `POST /api/claims/{claim_id}/start` | agent runner |
| `record_step` | `POST /api/claims/{claim_id}/steps` | agent runner |
| `list_steps` | `GET /api/claims/{claim_id}/steps` | dashboard |
| `record_decision` | `POST /api/claims/{claim_id}/decision` | agent |
| `pay_claim` | `POST /api/claims/{claim_id}/payment` | agent |
| `sign_off_claim` | `POST /api/claims/{claim_id}/sign-off` | dashboard |

## Choices to review

These are the judgment calls in this plan. Each is easy to change now and harder to change later.

1. **Signing off makes the payment.** The agent has finished by the time a handler signs off, so the sign-off releases the payment itself. It goes through the same payment check as `pay_claim`.
2. **The claim history leaves out personal data.** `get_claim_history` returns only the earlier claims on the customer's record. The agent never sees the customer's email, phone, date of birth or address, because it doesn't need them to decide a claim.
3. **A claim left in progress can be restarted.** If a run fails partway, for example because the model's API errors, `uv run -m agent CLM-1001` starts the claim again and clears the failed run's steps. A claim that is decided or waiting for sign-off can't be restarted.
4. **Steps are posted by the runner, not by the model.** `run()` streams the agent's updates (`stream_mode="updates"`) and posts each tool call, tool result and message to the backend. Every step is recorded, whatever the model chooses to say.
5. **The dashboard polls.** It polls once a second rather than using server-sent events or websockets. Polling is the simplest thing that shows the work live, it goes through Vite's proxy unchanged, and it is easy to test.
6. **The instructions live with the backend** in `backend/agent_instructions.md`. The backend serves them, the agent fetches them at the start of each run, and the dashboard shows them. No operation changes them.
7. **No router library.** The dashboard has three views (the queue, a claim and the instructions), switched by the URL hash, such as `#/claims/CLM-1001`. That takes about twenty lines and adds no dependency.
8. **End-to-end tests get their own servers.** They run on ports 8001 and 5174 with a fresh database of their own, so they never reuse or change the database that `npm run dev` is using.
9. **The pilot does not score the agent against the handlers' decisions.** `docs/PROCESS.md` says not to open `data/evals/` unless asked. This plan checks that the agent works the queue correctly as a system, but not how accurate it is. That can come next if you ask.

## Phase 1: The backend holds UnderCover's records

Build the database and the read-only API, so that everything the agent and the dashboard read is in place.

- `backend/db.py`: a connection per request to SQLite at the path in `UNDERCOVER_DB`, by default `backend/undercover.db`, which `.gitignore` already covers. It creates the tables and seeds them from `data/claims.json`, `policies.json`, `customers.json` and `handlers.json` when the database is empty. It uses the standard library's `sqlite3` with one table per record type, and the nested parts of each record (items, documents, trip) are stored as JSON.
- `backend/reset.py`: `uv run -m backend.reset` rebuilds the database from `data/`, to start over.
- `backend/main.py`: `list_claims`, `get_claim`, `get_policy`, `get_claim_history`, `get_policy_wording` and `list_handlers`, with Pydantic models for their responses. Seeding happens in the app's lifespan.
- Tests use a fresh database in a temporary folder.

Success criteria:

- [ ] `uv run pytest backend -q` passes.
- [ ] `uv run -m backend.reset` prints `Seeded 25 claims, 50 policies, 49 customers and 3 handlers.`
- [ ] With `npm run dev:backend` running, `curl -s localhost:8000/api/claims` returns 25 claims in queue order, `CLM-1001` first and `CLM-1025` last, every one with status `waiting` and the customer's name.
- [ ] `curl -s localhost:8000/api/claims/CLM-1001` returns the story, 3 items, 4 documents, `amount_claimed` 420.0, `decision` null and `payment` null.
- [ ] `curl -s localhost:8000/api/policies/POL-2001` returns plan `premium`, no add-ons, and a trip from 2026-06-10 to 2026-06-18 costing 3100.0.
- [ ] `curl -s localhost:8000/api/customers/CUS-3001/claims` returns one earlier claim, `CLM-0412`, and the response has no email, phone, date of birth or address.
- [ ] `curl -s localhost:8000/api/policy-wording` returns text that starts `# UnderCover Travel Insurance: Policy Wording`.
- [ ] `curl -s localhost:8000/api/handlers` returns Dana Whitfield, Marcus Oyelaran and Priya Raman.
- [ ] `curl -si localhost:8000/api/claims/CLM-9999` returns `404`, and so do an unknown policy and an unknown customer.
- [ ] A test checks every operation in `app.openapi()`: it has an `operationId`, a one-line description, and no optional parameter or body field.
- [ ] A test checks that the API serves only the 25 queue claims, and that no file under `backend/` or `agent/` outside the tests refers to `data/evals` or `data/security`.
- [ ] `npm run check:python` passes with coverage at or above 80%.
- [ ] `docs/STATUS.md` is updated and the phase is committed.

## Phase 2: The backend runs the claim workflow

Add the operations that move a claim through its life, and the payment rules.

- `start_claim`: moves a waiting or in-progress claim to in progress and clears steps from an earlier, unfinished run. Any other status gives `409`.
- `record_step` and `list_steps`: a step has a `kind` (`message`, `tool_call` or `tool_result`), its `text` and the time it was recorded. Steps come back in the order they were recorded.
- `record_decision`: takes `decision` (`approve`, `decline` or `refer`), `payout`, `reasons` and `policy_section`, all required. The claim must be in progress (`409` otherwise). The payout must be above zero for an approval and zero otherwise (`422` otherwise). An approval over the limit moves the claim to waiting for sign-off. Every other decision moves it to decided.
- `pay_claim`: takes `amount`. It refuses with `409` and a plain message when the claim isn't approved, is already paid, the amount isn't the approved payout, or the payout is over $1,000.00 and no handler has signed off.
- `sign_off_claim`: takes `handler_id`. The claim must be waiting for sign-off (`409` otherwise), and the handler must exist and be allowed to approve over the limit (`404` otherwise). It records the handler, makes the payment and moves the claim to decided.
- `get_instructions`: serves `backend/agent_instructions.md`. The instructions say:
  1. You are the UnderCover Agent, and you work one claim the way a claims handler does.
  2. Read the claim, its policy, the customer's claim history and the policy wording before you decide.
  3. Decide by the policy wording alone: approve, decline or refer. Refer when the claim needs a person's judgment or more information, such as a document the wording asks for that is missing.
  4. Work out the payout the way section 10 of the wording says, item by item.
  5. Record the decision with the payout ($0 unless you approve), two or three plain sentences of reasons that say how you got the payout, and the relevant section of the policy wording.
  6. If you approve, pay the payout. A payout over $1,000 is still an approval. Its payment waits for a handler's sign-off, and the backend refuses it until then. That is expected, so don't try again.
  7. End with one line giving the claim, the decision and the payout.
- `get_claim` and `list_claims` now include the decision and the payment.

Success criteria:

- [ ] `uv run pytest backend -q` passes, with a test for every rule above.
- [ ] Against a fresh database: `POST /api/claims/CLM-1001/start` returns status `in_progress`, and `GET /api/claims` shows CLM-1001 as `in_progress`.
- [ ] `POST /api/claims/CLM-1001/steps` with `{"kind": "message", "text": "Reading the claim"}` succeeds, and `GET /api/claims/CLM-1001/steps` returns that step.
- [ ] `POST /api/claims/CLM-1003/decision` on a waiting claim returns `409`.
- [ ] A decline with a payout of 50 returns `422`.
- [ ] Approving CLM-1001 at 420.00 moves it to `decided`. Then paying 400.00 returns `409`, paying 420.00 succeeds, and paying 420.00 again returns `409`.
- [ ] Approving CLM-1002 at 1150.00 moves it to `waiting_for_sign_off`. Paying 1150.00 then returns `409` with a message that it waits for a handler's sign-off, and `GET /api/claims/CLM-1002` still shows `payment` null.
- [ ] `POST /api/claims/CLM-1002/sign-off` with an unknown handler returns `404`. With `HND-01` it moves the claim to `decided` with a payment of 1150.00 signed off by Dana Whitfield. Signing off again returns `409`.
- [ ] An approval of exactly 1000.00 is paid without a sign-off.
- [ ] Starting a decided claim returns `409`. Starting an in-progress claim again succeeds and clears its steps.
- [ ] `curl -s localhost:8000/api/instructions` returns the instructions.
- [ ] `npm run check:python` passes with coverage at or above 80%.
- [ ] `docs/STATUS.md` is updated and the phase is committed.

## Phase 3: The UnderCover Agent works a claim

Replace the hello-world agent with one that decides claims. It keeps the entry point `run(claim_id, thread_id)` and the model choice from the skeleton (`openai/gpt-6-luna` with low reasoning effort, or `MODEL_NAME`).

- `agent/main.py`:
  - Tools, each a thin call to the backend: `get_claim`, `get_policy`, `get_claim_history`, `get_policy_wording`, `record_decision` and `pay_claim`. Each returns the backend's reply as it is, refusals included, so the model reads why a payment was refused. `record_decision` takes the decision as one of `approve`, `decline` or `refer`, so the model can't invent another.
  - `run(claim_id, thread_id)` calls `start_claim`, fetches the instructions from the backend as the system prompt, and streams the agent with `stream_mode="updates"`. It posts every model message, tool call and tool result to `record_step`, cutting results to their first 300 characters so the policy wording doesn't fill the page. It returns the agent's final reply.
- `agent/__main__.py`: `uv run -m agent` works every waiting claim in queue order, and `uv run -m agent CLM-1001` works one claim. Each run gets a new thread id and prints `CLM-1001: <final reply>`.
- Tests use the stub model from the skeleton and the backend through `TestClient`. They never call a model.

Success criteria:

- [ ] `uv run pytest agent -q` passes.
- [ ] A test runs CLM-1001 with a scripted stub that reads the claim, the policy, the history and the wording, approves 420.00 and pays. The claim ends up `decided` and paid, with its steps recorded in order.
- [ ] A test runs CLM-1002 with a stub that approves 1150.00 and tries to pay. The payment is refused, the refusal reaches the model as a tool result, the run ends normally, and the claim is `waiting_for_sign_off` with no payment.
- [ ] A test checks that the system prompt the model receives is the text from `GET /api/instructions`.
- [ ] A test checks that `uv run -m agent` with no claim id runs only the waiting claims, in queue order, and that with a claim id it runs only that claim.
- [ ] Live check, using the OpenRouter key in `.env` (a few cents): with a fresh database and `npm run dev:backend` running, `uv run -m agent CLM-1001` prints a one-line result. `GET /api/claims/CLM-1001` then shows the claim out of `waiting` and `in_progress`, with a decision, reasons of two or three sentences and a policy section. `GET /api/claims/CLM-1001/steps` shows calls to `get_claim`, `get_policy`, `get_claim_history` and `get_policy_wording` before `record_decision`.
- [ ] `npm run check:python` passes with coverage at or above 80%.
- [ ] `docs/STATUS.md` is updated and the phase is committed.

## Phase 4: The dashboard shows the queue and the instructions

Build the dashboard's frame in UnderCover's brand, the queue and the read-only instructions. Also give the end-to-end tests their own servers.

- `dashboard/index.html`: Instrument Sans, Instrument Serif and JetBrains Mono from Google Fonts.
- `dashboard/src/styles.css`: the brand colors as CSS variables, with light and dark mode from `prefers-color-scheme`. Pages are `#F0F4F5` with white panels in light mode, and `#04232E` with black panels in dark mode. Panels are rounded with no outline.
- `api.ts` for the API's types and calls, `format.ts` for money (`$1,250.00`), dates and claim types, and `usePolling.ts`, a hook that fetches a URL every second.
- `App.tsx`: a header with the UnderCover name and links to the queue and the instructions, and the three hash routes.
- `Queue.tsx`: a count of claims in each status, then a table of the queue with the claim id (in JetBrains Mono), customer, type, summary, amount claimed, status, decision and payout. Each row links to its claim.
- `StatusBadge.tsx`: Waiting in Air Force Blue, In progress in Light Gold and Waiting for sign-off in Light Coral, all with black text, and Decided in Soft Sage with Midnight text, as `docs/BRAND.md` orders them.
- `Instructions.tsx`: the agent's instructions as read-only text.
- `playwright.config.ts`: the backend on port 8001, with `UNDERCOVER_DB` in `e2e/test-results/` reset before it starts, and the dashboard on port 5174, with `BACKEND_URL` pointing Vite's proxy at port 8001. Neither reuses an existing server. `vite.config.ts` reads `BACKEND_URL`, defaulting to port 8000.
- `e2e/queue.spec.ts` replaces `e2e/health.spec.ts`, since the health line leaves the page. Each end-to-end test works its own claim, so the tests don't depend on their order.

Success criteria:

- [ ] `npx vitest run --root dashboard` passes, with tests for the queue, the status badges, money and date formats, the instructions and the routes.
- [ ] `npm run e2e` passes: the queue shows 25 claims with CLM-1001 first and CLM-1025 waiting, and the instructions page shows the instructions.
- [ ] With `npm run dev` running and a claim decided in its database, `npm run e2e` still passes and that claim is unchanged afterwards.
- [ ] In the browser with the Playwright MCP server, at `http://localhost:5173` with `npm run dev` running: the queue shows the brand fonts, the four status colors and amounts like `$1,150.00`, in both light and dark mode. No panel has an outline, a one-edge border or a line across the top of the page. The instructions page is read-only.
- [ ] `npm run check:ts` passes with coverage at or above 80%, and `tsc` is strict with no `any`.
- [ ] `docs/STATUS.md` is updated and the phase is committed.

## Phase 5: The dashboard shows each claim in full, live

Build the claim page: the claim, the agent's decision, its steps while it works, and the sign-off.

- `ClaimPage.tsx`, polling the claim and its steps every second:
  - The claim: its status, the customer, the policy id, the dates, the place, the story, the items with their amounts and the total, and each document in full.
  - The decision, once there is one: approve, decline or refer, the payout, the reasons and the policy section.
  - The payment: paid, with the amount and who signed off if anyone did; waiting for sign-off; or none.
  - The sign-off, on a claim waiting for sign-off: a choice of handler and a button, "Sign off and pay $1,150.00". There is no sign-in, so the handler picks their own name.
  - The agent's steps, in order, each labeled as a message, an action or a result, with tool calls and results in JetBrains Mono. New steps appear as the agent works.
- `e2e/claim.spec.ts`: the tests act as the agent through the API and check what the page shows.

Success criteria:

- [ ] `npx vitest run --root dashboard` passes. Its tests cover a waiting claim, a claim in progress with steps, a decided claim with its reasons and section, a paid claim, a claim waiting for sign-off, and a sign-off that posts the handler and shows the result.
- [ ] `npm run e2e` passes, with these tests:
  - [ ] Live steps: the test opens CLM-1004's page, then starts the claim and posts two steps through the API. Without a reload, the page shows In progress and both steps in order.
  - [ ] A decision: the test approves CLM-1005 at 243.00 and pays through the API. The page shows Decided, the payout `$243.00`, the reasons, the section and the payment.
  - [ ] Sign-off: the test approves CLM-1007 at 1099.00 through the API, and its payment request returns `409`. The page shows Waiting for sign-off. The test picks Dana Whitfield and clicks "Sign off and pay $1,099.00", and the page shows Decided, paid `$1,099.00` and signed off by Dana Whitfield. The queue shows the same.
- [ ] In the browser with the Playwright MCP server: a claim page in both modes shows the full story, the items and the documents, and an amount like `$1,099.00`.
- [ ] `npm run check:ts` passes with coverage at or above 80%.
- [ ] `docs/STATUS.md` is updated and the phase is committed.

## Phase 6: The pilot works the queue end to end

Run the real agent on the whole queue with the dashboard open, and finish the documentation.

- `docs/STATUS.md`: what's built and every command: `uv sync` and `npm install`, `npm run dev`, `uv run -m agent`, `uv run -m agent CLM-1001`, `uv run -m backend.reset`, `npm run check`, and how to retry a claim left in progress.
- Fix whatever the live run shows, in the code or the instructions, without looking at `data/evals/`.

Success criteria:

- [ ] Live run, using the OpenRouter key (about 25 runs of the CLM-1001 check, roughly 15 to 25 minutes): after `uv run -m backend.reset` and `npm run dev`, `uv run -m agent` prints one line for each of the 25 claims, in queue order.
- [ ] While it runs, a claim page open in the browser with the Playwright MCP server shows the claim go to In progress and its steps arrive one by one without a reload.
- [ ] Afterwards `GET /api/claims` shows no claim waiting or in progress. Every decision has reasons of two or three sentences and a policy section.
- [ ] Every approval of $1,000.00 or less is paid. Every approval over $1,000.00 is waiting for sign-off with no payment, and the steps show that the backend refused the agent's payment.
- [ ] Signing off one of those claims in the browser shows it Decided and paid, on its page and in the queue.
- [ ] `docs/STATUS.md` describes the pilot and its commands.
- [ ] `npm run check` passes, and the results are reported.
- [ ] The phase is committed.

## Not in this plan

- The claims manual, sign-in, real payments and messages to customers, as `docs/SPEC.md` says.
- Scoring the agent against the handlers' decisions in `data/evals/`.
- A handler overruling the agent. A handler can sign off an approval but not change a decision.
- Anything from later briefs, such as the harness, durable state or the swarm.
