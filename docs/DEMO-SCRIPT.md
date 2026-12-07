# Demo Day script — Invoice Escrow (3–5 minutes)

Audience: Aevum Builder Challenge judges, Demo Day 15 Dec 2026, 06:00 UTC.
Presenter shows the **live web app** (fork or testnet — whichever is live that day)
with the contract calls visible. Times are upper bounds; the whole arc fits in 4 minutes.

## Setup (before the call)

- `make fork` running (or Aevum testnet, once deployed) + InvoiceEscrow deployed.
- Web app running at `http://localhost:3000` (or the deployed URL), network switcher
  on the right network, wallet connected with test tUSD8.
- Two browser windows or two wallet accounts ready: **merchant** and **buyer**.
  (One account can play both roles, but two makes the trust story obvious.)
- `docs/ONCHAIN-EVIDENCE.md` open in a second tab for tx hashes if asked.

## 0:00–0:30 — The problem (30s)

> "Today a freelancer either gets paid everything up front — the buyer takes all the
> risk — or works first and hopes — the merchant takes all the risk. Invoice Escrow
> splits the risk per milestone: the buyer funds once into escrow, each milestone
> releases on delivery, and a dispute freezes one milestone until an arbiter decides."

Show the Invoices page. Point at the three states the demo will hit: Created →
Funded → Completed / Refunded.

## 0:30–1:30 — Create + fund (60s)

1. **Merchant** — "Create invoice": arbiter = the second account, milestones
   `30 tUSD8` (auto-release +1h) and `70 tUSD8` (auto-release +2h), expiry 7 days,
   memo "Website build".
2. Show the created invoice: **total 100 tUSD8, arbiter visible before payment**.
   "The buyer sees exactly who decides disputes before paying a cent."
3. **Buyer** — open the invoice, "Sign & fund 100 tUSD8" (gasless).
   "The buyer only signs. The relayer submits it — no tQDAY needed."
4. Invoice flips to **Funded**. "The money is in escrow now. Not with the merchant,
   not with the buyer."

## 1:30–2:30 — Milestones + dispute (60s)

1. **Buyer** — "Confirm delivery" on milestone 1. Merchant balance +30 on screen.
   "One click, one milestone, no new transaction from the merchant."
2. Switch to a second invoice (pre-made): **Buyer** — "Open dispute" on its only
   milestone, reason "Logo not delivered". Status flips to **Disputed**.
   "Only that milestone freezes. The rest of the invoice keeps moving."
3. **Arbiter** — "Refund buyer". Buyer made whole, invoice **Refunded**.
   "The arbiter can only pick merchant or buyer — it can never pay itself. That's
   in the contract, not in a promise."

## 2:30–3:30 — The safety nets (60s)

Rapid-fire, one line each, with the code/tests behind them:

- **Wrong amount?** "Paying 49.999999 against a 50 total reverts — `WrongAmount`.
  The contract never trusts `isPaid` without the amount." (Show the revert from
  `docs/ONCHAIN-EVIDENCE.md`.)
- **Buyer disappears?** "Milestones auto-release after their delay — anyone can
  trigger it. The merchant isn't hostage to a silent buyer."
- **Arbiter disappears?** "14 days of silence and anyone can trigger a refund to
  the buyer. The default sides with the buyer."
- **Emergency pause?** "It only blocks *new* invoices. Money already in escrow
  keeps moving — releases and refunds are never frozen."
- **One milestone?** "A single-milestone invoice is a plain pay-on-delivery invoice
  through the same code path."

## 3:30–4:00 — Close (30s)

> "46 unit tests, 6 fork tests against the real tUSD8, `make check` green, every
> demo transaction on-chain in `docs/ONCHAIN-EVIDENCE.md`. The contract is
> `InvoiceEscrow` on Aevum testnet — the repo has the deploy, the demo script, and
> the Docker image. Questions?"

## If something fails live

| Failure | Fallback (say it out loud, then do it) |
|---|---|
| Wallet won't connect / wrong network | "The header switcher adds the network — one click." Use the Setup page checks to show what's missing. |
| Gasless relay is off (no relayer key) | Switch to **Standard** mode: approve + pay. Same escrow, same guarantees, buyer pays gas. |
| A tx reverts on stage | Read the revert out loud (`WrongAmount`, `TooEarly`, `MilestoneDisputed`) — each one *is* the safety feature working. Then continue with the next step. |
| Fork/testnet RPC is slow | Fall back to `docs/ONCHAIN-EVIDENCE.md`: every tx hash + gas figure is already recorded; narrate from the table while the network catches up. |
| The app won't load at all | Demo from the terminal: `ESCROW=<addr> bash tools/demo-fork.sh` runs the whole arc (create → pay → confirm → auto-release → dispute → refund → gasless) with hashes printed live. |
| Demo Day is on testnet but the deploy isn't live yet | Say so plainly: testnet deploy is blocked on faucet tokens (Discord `/faucet` needs a Discord account); the fork deployment is byte-identical code against the real tUSD8, and the testnet deploy command (`make deploy-escrow-aevum`) is in the README. |

## After the demo

- Link the repo + `docs/ONCHAIN-EVIDENCE.md` in chat.
- If asked for the testnet address and it is still TBD, give the fork address and
  the reason (faucet access), not a guess.
