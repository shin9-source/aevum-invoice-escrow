# On-chain evidence

All transactions below are on a **local fork of Aevum testnet** (chain `440050`,
`make fork`, RPC `http://127.0.0.1:8555`), against the **real tUSD8**
`0x456569838f1d43009A91ebA4263147Afd7233483` in forked state. Nothing here is a
unit test or a mock: every tx was broadcast to the fork and confirmed.

Fork state is ephemeral by design (a new `make fork` starts from current testnet
state). Reproduce everything with `ESCROW=<address> bash tools/demo-fork.sh`
after `make fork` + `make deploy-escrow-fork` + `make deal`.

## Actors (anvil public test accounts — local fork only)

| Role | Address |
|---|---|
| Merchant | `0x70997970C51812dc3A010C7d01b50e0d17dc79C8` (anvil #1) |
| Buyer | `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266` (anvil #0) |
| Arbiter | `0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC` (anvil #2) |
| Relayer | `0x90F79bf6EB2c4f870365E785982E1f101E93b906` (anvil #3) |
| Deployer | throwaway random address per deploy (no key exists) |

The buyer was dealt 1,000 tUSD8 (`make deal`). The merchant's balance includes a
pre-existing forked testnet balance (~9,027.2 tUSD8); only the *deltas* below are
from this demo.

## Deployment

| Item | Value |
|---|---|
| InvoiceEscrow | `0x200c2010ba06bb1A9730995f389299f7db3966fa` |
| Deploy tx | `0xfd1e3180ffac3073bb8cce9a723a90c8a1ebe17ac01bbe0cd209463922e3c93d` |
| Deploy block | 4,931,170 |
| Deploy gas | 1,913,401 |
| Token | tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals) |
| Deployed from | this repo, commit `e315afe` (https://github.com/shin9-source/aevum-invoice-escrow) |

## Demo run — 5 Dec 2026 (script: `tools/demo-fork.sh`)

### Invoice A — `0xa20bbfa7cd94951d9916350c4e9d20b1ac060cd6904fdca2034fb2feda84ce71`
Milestones: 30 tUSD8 (auto-release +1h) + 70 tUSD8 (auto-release +2h). Expiry +7d.
Memo: "Demo A: website build".

| Step | Tx hash | Block | Gas | Result |
|---|---|---|---|---|
| createInvoice | `0xd87b0ec1360272de5f3d71a55488a7977292118b48c6a2593fa2354de0e3c371` | 4,931,643 | 279,450 | Created, total 100 tUSD8 |
| approve (buyer → escrow, 100) | `0xde2fa13dea7851d6537300d49644c64113109f13cb18406849772ba616c3f7f3` | — | 55,580 | ok |
| pay (exact total) | `0xf81634ba8d5796b7452cb2a781cda051a18acd91eb3a82bb1e957e9d21c6f341` | 4,931,645 | 122,300 | Funded; escrow holds 100 |
| confirmMilestone(0) | `0x5e3fb8bd995e732f2fb3829a7753f2e45256282567d5544b11b210d5636c6c6a` | 4,931,646 | 74,619 | Merchant +30; escrow 70 |
| releaseMilestone(1) after +2h warp, by relayer | `0x125b5552d7877e82efdd7320e326b7c05f651b4511b5baa2a7ca524081ede853` | 4,931,648 | 71,047 | Merchant +70; status **Completed** |

### Wrong-amount guard — Invoice B
`pay` with 49.999999 tUSD8 against a 50 total reverts:
`WrongAmount(50000000, 49999999)` (custom error `0x312b0033`). No tx was mined.

### Invoice B — `0x55becb308f9827202a5066e3b7748f56b77ed3876367c533aa9a95b4472422e7`
Milestones: 50 tUSD8. Memo: "Demo B: disputed logo".

| Step | Tx hash | Block | Gas | Result |
|---|---|---|---|---|
| createInvoice | `0xfa0b05683ce74cacfd41e30f5424b243f2d70ee8234db19bab2ad25106d19f76` | 4,931,649 | 216,419 | Created, total 50 |
| approve (buyer → escrow, 50) | `0x9df2d119c25b2abbc7bd3d9b2bd59f18b54ffca2012ee8c012407e6aa0b3f2ef` | — | 55,592 | ok |
| pay | `0x7e2e3b228087b8d29250681087a7af15218c0dbe5b864f921aa3fe489cde9725` | 4,931,651 | 122,312 | Funded |
| openDispute(0, "Logo not delivered") | `0xad9a6d05723c246f3bc04e8eee9f5371ce4721e9463a46bc5604a9bd141835e1` | 4,931,652 | 43,351 | Status **Disputed** |
| resolveDispute(0, refund) by arbiter | `0xfa42ac4950381ae8983365839d92c175773f142335cc9770e9838d0afd24cde3` | 4,931,653 | 74,803 | Buyer +50; status **Refunded** |

### Invoice C — `0x4372013e3029e2bb3b75500a8251ff14051cd862df83c5e20da4265cc3e7878b`
Milestones: 25 tUSD8. Memo: "Demo C: gasless". Gasless `payWithAuthorization`
(EIP-3009, buyer signed, relayer submitted; buyer paid no gas).

| Step | Tx hash | Block | Gas | Result |
|---|---|---|---|---|
| createInvoice | `0x75172ffdf6d6eafe9694aa8e8f594b08a0735f3218048ac607a96aba0dbaab7c` | 4,931,654 | 216,347 | Created, total 25 |
| payWithAuthorization (relayer) | `0x3387ec6c3752a3dab2bbc8aee29667591ecc9833bcad7127607dbd4155479a02` | 4,931,655 | 161,961 | Status **Funded**; escrow +25 |

Final balances after A+B+C: buyer 875 tUSD8 (1,000 − 100 − 50 + 50 refund − 25),
merchant 9,127.2 tUSD8 (9,027.2 pre-existing + 100), escrow 25 tUSD8 (invoice C,
still funded — its milestone was left open on purpose).

## Web relayer test — Invoice E (same fork, same escrow)

Invoice E — `0xa20bbfa7cd94951d9916350c4e9d20b1ac060cd6904fdca2034fb2feda84ce71`
(note: same id as Invoice A — the merchant nonce restarted on the fresh fork;
different escrow, different fork run). Milestones: 10 tUSD8. Memo: "Demo E: relay test".

| Step | Tx hash | Block | Gas | Result |
|---|---|---|---|---|
| createInvoice | `0x1fa566bf19022d3c3182b9f337baf21dd986aa9fde7bcb1ac7adbfe8454390cf` | 4,931,171 | 233,471 | Created, total 10 |
| `POST /api/relay` (EIP-3009 via the web relayer) | `0x9cef8bc2738dc1d82aecbbab8bf78eb4d84aa5f97d6947e8acdfa19d152db414` | 4,931,172 | 161,937 | Status **Funded**; escrow +10 |

Negative test: the same route with amount `19999999` against a fresh 20 tUSD8
invoice F (`0x55becb308f9827202a5066e3b7748f56b77ed3876367c533aa9a95b4472422e7`,
created in `0x2091eb3e1006c0ab05a0b584266be86130c5fb64a6b0a1f95f7b0bd856e1cc12`,
block 4,931,173, gas 216,479) returns
`{"error":"The amount doesn't match this invoice's total."}` — no tx is sent.

`GET /api/relay?chainId=440050` returns
`{"enabled":false,"escrowEnabled":true,"relayer":"0x90F79bf6EB2c4f870365E785982E1f101E93b906"}`
(`enabled` is the Checkout flag; no Checkout is configured on the fork.)

## Repeat run (first fork, now replaced)

The same demo was run once before on an earlier fork (escrow
`0x898a7EE47A430439D4a341E800d7a65E9fb0E3A1`, deploy tx
`0x40d9245824cdbbe94dcc3c47b1768d08839b582b676c7e8a80192ddcebf029b7`,
block 4,930,423, gas 1,921,081) with identical invoice ids and identical outcomes
(A Completed, B Refunded, C Funded). That fork died when the VM was replaced; the
run above is the current, reproducible one.

## Testnet (44005) — TBD (blocked on faucet, not on code)

No testnet transactions yet. Status 7 Dec 2026 ~15:05 WIB:

- **Web faucet VERIFIED ineligible for this wallet.** The faucet's own endpoint
  `GET /gasapi/eligibility?address=0x4bB6…Bb38` returns `{"eligible":false}` — the
  recipient must hold ≥ 0.0001 ETH or ≥ 1 USDT/USDC on Ethereum mainnet, and the
  burner holds none (shiin.ai and the vAPI wallet were checked too: also ineligible).
  The tUSD8 drip endpoint (`POST /api/tusd8/<address>`) rejects non-browser requests
  ("Request origin rejected") and needs a browser bot-check (Turnstile/reCAPTCHA).
  On-chain re-check after the attempt: burner tQDAY 0, tUSD8 0.
- **Remaining path: Discord `/faucet`** (1 tQDAY + 5 tUSD8, once per Discord account)
  — needs the user's Discord from their phone. Exact steps:
  `~/workspace/project-hunt/aevum-faucet-instructions-20261207.md`.
- **Repo is public:** https://github.com/shin9-source/aevum-invoice-escrow
  (commit `e315afe`). `make check` green 7 Dec 2026 (46 unit + 6 fork + typecheck).
- **Ready to run the moment tokens land:** `make deploy-escrow-aevum ACCOUNT=<keystore>`,
  then the small-scale demo in `tools/demo-testnet.sh` (Invoice A 2+2, B 1 with
  dispute→refund, C 1 gasless via `contracts/script/GaslessPayTestnet.s.sol`).
  This section will be filled with the testnet deploy tx + demo txs once tokens are available.

## Test results (`make check`, 5 Dec 2026)

- Build + Shanghai opcode check: pass (6 bytecode blobs checked: Shanghai-safe)
- Unit tests (MockUSD8): **46 passed, 0 failed** (35 InvoiceEscrow + 11 Checkout)
- Fork tests (real tUSD8): **6 passed, 0 failed** (3 InvoiceEscrow + 3 Checkout)
- Typecheck (`pnpm -r typecheck`): pass (web + examples)
