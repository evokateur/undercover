# UnderCover claims pilot

The agent works the waiting queue from the command line. Handlers follow its work in the dashboard and sign off on large payouts. FastAPI owns the claim state and enforces the payment rule for every caller.

**Approval and payment are separate.** For example, a $3,800.00 medical bill on Premium could yield a $3,750.00 approval after the $50.00 deductible. The handler should see the approval and its calculation immediately. The payment must wait.

| Agent decision | Queue state after the decision | What happens next |
| --- | --- | --- |
| Decline or refer | Decided | Show the reason. No payment. |
| Approve up to and including $1,000.00 | In progress | The agent requests payment. Success moves the claim to Decided. |
| Approve over $1,000.00 | Waiting for sign-off | A handler signs off and releases the approved amount. Successful payment moves the claim to Decided. |

All payments are simulated. The pilot excludes sign-in, customer messages, the claims manual and evaluation scoring. Use the policy wording alone for coverage decisions. Keep `data/evals/` closed and outside the application and tests.

## Phase 1 — Serve the queue and case files

Seed SQLite on first use and keep the original queue position. The dashboard and agent will read the same records through FastAPI. Map `open` in `claims.json` to Waiting. Join by ID so extra policies and customers cannot create queue entries. Load only the linked records, plan details, handlers, currency, approval limit and policy wording. Give tests their own temporary databases.

- [ ] `npm run check:python` passes, including seed, restart and lookup tests. Starting twice leaves exactly 25 claims. The seed test uses only the named pilot inputs.
- [ ] With `npm run dev` running, `GET /api/health` returns 200 with `{"status":"ok"}`. `GET /api/claims` returns 200 with 25 waiting claims from CLM-1001 to CLM-1025 in file order. CLM-1901 is absent.
- [ ] `GET /api/claims/CLM-1001` returns Maya Patel, her story, three items totaling $420.00, four documents with their text, POL-2001, Premium benefits and previous claim CLM-0412. An unknown ID returns 404.
- [ ] CLM-1005 and CLM-1006 both return CUS-3005 with their respective policies POL-2005 and POL-2006. `GET /api/policy-wording` returns the full 2026.1 wording.
- [ ] An API test checks every operation for a unique explicit `operation_id`, a one-line docstring and required inputs only. Keep this test running as routes are added.

## Phase 2 — Enforce decisions, sign-off and payment

Make each state change a SQLite transaction. Store money in cents and take the approval limit from `company.json`. Keep the decision, sign-off and payment distinct so a caller cannot bypass the limit by changing the payment amount. Verify the workflow directly through the API before connecting the model.

The following POST paths are relative to `/api/claims/{claim_id}`. Use fresh test cases for each scenario.

- [ ] `POST /start` with a thread ID moves a waiting claim to In progress. A second start returns 409. Restarting the backend preserves the state.
- [ ] `POST /decision` records the outcome, payout, calculation, explanation and policy section for an in-progress claim. Decline and refer each produce Decided with no payment. Invalid outcomes, negative payouts and nonzero payouts for declines or referrals return 422. A second decision cannot overwrite the first.
- [ ] Approve $1,000.00 and call `POST /pay` with that amount. It returns 200 and records exactly one simulated payment. Verify the limit applies to the payout even when the amount claimed is higher.
- [ ] Approve $1,000.01. The response shows Approved and Waiting for sign-off. A direct `POST /pay` for $1,000.01 returns 403. Trying $1,000.00 instead also fails. Reloading shows the original approval and no payment.
- [ ] `GET /api/handlers` lists the three handlers. `POST /sign-off` with an eligible handler ID records who signed and when. An unknown handler cannot sign. The separate `POST /pay` now accepts the exact approved amount and returns Decided.
- [ ] `npm run check:python` passes with tests for missing or mismatched amounts, payment before approval, declines, referrals and repeated requests. No rejected call creates a payment or changes the decision.

## Phase 3 — Give handlers a working dashboard

Replace the health screen with a React queue and claim detail view using strict TypeScript and the existing Vite API proxy. Put the decision, payout and next action beside the evidence. A single **Sign off and pay** action submits the selected handler, then requests payment. If an authorized payment fails, let the handler retry it without repeating the decision or sign-off.

- [ ] `npm run check:ts` passes with Vitest coverage of loading, empty and error states, claim selection, action visibility and payment retry. Replace the health-only browser test with a queue smoke test. `npm run e2e` passes.
- [ ] In Playwright MCP, open `http://localhost:5173/`. Verify all 25 rows in queue order with ID, customer, claim type, amount and a text status. Open CLM-1001 and check dates, location, story, item amounts, document contents, trip, travelers, plan, add-ons and history against the API.
- [ ] Use the API to stage the $3,750.00 approval on CLM-1003 in a test database. In the browser, verify the reason, policy section, calculation and unpaid status. Select Dana Whitfield and sign off. Refresh and verify Decided, the handler name and one $3,750.00 payment. Other claims remain unchanged.
- [ ] Inspect the queue and detail at wide and narrow widths in light and dark modes. Check the fonts, palette, rounded panels and text contrast against [BRAND.md](BRAND.md). Verify keyboard navigation, readable documents, visible focus and US dollar formatting.

## Phase 4 — Work one claim and show progress live

Keep `run(claim_id, thread_id)` and LangChain’s `create_agent`. Fetch the instructions, case file and wording over HTTP for each run. Give the model the evidence and ask for a structured decision. The runner submits it and calls the separate payment operation only when the backend permits it. The agent has no sign-off tool or direct file or database access.

Record short, ordered activity entries through the API as work happens. Poll the queue and selected claim so handlers can follow a run without refreshing. Show observable actions and results, never private model reasoning.

- [ ] `GET /api/instructions` returns the exact instructions used by the agent. They cover eligibility, exclusions and referral for missing evidence or judgment. They follow section 10 by applying item limits, other payments, the deductible and the benefit maximum in order. In Playwright MCP, open Instructions and compare the read-only text with the response. There is no edit operation.
- [ ] Stub-model tests capture the inputs and verify the story, documents, policy, plan, history, wording and instructions reach the run. Check the thread ID, the default `openai/gpt-6-luna` with low reasoning effort, and a `MODEL_NAME` override through OpenRouter.
- [ ] Script approve, decline and refer responses. Each saved decision shows a two- or three-sentence explanation and relevant policy section. An approval includes the calculation. For CLM-1001, a scripted $420.00 approval cites section 3 and pays once. For CLM-1003, a scripted $3,750.00 approval stops before payment.
- [ ] Run a delayed stub and inspect the open claim in Playwright MCP. See In progress and the completed reading steps before the decision exists. Verify that the decision and payment or hold appear in order without reloading. Switch claims and back to verify that activity stays with its claim.
- [ ] `npm run check:python` and `npm run check:ts` pass. A failed run before a decision records the failure and returns the claim to Waiting. A payment failure preserves the approval and never causes a second decision.

## Phase 5 — Run the queue and verify the pilot

Add the module entry point around the same single-claim runner. Take one ordered snapshot of waiting IDs and use a fresh thread for each. This keeps a failed claim from looping and lets handlers sign off while the agent continues.

- [ ] Exercise both CLI paths with an injected stub and a temporary database. `uv run -m agent CLM-1001` reports CLM-1001, Approved and $420.00 for the scripted case. The other 24 claims stay waiting. An unknown ID reports an error and exits nonzero.
- [ ] `uv run -m agent` processes the remaining waiting claims once in order, skipping in-progress, held and decided claims. Verify distinct thread IDs, one result per claim and a clear message when none are waiting. Rerunning creates no duplicate payments.
- [ ] `npm run e2e` exercises the dashboard against an isolated backend with scripted decisions. Cover all four queue states, all three outcomes, live updates, the blocked payment and handler release. Run twice without changing the developer’s database or contacting a model.
- [ ] In Playwright MCP, follow a complete run from the queue through the activity log to sign-off. Refresh after a backend restart and confirm the decision, activity and payment survive.
- [ ] Update [STATUS.md](STATUS.md) with setup, `OPENROUTER_API_KEY`, optional `MODEL_NAME`, `npm run dev`, both CLI commands, dashboard URL, sign-off steps and checks. Distinguish stub verification from measuring real decision accuracy.
- [ ] Run `npm run check` from the root. Formatting, lint, types, Python and TypeScript tests pass with both coverage thresholds at 80% or higher, and Playwright passes. Report the results.

## Implementation routine

For each phase, add tests with the change, verify every checkbox, mark the results here, update [STATUS.md](STATUS.md) and commit with the hooks enabled. Keep scripts Windows-compatible and use stub models for every test. Follow [PROCESS.md](PROCESS.md) throughout.
