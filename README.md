# Invoice Escrow — milestone escrow for invoices paid in tUSD8 on Aevum

> **Aevum Builder Challenge #1** · track: **Invoice Payments** · built on the
> [Aevum Starter Kit](https://github.com/qday-io/aevum-starter-kit) (MIT, PQA Labs).

Freelancers and small merchants on Aevum have two bad options today: ask the buyer to
pay everything up front (buyer takes all the risk), or work first and hope the invoice
gets paid (merchant takes all the risk). **Invoice Escrow** splits the risk per
milestone instead. The buyer funds the full invoice **once, into escrow**; each
milestone releases to the merchant when the buyer confirms delivery — or automatically
once its release time passes. If the work isn't delivered, the buyer disputes that one
milestone and a pre-agreed arbiter decides: pay the merchant or refund the buyer. If
the arbiter goes silent for 14 days, anyone can trigger a refund to the buyer.

This is not a Checkout clone: the money never goes straight to the merchant, every
invoice carries its own arbiter and expiry, and every state change is an on-chain
event with an audit trail.

> **Judging counts activity on Aevum.** All payments, releases and refunds happen on
> Aevum testnet (chain `44005`) — or on a local fork of it, while testnet tokens are
> unavailable. Nothing settles on another chain.

---

## Contents

- [How it works](#how-it-works)
- [Architecture](#architecture)
- [Quickstart (5 minutes, no funds needed)](#quickstart-5-minutes-no-funds-needed)
- [The demo, end to end](#the-demo-end-to-end)
- [Contract addresses](#contract-addresses)
- [Security properties](#security-properties)
- [Deploy to Aevum testnet](#deploy-to-aevum-testnet)
- [Deploy the web app](#deploy-the-web-app)
- [Project layout](#project-layout)
- [Commands](#commands)
- [Network details](#network-details)
- [Submitting your project](#submitting-your-project)
- [FAQ](#faq)
- [License & credits](#license--credits)

---

## How it works

A merchant creates an invoice with: an **arbiter** (chosen by the merchant, shown to
the buyer before they pay), a list of **milestones** (amount + earliest auto-release
time each), a **payment deadline** and a memo. The invoice id is
`keccak256(merchant, nonce, chainId)` — unique per chain, no collisions.

```
Created ──pay (exact total)──▶ Funded ──confirm / auto-release──▶ Completed
   │                              │  ▲                                ▲
   │ cancel                       │  │ dispute resolved               │ mixed
   ▼ (merchant, before pay)       ▼  │ to merchant                    │ released +
Cancelled                    Disputed─┘                               │ refunded
                                  │ arbiter refunds
                                  ▼
                               Refunded (all milestones refunded)
```

1. **Fund once, in full.** `pay` (approve + pay) or `payWithAuthorization`
   (EIP-3009, gasless via the relayer). The amount must equal the invoice total
   **exactly** — a wrong amount reverts (`WrongAmount`). One payment per invoice.
2. **Release per milestone.** The buyer confirms delivery (`confirmMilestone`), or
   anyone triggers the auto-release after `releaseAfter` (`releaseMilestone`).
3. **Dispute one milestone.** The buyer disputes before release
   (`openDispute`, with a reason). Only that milestone freezes; the rest keep moving.
4. **Arbiter decides.** `resolveDispute` pays the merchant **or** refunds the buyer.
   The arbiter can never send funds to itself or anyone else — the code only has
   those two destinations.
5. **Silent arbiter? 14 days.** After that, anyone can call
   `resolveDisputeTimeout` and the milestone refunds to the buyer by default.
6. **Emergency pause** (owner = deployer) only blocks *creating new* invoices. It
   never freezes money already in escrow — releases and refunds keep working.

A single-milestone invoice (1 milestone = full amount) runs through the same code
path, so it works as a plain "pay on delivery" invoice too.

---

## Architecture

```mermaid
flowchart LR
    subgraph Web["Next.js web app"]
        UI["Invoices pages\ncreate · detail · list"]
        Relay["/api/relay\nrelayer (gasless)"]
    end
    subgraph Chain["Aevum testnet · 44005"]
        Escrow["InvoiceEscrow.sol"]
        Token["tUSD8\n0x4565…3483"]
    end
    Buyer["Buyer wallet"] -->|approve + pay| Escrow
    Buyer -->|EIP-3009 sign| Relay
    Relay -->|payWithAuthorization| Escrow
    Escrow -->|safeTransfer| Token
    Escrow -->|release / refund| Merchant["Merchant"]
    Escrow -->|refund| Buyer
    UI -->|read invoiceOf + events| Escrow
```

| Piece | What it does |
|---|---|
| `contracts/src/InvoiceEscrow.sol` | The escrow. OpenZeppelin `ReentrancyGuard` + `SafeERC20` + `Ownable` + `Pausable`. Shanghai-safe (`evm_version = shanghai`, no Cancun opcodes, no transient storage). |
| `contracts/src/mocks/MockUSD8.sol` | Local stand-in for tUSD8 (same 6 decimals, EIP-712 domain `"tUSD8"` v`"2"`, EIP-3009). Local chains only. |
| `web/src/app/invoices/` | Create form, invoice list (from `InvoiceCreated` events, chunked ≤1,000-block reads), detail page (pay standard/gasless, confirm/release/dispute/resolve, activity feed). |
| `web/src/app/api/relay/route.ts` | Gasless relayer. Only `payWithAuthorization` to your InvoiceEscrow, only the invoice total read **on-chain**, only unpaid invoices, simulated first, rate-limited per IP/payer + daily cap. |
| `packages/aevum/` | Chain config, ABIs, EIP-3009 typed-data helpers, chunked log reader. |

---

## Quickstart (5 minutes, no funds needed)

You need [Node 22+](https://nodejs.org), [pnpm](https://pnpm.io/installation) and
[Foundry](https://book.getfoundry.sh/getting-started/installation) (`foundryup`).

```bash
git clone --recursive <this repo>
cd <this repo>
make install          # Solidity libs + JS packages
make check            # build, Shanghai opcode check, unit tests, fork tests, typecheck
```

Run the whole app against a **local copy of Aevum**, with the real tUSD8 and free test balances:

```bash
# terminal 1: local copy of Aevum testnet on 127.0.0.1:8555 (chain 440050)
make fork

# terminal 2: deploy InvoiceEscrow and give yourself test money
make deploy-escrow-fork                 # prints the InvoiceEscrow address
make deal TO=<your wallet address>      # 100 tUSD8 + 10 tQDAY, on the fork only

cp web/.env.example web/.env.local
#   NEXT_PUBLIC_NETWORKS=fork,aevum
#   NEXT_PUBLIC_ESCROW_FORK=<address from deploy-escrow-fork>
#   NEXT_PUBLIC_DEPLOY_BLOCK_FORK=<block from deploy-escrow-fork>
#   RELAYER_PRIVATE_KEY=<a test key>   (optional: enables gasless mode)
make dev                                # http://localhost:3000
```

Use the **Local fork / Aevum testnet** switcher in the app's header. The first time you
pick the fork, your wallet offers to add "Aevum fork (local)" as a new network; after
that, switching is one click and your real testnet network stays untouched.

> **Note:** `next dev` / `next build` use Turbopack by default in Next 16. Turbopack
> cannot resolve `next/font/google` in this repo
> (`Can't resolve '@vercel/turbopack-next/internal/font/google/font'`, both dev and
> production build), a pre-existing kit issue, so `web/package.json` pins both scripts
> to `--webpack`. Webpack builds and serves fine.

---

## The demo, end to end

The full demo runs on the fork with the real tUSD8 — see
[`docs/ONCHAIN-EVIDENCE.md`](docs/ONCHAIN-EVIDENCE.md) for every tx hash and gas
figure, and [`docs/DEMO-SCRIPT.md`](docs/DEMO-SCRIPT.md) for the 3–5 minute Demo Day
walkthrough.

```bash
# with `make fork` running and the escrow deployed:
ESCROW=<address> bash tools/demo-fork.sh
```

What it proves, in order:

| Step | Result |
|---|---|
| Invoice A (30 + 70 tUSD8): create → pay exact total → buyer confirms milestone 0 | Merchant receives 30; escrow holds 70 |
| Wrong-amount pay (49.999999 vs 50) | Reverts `WrongAmount(50000000, 49999999)` |
| Time warp +2h, anyone calls `releaseMilestone(1)` | Merchant receives 70; invoice **Completed** |
| Invoice B (50): pay → buyer disputes → arbiter refunds | Invoice **Refunded**; buyer made whole |
| Invoice C (25): gasless `payWithAuthorization` (EIP-3009, relayer submits) | Invoice **Funded**; buyer paid no gas |

Unit tests: 46 passed (all transitions + all reverts). Fork tests against the real
tUSD8: 6 passed. `make check` green.

---

## Contract addresses

| Network | InvoiceEscrow | Token | Deploy tx |
|---|---|---|---|
| Aevum testnet (44005) | **TBD — no testnet tokens yet** | tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483` | — |
| Local fork (440050) | `0x200c2010ba06bb1A9730995f389299f7db3966fa` | tUSD8 (real, forked) | `0xfd1e3180ffac3073bb8cce9a723a90c8a1ebe17ac01bbe0cd209463922e3c93d` (block 4,931,170, gas 1,913,401) |

**Why testnet is TBD:** the web faucet only pays addresses that already hold ETH/USDT/USDC
on Ethereum mainnet — verified 7 Dec 2026 ~15:03 WIB via the faucet's own eligibility
endpoint (`/gasapi/eligibility` → `{"eligible":false}` for the burner, and also for
shiin.ai and the vAPI wallet, all of which hold no mainnet ETH/USDT/USDC). The faucet's
tUSD8 endpoint additionally rejects non-browser requests and needs a browser bot-check.
The remaining path is the Discord `/faucet` (1 tQDAY + 5 tUSD8, once per account),
which needs a Discord account — see `~/workspace/project-hunt/aevum-faucet-instructions-20261207.md`.
Deploying to testnet is blocked on that, not on the code: `make deploy-escrow-aevum ACCOUNT=<keystore>`
is ready, the small-scale testnet demo is scripted in `tools/demo-testnet.sh`
(+ `contracts/script/GaslessPayTestnet.s.sol` for the gasless step), and the fork
deployment above is byte-identical code against the real tUSD8.

**Deployed from:** this repo, commit `e315afe` (https://github.com/shin9-source/aevum-invoice-escrow).
The fork deployment above corresponds to this tree.

**Verification:** contract verification on `explorer-test.qday.info` is not available yet
(kit-documented). Verify by matching the deployed bytecode against a local build:
`forge build` then compare `cast code <address>` with `contracts/out/InvoiceEscrow.sol/InvoiceEscrow.json`.

---

## Security properties

- **Exact-amount payment.** `pay` / `payWithAuthorization` revert unless `amount == totalAmount`.
  The app never trusts `isPaid` without the amount.
- **Arbiter can't steal.** `resolveDispute` only ever pays `merchant` or `payer`. There is no
  code path that sends escrowed funds anywhere else. Covered by
  `test_arbiterCannotStealFunds`.
- **Dispute timeout defaults to the buyer.** 14 days of arbiter silence → anyone can refund.
- **Pause never traps money.** Pause blocks `createInvoice` only; releases/refunds keep working.
  Covered by `test_pause_blocksCreateOnly`.
- **Reentrancy.** Every fund-moving function is `nonReentrant`, and state is marked before each
  external transfer (checks-effects-interactions). tUSD8 is a plain ERC20 with no transfer hooks.
- **Gasless signatures are bound.** The EIP-3009 nonce is `authorizationNonce(invoiceId)`, so a
  signature funds exactly one invoice, for exactly its total, within its validity window.
  The relayer re-checks the total **on-chain** before submitting.
- **Single-milestone fallback.** A 1-milestone invoice uses the same code path as multi-milestone
  ones (tested: `test_singleMilestone_fullFlow`, `test_singleMilestone_autoRelease`).

Known limits: the arbiter is chosen by the merchant, so a merchant who picks a colluding
arbiter can win disputes — the UI shows the arbiter to the buyer before they pay, and the
buyer should only fund invoices whose arbiter they trust. A future version could add
arbiter allow-lists or multi-arbiter voting. The relayer's in-memory rate limits are
per-process (see the note at the top of `web/src/app/api/relay/route.ts`).

---

## Deploy to Aevum testnet

```bash
# needs tQDAY for gas: Discord /faucet <address> (1 tQDAY + 5 tUSD8, once)
cast wallet import deployer --interactive   # once
make deploy-escrow-aevum ACCOUNT=deployer  # prints the InvoiceEscrow address
```

Then set `NEXT_PUBLIC_ESCROW_AEVUM` (+ `NEXT_PUBLIC_DEPLOY_BLOCK_AEVUM`) in
`web/.env.local` and redeploy the web app. Legacy transactions (`--legacy`) are used:
Aevum is Shanghai, ~1 gwei.

---

## Deploy the web app

```bash
cp web/.env.example web/.env.local   # fill in NEXT_PUBLIC_ESCROW_AEVUM etc.
cd web && pnpm build && pnpm start   # or deploy to Vercel (see below)
```

Docker image (build + run the web app):

```bash
docker build -t invoice-escrow .
docker run -p 3000:3000 --env-file web/.env.local invoice-escrow
```

> `pnpm build` (webpack — see the note above) passes and `pnpm start` serves the app
> (smoke-tested). `docker build` itself has **not** been run — Docker was not installed
> on the build VM (`docker: command not found`). Rebuild the image + smoke-test it
> before submitting it to DoraHacks.

Vercel: import the repo, set the same env vars in the project settings, deploy. The
relayer's in-memory limits are per serverless instance — move them to a shared store
(Redis/Upstash) before relying on them in production (see the note at the top of
`web/src/app/api/relay/route.ts`).

---

## Project layout

```
contracts/
  src/InvoiceEscrow.sol          # the escrow (new)
  src/Checkout.sol               # starter-kit checkout (kept, still demoed)
  src/mocks/MockUSD8.sol         # local tUSD8 stand-in
  test/InvoiceEscrow.t.sol       # 35 unit tests (MockUSD8)
  test/fork/InvoiceEscrowFork.t.sol  # 3 fork tests (real tUSD8)
  script/DeployInvoiceEscrow.s.sol   # deploy escrow (anvil / fork / Aevum)
  script/GaslessPay.s.sol        # gasless-pay one invoice (forge-signed EIP-3009)
  script/SignInvoice.s.sol       # build an EIP-3009 signature without submitting
web/src/app/
  invoices/                      # list · new · [invoiceId] detail (new)
  api/relay/route.ts             # gasless relayer (checkout + escrow)
  checkout/ activity/ receipts/  # starter-kit pages (kept)
packages/aevum/src/              # chain config, ABIs (incl. invoiceEscrowAbi), EIP-3009, chunked logs
tools/demo-fork.sh               # scripted fork demo (cast + forge, prints tx hashes + gas)
docs/
  ONCHAIN-EVIDENCE.md            # every demo tx hash + gas (fork; testnet TBD)
  DEMO-SCRIPT.md                 # Demo Day walkthrough (3–5 min)
Dockerfile                       # build + run the web app
```

---

## Commands

| Command | What it does |
|---|---|
| `make install` | Solidity libs + JS packages |
| `make check` | build + Shanghai check + unit tests + fork tests + typecheck |
| `make build` / `make test` / `make test-fork` | parts of `check` |
| `make fork` | local copy of Aevum on :8555 (chain 440050) |
| `make anvil` | empty local chain on :8545 (chain 31337) |
| `make deploy-escrow-fork` | deploy InvoiceEscrow to `make fork` |
| `make deploy-escrow-local` | deploy InvoiceEscrow (+ MockUSD8) to `make anvil` |
| `make deploy-escrow-aevum ACCOUNT=…` | deploy InvoiceEscrow to Aevum testnet |
| `make deal TO=… [AMOUNT=100]` | give an address tUSD8 + 10 tQDAY (fork only) |
| `make dev` | web app on http://localhost:3000 |

---

## Network details

| | Aevum testnet | Local fork |
|---|---|---|
| Chain ID | 44005 | 440050 |
| RPC | https://rpc-test.qday.info | http://127.0.0.1:8555 |
| Explorer | https://explorer-test.qday.info | — |
| Native gas | tQDAY, ~1 gwei | tQDAY (fork copy) |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` (6 dec, EIP-2612 + EIP-3009, domain `"tUSD8"` v`"2"`) | same contract, forked state |
| EVM | Shanghai — compile with `evm_version = shanghai`. Cancun opcodes (MCOPY, transient storage) deploy, then fail on chain. | same |
| `eth_getLogs` | max 1,000 blocks per call — use `getLogsChunked` | same |
| Transactions | legacy (type 0) | legacy |
| WebSocket | none — poll over HTTPS | — |

Get test tokens: the web faucet (`faucet.qday.info`) only pays addresses holding
ETH/USDT/USDC on Ethereum mainnet; otherwise use Discord `/faucet <address>`
(1 tQDAY + 5 tUSD8, once per account). On a fork, `make deal` mints test balances
with no funds needed.

---

## Submitting your project

Submit at **dorahacks.io/hackathon/qday** before **11 Dec 2026, 08:00 UTC (15:00 WIB)**.
The submission needs: (1) this public GitHub repo, (2) proof of Aevum integration
(contract addresses + demo txs in `docs/ONCHAIN-EVIDENCE.md`), (3) live deployment /
demo / Docker image, (4) this documentation. Judging is 12–14 Dec; Demo Day is
15 Dec 06:00 UTC — the top 5 present live for 3–5 minutes (a recording can't replace it).

---

## FAQ

**Why escrow instead of direct payment?** Direct payment trusts one side completely.
Escrow trusts neither side completely: the merchant is paid per delivered milestone,
the buyer can freeze a disputed milestone, and a silent arbiter defaults to a refund.

**What if the buyer never confirms and never disputes?** The milestone auto-releases
after `releaseAfter`. The merchant sets that delay when creating the invoice, and the
buyer sees it before paying.

**What if the merchant never delivers?** The buyer disputes before release; the arbiter
refunds. If the arbiter never answers, the 14-day timeout refunds.

**Can the merchant cancel after being paid?** No — `cancelInvoice` only works before
payment. After payment, only milestones and disputes move the money.

**Does gasless mode need tQDAY?** No — the buyer only signs. The relayer pays the gas.
Standard mode needs tQDAY for approve + pay.

**Why is there still a Checkout in the repo?** It is the starter kit's example, kept
working (its tests and page still pass). Invoice Escrow is the entry; Checkout is the
reference implementation the escrow's payment pattern is based on.

---

## License & credits

MIT — see [LICENSE](LICENSE). Based on the **Aevum Starter Kit** (MIT, PQA Labs,
https://github.com/qday-io/aevum-starter-kit); the kit's contracts, web plumbing and
relayer rails are kept and credited in [NOTICE.md](NOTICE.md). InvoiceEscrow,
its tests, the invoice pages and the escrow relayer path are new work for this challenge.
