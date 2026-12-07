"use client";

import { invoiceEscrowAbi } from "@aevum-kit/aevum";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { decodeEventLog, isAddress, parseUnits, type Hash, type Hex } from "viem";
import { useAccount, useConfig } from "wagmi";
import { simulateContract, waitForTransactionReceipt, writeContract } from "wagmi/actions";
import { useToken } from "@/components/useToken";
import { explain } from "@/lib/errors";
import { useNetwork } from "@/lib/network";
import { short } from "@/lib/order";

interface MilestoneRow {
  amount: string;
  delayHours: string;
}

const emptyRow = (): MilestoneRow => ({ amount: "", delayHours: "24" });

export default function NewInvoicePage() {
  const { net } = useNetwork();
  const appChain = net.chain;
  const escrowAddress = net.escrow;
  const config = useConfig();
  const router = useRouter();
  const { address, isConnected, chainId } = useAccount();
  const onChain = isConnected && chainId === appChain.id;
  const token = useToken();

  const [arbiter, setArbiter] = useState("");
  const [rows, setRows] = useState<MilestoneRow[]>([emptyRow(), emptyRow()]);
  const [expiryDays, setExpiryDays] = useState("7");
  const [memo, setMemo] = useState("");
  const [phase, setPhase] = useState<"idle" | "working" | "error">("idle");
  const [error, setError] = useState<string | null>(null);

  const total = rows.reduce((sum, r) => {
    try {
      return r.amount.trim() ? sum + Number(r.amount) : sum;
    } catch {
      return sum;
    }
  }, 0);
  const valid =
    isAddress(arbiter) &&
    arbiter.toLowerCase() !== address?.toLowerCase() &&
    rows.length >= 1 &&
    rows.length <= 10 &&
    rows.every((r) => {
      const a = Number(r.amount);
      const d = Number(r.delayHours);
      return Number.isFinite(a) && a > 0 && Number.isFinite(d) && d >= 0;
    }) &&
    Number(expiryDays) > 0;

  function setRow(i: number, patch: Partial<MilestoneRow>) {
    setRows((rs) => rs.map((r, j) => (j === i ? { ...r, ...patch } : r)));
  }

  async function onCreate() {
    if (!escrowAddress || !address || !valid) return;
    setError(null);
    setPhase("working");
    try {
      const now = Math.floor(Date.now() / 1000);
      const milestones = rows.map((r) => ({
        amount: parseUnits(r.amount.trim(), token.decimals),
        releaseAfter: BigInt(now + Math.round(Number(r.delayHours) * 3600)),
      }));
      const expiresAt = BigInt(now + Math.round(Number(expiryDays) * 86400));
      const { request } = await simulateContract(config, {
        account: address,
        address: escrowAddress,
        abi: invoiceEscrowAbi,
        functionName: "createInvoice",
        args: [arbiter as Hex, milestones, expiresAt, memo.trim()],
        chainId: appChain.id,
      });
      const hash = await writeContract(config, request);
      const receipt = await waitForTransactionReceipt(config, { hash, chainId: appChain.id });
      if (receipt.status !== "success") throw new Error("The transaction reverted on chain. Nothing was created.");
      // The new invoice id is in the InvoiceCreated event of this receipt.
      let invoiceId: Hex | null = null;
      for (const log of receipt.logs) {
        try {
          const decoded = decodeEventLog({
            abi: invoiceEscrowAbi,
            data: log.data,
            topics: log.topics,
          });
          if (decoded.eventName === "InvoiceCreated") {
            invoiceId = decoded.args.invoiceId as Hex;
            break;
          }
        } catch {
          // Not our event; keep looking.
        }
      }
      if (!invoiceId) throw new Error("Created, but the invoice id could not be read from the receipt. Find it on the Invoices page.");
      router.push(`/invoices/${invoiceId}`);
    } catch (e) {
      setError(explain(e));
      setPhase("error");
    } finally {
      setPhase((p) => (p === "working" ? "idle" : p));
    }
  }

  const busy = phase === "working";

  return (
    <main className="shell">
      <div className="page-head">
        <div>
          <p className="eyebrow">Invoice Escrow · create</p>
          <h1>Create an invoice</h1>
          <p className="lede">
            You are the merchant. The buyer funds the full total once; each milestone releases to you when the buyer confirms it, or
            automatically after its release time. A dispute freezes only that milestone until the arbiter decides.
          </p>
        </div>
      </div>

      {!escrowAddress ? (
        <div className="card empty">
          No InvoiceEscrow configured for {net.label}. Set <code>NEXT_PUBLIC_ESCROW_{net.key.toUpperCase()}</code> in{" "}
          <code>web/.env.local</code>.
        </div>
      ) : (
        <div className="row">
          <section className="card stack" aria-label="Invoice details" style={{ flex: "1.3 1 420px" }}>
            <div className="field">
              <label htmlFor="arbiter">Arbiter address</label>
              <input
                id="arbiter"
                className="mono"
                placeholder="0x…"
                value={arbiter}
                disabled={busy}
                onChange={(e) => setArbiter(e.target.value.trim())}
              />
              <p className="fine">
                Shown to the buyer before they pay. The arbiter can only release to you or refund the buyer — never to itself.
              </p>
            </div>

            <div className="field">
              <label htmlFor="memo">Memo</label>
              <input id="memo" placeholder="e.g. Website build — design + launch" value={memo} disabled={busy} onChange={(e) => setMemo(e.target.value)} />
            </div>

            <div className="field">
              <label htmlFor="expiry">Payment deadline (days from now)</label>
              <input id="expiry" type="number" min={1} step={1} value={expiryDays} disabled={busy} onChange={(e) => setExpiryDays(e.target.value)} />
              <p className="fine">After this, the invoice can no longer be paid. Unpaid invoices cost nothing.</p>
            </div>

            <div>
              <div className="check-top" style={{ alignItems: "baseline", marginBottom: 8 }}>
                <h2 style={{ margin: 0 }}>Milestones</h2>
                <span className="mono" style={{ color: "var(--text-muted)", fontSize: 13 }}>
                  Total {total.toFixed(2)} {token.symbol}
                </span>
              </div>
              {rows.map((r, i) => (
                <div key={i} style={{ display: "flex", gap: 10, marginBottom: 10 }}>
                  <div className="field" style={{ flex: "1 1 140px", margin: 0 }}>
                    <label htmlFor={`amount-${i}`}>Milestone {i + 1} · amount ({token.symbol})</label>
                    <input
                      id={`amount-${i}`}
                      type="number"
                      min={0}
                      step="any"
                      placeholder="30.00"
                      value={r.amount}
                      disabled={busy}
                      onChange={(e) => setRow(i, { amount: e.target.value })}
                    />
                  </div>
                  <div className="field" style={{ flex: "1 1 140px", margin: 0 }}>
                    <label htmlFor={`delay-${i}`}>Auto-release after (hours)</label>
                    <input
                      id={`delay-${i}`}
                      type="number"
                      min={0}
                      step="any"
                      value={r.delayHours}
                      disabled={busy}
                      onChange={(e) => setRow(i, { delayHours: e.target.value })}
                    />
                  </div>
                  {rows.length > 1 && (
                    <button
                      type="button"
                      className="btn secondary small"
                      style={{ alignSelf: "flex-end" }}
                      disabled={busy}
                      onClick={() => setRows((rs) => rs.filter((_, j) => j !== i))}
                    >
                      Remove
                    </button>
                  )}
                </div>
              ))}
              {rows.length < 10 && (
                <button type="button" className="btn secondary small" disabled={busy} onClick={() => setRows((rs) => [...rs, emptyRow()])}>
                  + Add milestone
                </button>
              )}
              <p className="fine" style={{ marginTop: 8 }}>
                One milestone is a normal invoice: the whole amount releases on confirmation or after the delay.
              </p>
            </div>

            {error && (
              <div className="notice bad" role="alert">
                <strong>Couldn&apos;t create the invoice</strong>
                <span>{error}</span>
              </div>
            )}

            <button type="button" className="btn big block" disabled={!onChain || !valid || busy} onClick={onCreate}>
              {!isConnected
                ? "Connect a wallet to create"
                : !onChain
                  ? "Switch network to create"
                  : busy
                    ? "Check your wallet…"
                    : `Create invoice · ${total.toFixed(2)} ${token.symbol}`}
            </button>
            <p className="fine">Creating costs only gas. No funds move until a buyer pays.</p>
          </section>

          <section className="card stack" aria-label="How it works" style={{ flex: "1 1 340px" }}>
            <h2>How the escrow protects both sides</h2>
            <ol className="checklist">
              <li>
                <strong>Buyer funds once, in full.</strong> The amount must equal the invoice total exactly — a wrong amount reverts.
              </li>
              <li>
                <strong>You get paid per milestone.</strong> Buyer confirms delivery, or the milestone auto-releases after its delay.
              </li>
              <li>
                <strong>Disputes freeze one milestone.</strong> The buyer disputes before release; the arbiter pays you or refunds the
                buyer.
              </li>
              <li>
                <strong>Silent arbiter? 14 days.</strong> After that, anyone can trigger a refund to the buyer.
              </li>
              <li>
                <strong>Pause never traps money.</strong> An emergency pause only blocks new invoices — releases and refunds keep working.
              </li>
            </ol>
            <dl className="kv" style={{ fontSize: 13 }}>
              <dt>Escrow contract</dt>
              <dd>{short(escrowAddress)}</dd>
              <dt>Token</dt>
              <dd>
                {token.symbol} · {token.decimals} decimals
              </dd>
              <dt>Your address</dt>
              <dd>{address ? short(address) : "—"}</dd>
            </dl>
          </section>
        </div>
      )}
    </main>
  );
}
