"use client";

import {
  authorizationWindow,
  checkoutTypedData,
  erc20Abi,
  getLogsChunked,
  invoiceEscrowAbi,
  txUrl,
  type Invoice,
} from "@aevum-kit/aevum";
import { useQuery } from "@tanstack/react-query";
import Link from "next/link";
import { useParams } from "next/navigation";
import { useEffect, useState } from "react";
import { formatUnits, getAbiItem, type Hash, type Hex, type PublicClient } from "viem";
import { useAccount, useConfig, usePublicClient, useReadContract } from "wagmi";
import { readContract, signTypedData, simulateContract, waitForTransactionReceipt, writeContract } from "wagmi/actions";
import { useToken } from "@/components/useToken";
import { explain } from "@/lib/errors";
import { countdownLabel, invoiceLabel, releaseLabel, statusHint, statusLabel } from "@/lib/invoice";
import { useNetwork } from "@/lib/network";
import { short } from "@/lib/order";

type Mode = "gasless" | "standard";
type Phase = "idle" | "working" | "done" | "error";

const DISPUTE_TIMEOUT_DAYS = 14;

export default function InvoiceDetailPage() {
  const params = useParams();
  const invoiceId = (Array.isArray(params.invoiceId) ? params.invoiceId[0] : params.invoiceId) as Hex;
  const validId = typeof invoiceId === "string" && invoiceId.length === 66 && invoiceId.startsWith("0x");

  const { net } = useNetwork();
  const appChain = net.chain;
  const escrowAddress = net.escrow;
  const hasExplorer = net.hasExplorer;
  const config = useConfig();
  const { address, isConnected, chainId } = useAccount();
  const onChain = isConnected && chainId === appChain.id;
  const token = useToken();
  const client = usePublicClient({ chainId: appChain.id }) as PublicClient | undefined;

  const [nowSec, setNowSec] = useState(() => Math.floor(Date.now() / 1000));
  useEffect(() => {
    const t = setInterval(() => setNowSec(Math.floor(Date.now() / 1000)), 30_000);
    return () => clearInterval(t);
  }, []);

  const invoiceQuery = useReadContract({
    address: escrowAddress,
    abi: invoiceEscrowAbi,
    functionName: "invoiceOf",
    args: validId && escrowAddress ? [invoiceId] : undefined,
    chainId: appChain.id,
    query: { enabled: Boolean(validId && escrowAddress), refetchInterval: 15_000 },
  });
  const invoice = invoiceQuery.data as Invoice | undefined;

  const [mode, setMode] = useState<Mode>("gasless");
  const [phase, setPhase] = useState<Phase>("idle");
  const [error, setError] = useState<string | null>(null);
  const [txHash, setTxHash] = useState<Hash | null>(null);
  const [action, setAction] = useState<string | null>(null);
  const [disputeReason, setDisputeReason] = useState<Record<number, string>>({});

  const relay = useQuery({
    queryKey: ["relay-status", appChain.id],
    queryFn: async () =>
      (await fetch(`/api/relay?chainId=${appChain.id}`)).json() as Promise<{ enabled: boolean; escrowEnabled: boolean; relayer: string | null }>,
  });
  const gaslessAvailable = relay.data?.escrowEnabled ?? false;
  useEffect(() => {
    if (relay.data) setMode(relay.data.escrowEnabled ? "gasless" : "standard");
  }, [relay.data]);

  const balance = useReadContract({
    address: token.address,
    abi: erc20Abi,
    functionName: "balanceOf",
    args: address ? [address] : undefined,
    chainId: appChain.id,
    query: { enabled: onChain && Boolean(token.address) },
  });

  // Milestone activity: releases, refunds and disputes for this invoice.
  const activity = useQuery({
    queryKey: ["invoice-activity", appChain.id, escrowAddress, invoiceId],
    enabled: Boolean(client && escrowAddress && validId),
    queryFn: async () => {
      const head = await client!.getBlockNumber();
      const from = net.deployBlock ?? (head > 20_000n ? head - 20_000n : 0n);
      const events = [
        { name: "InvoicePaid", item: getAbiItem({ abi: invoiceEscrowAbi, name: "InvoicePaid" }) },
        { name: "MilestoneReleased", item: getAbiItem({ abi: invoiceEscrowAbi, name: "MilestoneReleased" }) },
        { name: "MilestoneRefunded", item: getAbiItem({ abi: invoiceEscrowAbi, name: "MilestoneRefunded" }) },
        { name: "DisputeOpened", item: getAbiItem({ abi: invoiceEscrowAbi, name: "DisputeOpened" }) },
        { name: "DisputeResolved", item: getAbiItem({ abi: invoiceEscrowAbi, name: "DisputeResolved" }) },
        { name: "InvoiceCancelled", item: getAbiItem({ abi: invoiceEscrowAbi, name: "InvoiceCancelled" }) },
      ];
      const out: { name: string; block: bigint; tx: Hash | undefined; text: string }[] = [];
      for (const e of events) {
        const logs = (await getLogsChunked(client!, {
          address: escrowAddress!,
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          event: e.item as any,
          args: { invoiceId },
          fromBlock: from,
          toBlock: head,
        })) as unknown as { args: Record<string, unknown>; blockNumber: bigint | null; transactionHash: Hash | null }[];
        for (const l of logs) {
          const a = l.args as Record<string, unknown>;
          const amount = typeof a.amount === "bigint" ? ` · ${formatUnits(a.amount, token.decimals)} ${token.symbol}` : "";
          const index = typeof a.index === "bigint" ? ` #${a.index + 1n}` : "";
          const text =
            e.name === "InvoicePaid"
              ? `Paid by ${short(String(a.payer ?? ""))}${amount}`
              : e.name === "MilestoneReleased"
                ? `Milestone${index} released to ${short(String(a.to ?? ""))}${amount}`
                : e.name === "MilestoneRefunded"
                  ? `Milestone${index} refunded to ${short(String(a.to ?? ""))}${amount}`
                  : e.name === "DisputeOpened"
                    ? `Dispute opened on milestone${index} by ${short(String(a.by ?? ""))}`
                    : e.name === "DisputeResolved"
                      ? `Dispute on milestone${index} resolved — ${a.releasedToMerchant ? "paid to merchant" : "refunded to buyer"}`
                      : `Invoice cancelled`;
          out.push({ name: e.name, block: l.blockNumber ?? 0n, tx: l.transactionHash ?? undefined, text });
        }
      }
      return out.sort((x, y) => (y.block > x.block ? 1 : y.block < x.block ? -1 : 0));
    },
  });

  const isMerchant = invoice && address && invoice.merchant.toLowerCase() === address.toLowerCase();
  const isPayer = invoice && address && invoice.payer.toLowerCase() === address.toLowerCase();
  const isArbiter = invoice && address && invoice.arbiter.toLowerCase() === address.toLowerCase();
  const amount = invoice?.totalAmount ?? 0n;
  const enoughBalance = balance.data === undefined || balance.data >= amount;
  const busy = phase === "working";

  async function runAction(label: string, fn: () => Promise<Hash | void>) {
    if (!escrowAddress) return;
    setError(null);
    setAction(label);
    setPhase("working");
    try {
      const hash = await fn();
      if (hash) {
        setTxHash(hash);
        const receipt = await waitForTransactionReceipt(config, { hash, chainId: appChain.id });
        if (receipt.status !== "success") throw new Error("The transaction reverted on chain. Nothing changed.");
      }
      setPhase("done");
      await invoiceQuery.refetch();
      await activity.refetch();
      balance.refetch();
    } catch (e) {
      setError(explain(e));
      setPhase("error");
    } finally {
      setAction(null);
    }
  }

  async function callEscrow(functionName: "confirmMilestone" | "releaseMilestone" | "resolveDisputeTimeout", args: [Hex, bigint]): Promise<Hash>;
  async function callEscrow(functionName: "openDispute", args: [Hex, bigint, string]): Promise<Hash>;
  async function callEscrow(functionName: "resolveDispute", args: [Hex, bigint, boolean]): Promise<Hash>;
  async function callEscrow(functionName: "cancelInvoice", args: [Hex]): Promise<Hash>;
  async function callEscrow(functionName: string, args: unknown[]): Promise<Hash> {
    if (!address || !escrowAddress) throw new Error("Connect your wallet first.");
    const { request } = await simulateContract(config, {
      account: address,
      address: escrowAddress,
      abi: invoiceEscrowAbi,
      functionName: functionName as never,
      args: args as never,
      chainId: appChain.id,
    });
    return writeContract(config, request);
  }

  async function payGasless(): Promise<Hash> {
    if (!address || !escrowAddress || !token.address) throw new Error("Connect your wallet first.");
    const paid = await readContract(config, { address: escrowAddress, abi: invoiceEscrowAbi, functionName: "isPaid", args: [invoiceId], chainId: appChain.id });
    if (paid) throw new Error("This invoice is already paid.");
    const nonce = await readContract(config, { address: escrowAddress, abi: invoiceEscrowAbi, functionName: "authorizationNonce", args: [invoiceId], chainId: appChain.id });
    const { validAfter, validBefore } = authorizationWindow(600);
    const signature = await signTypedData(config, {
      account: address,
      ...checkoutTypedData(appChain.id, token.address, { from: address, to: escrowAddress, value: amount, validAfter, validBefore, nonce }),
    });
    const res = await fetch("/api/relay", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        chainId: appChain.id,
        invoiceId,
        from: address,
        amount: amount.toString(),
        validAfter: validAfter.toString(),
        validBefore: validBefore.toString(),
        signature,
      }),
    });
    const data = (await res.json()) as { hash?: Hash; error?: string };
    if (!res.ok || !data.hash) throw new Error(data.error ?? "The relayer didn't accept the payment.");
    return data.hash;
  }

  async function payStandard(): Promise<Hash> {
    if (!address || !escrowAddress || !token.address) throw new Error("Connect your wallet first.");
    const paid = await readContract(config, { address: escrowAddress, abi: invoiceEscrowAbi, functionName: "isPaid", args: [invoiceId], chainId: appChain.id });
    if (paid) throw new Error("This invoice is already paid.");
    const allowance = await readContract(config, { address: token.address, abi: erc20Abi, functionName: "allowance", args: [address, escrowAddress], chainId: appChain.id });
    if (allowance < amount) {
      const approveHash = await writeContract(config, { address: token.address, abi: erc20Abi, functionName: "approve", args: [escrowAddress, amount], chainId: appChain.id });
      await waitForTransactionReceipt(config, { hash: approveHash, chainId: appChain.id });
    }
    const { request } = await simulateContract(config, { account: address, address: escrowAddress, abi: invoiceEscrowAbi, functionName: "pay", args: [invoiceId, amount], chainId: appChain.id });
    return writeContract(config, request);
  }

  async function onPay() {
    await runAction(mode === "gasless" ? "Paying (gasless)…" : "Paying…", () => (mode === "gasless" ? payGasless() : payStandard()));
  }

  if (!validId) {
    return (
      <main className="shell">
        <div className="card empty">That invoice id doesn&apos;t look right. Copy the link from the invoice list.</div>
      </main>
    );
  }

  return (
    <main className="shell">
      <div className="page-head">
        <div>
          <p className="eyebrow">Invoice Escrow · {invoiceLabel(invoiceId)}</p>
          <h1>{invoice?.memo ? invoice.memo : "Invoice"}</h1>
          <p className="lede">
            {invoice ? statusHint(invoice.status) : "Loading the invoice from the chain…"}
            {invoice && invoice.status === 0 ? ` Payment deadline: ${countdownLabel(invoice.expiresAt, nowSec)}.` : ""}
          </p>
        </div>
        {invoice && (
          <div className="score" aria-live="polite">
            <span className="score-num" style={{ fontSize: 22 }}>
              {statusLabel(invoice.status)}
            </span>
            <span style={{ fontSize: 13, fontWeight: 600 }}>{formatUnits(invoice.totalAmount, token.decimals)} {token.symbol} total</span>
          </div>
        )}
      </div>

      {!escrowAddress ? (
        <div className="card empty">
          No InvoiceEscrow configured for {net.label}. Set <code>NEXT_PUBLIC_ESCROW_{net.key.toUpperCase()}</code> in <code>web/.env.local</code>.
        </div>
      ) : invoiceQuery.isLoading ? (
        <div className="card empty">Reading the invoice…</div>
      ) : invoiceQuery.error || !invoice ? (
        <div className="card empty">
          Couldn&apos;t read this invoice on {net.label}: {invoiceQuery.error ? explain(invoiceQuery.error) : "not found"}. It may not exist on
          this network — check the network switcher at the top.
        </div>
      ) : (
        <div className="row">
          <section className="card stack" aria-label="Invoice" style={{ flex: "1 1 420px" }}>
            <dl className="kv" style={{ fontSize: 13 }}>
              <dt>Invoice id</dt>
              <dd className="mono">{short(invoiceId, 10, 8)}</dd>
              <dt>Merchant</dt>
              <dd className="mono">{short(invoice.merchant)}{isMerchant ? " · you" : ""}</dd>
              <dt>Buyer</dt>
              <dd className="mono">{invoice.payer === "0x0000000000000000000000000000000000000000" ? "not paid yet" : `${short(invoice.payer)}${isPayer ? " · you" : ""}`}</dd>
              <dt>Arbiter</dt>
              <dd className="mono">{short(invoice.arbiter)}{isArbiter ? " · you" : ""}</dd>
              <dt>Total</dt>
              <dd>
                {formatUnits(invoice.totalAmount, token.decimals)} {token.symbol}
              </dd>
              <dt>Created</dt>
              <dd>{new Date(Number(invoice.createdAt) * 1000).toLocaleString()}</dd>
              <dt>Pay by</dt>
              <dd>{new Date(Number(invoice.expiresAt) * 1000).toLocaleString()}</dd>
              <dt>Escrow</dt>
              <dd className="mono">{short(escrowAddress)}</dd>
            </dl>

            {invoice.status === 0 && isMerchant && (
              <button
                type="button"
                className="btn secondary"
                disabled={busy || !onChain}
                onClick={() => void runAction("Cancelling…", () => callEscrow("cancelInvoice", [invoiceId]))}
              >
                Cancel invoice (unpaid)
              </button>
            )}

            <h2 style={{ marginBottom: 4 }}>Milestones</h2>
            {invoice.milestones.map((m, i) => {
              const settled = m.released || m.refunded;
              const canRelease = !settled && !m.disputed && Number(m.releaseAfter) <= nowSec;
              const timedOut = m.disputed && nowSec > Number(m.disputeOpenedAt) + DISPUTE_TIMEOUT_DAYS * 86400;
              return (
                <div key={i} className="card" style={{ padding: 14 }}>
                  <div className="check-top" style={{ alignItems: "baseline" }}>
                    <strong>
                      Milestone {i + 1} · {formatUnits(m.amount, token.decimals)} {token.symbol}
                    </strong>
                    <span style={{ fontSize: 13, color: "var(--text-muted)" }}>
                      {m.released ? "Released to merchant" : m.refunded ? "Refunded to buyer" : m.disputed ? "Disputed — frozen" : releaseLabel(m.releaseAfter, nowSec)}
                    </span>
                  </div>
                  {!settled && (
                    <div style={{ display: "flex", flexWrap: "wrap", gap: 8, marginTop: 10 }}>
                      {isPayer && !m.disputed && (
                        <button
                          type="button"
                          className="btn small"
                          disabled={busy || !onChain}
                          onClick={() => void runAction("Confirming delivery…", () => callEscrow("confirmMilestone", [invoiceId, BigInt(i)]))}
                        >
                          Confirm delivery
                        </button>
                      )}
                      {canRelease && (
                        <button
                          type="button"
                          className="btn small secondary"
                          disabled={busy || !onChain}
                          onClick={() => void runAction("Releasing…", () => callEscrow("releaseMilestone", [invoiceId, BigInt(i)]))}
                        >
                          Release now
                        </button>
                      )}
                      {isPayer && !m.disputed && (
                        <input
                          placeholder="Dispute reason…"
                          value={disputeReason[i] ?? ""}
                          disabled={busy}
                          onChange={(e) => setDisputeReason((d) => ({ ...d, [i]: e.target.value }))}
                          style={{ flex: "1 1 160px" }}
                        />
                      )}
                      {isPayer && !m.disputed && (
                        <button
                          type="button"
                          className="btn small secondary"
                          disabled={busy || !onChain || !(disputeReason[i]?.trim())}
                          onClick={() =>
                            void runAction("Opening dispute…", () => callEscrow("openDispute", [invoiceId, BigInt(i), disputeReason[i].trim()]))
                          }
                        >
                          Open dispute
                        </button>
                      )}
                      {isArbiter && m.disputed && (
                        <>
                          <button
                            type="button"
                            className="btn small"
                            disabled={busy || !onChain}
                            onClick={() => void runAction("Resolving to merchant…", () => callEscrow("resolveDispute", [invoiceId, BigInt(i), true]))}
                          >
                            Pay merchant
                          </button>
                          <button
                            type="button"
                            className="btn small secondary"
                            disabled={busy || !onChain}
                            onClick={() => void runAction("Resolving to buyer…", () => callEscrow("resolveDispute", [invoiceId, BigInt(i), false]))}
                          >
                            Refund buyer
                          </button>
                        </>
                      )}
                      {m.disputed && timedOut && (
                        <button
                          type="button"
                          className="btn small secondary"
                          disabled={busy || !onChain}
                          onClick={() => void runAction("Refunding after timeout…", () => callEscrow("resolveDisputeTimeout", [invoiceId, BigInt(i)]))}
                        >
                          Refund (arbiter silent 14d)
                        </button>
                      )}
                    </div>
                  )}
                  {m.disputed && !timedOut && (
                    <p className="fine" style={{ marginTop: 8 }}>
                      Dispute opened {new Date(Number(m.disputeOpenedAt) * 1000).toLocaleString()}. If the arbiter stays silent for 14 days,
                      anyone can trigger a refund to the buyer.
                    </p>
                  )}
                </div>
              );
            })}

            <div>
              <h2 style={{ marginBottom: 4 }}>Activity</h2>
              {activity.isLoading ? (
                <p className="fine">Reading events…</p>
              ) : activity.error ? (
                <p className="fine">Couldn&apos;t read events: {explain(activity.error)}</p>
              ) : !activity.data?.length ? (
                <p className="fine">No on-chain activity for this invoice yet.</p>
              ) : (
                <div className="table-wrap">
                  <table className="data">
                    <tbody>
                      {activity.data.map((a, j) => (
                        <tr key={j}>
                          <td>{a.text}</td>
                          <td className="right num">#{a.block.toString()}</td>
                          <td>
                            {hasExplorer && a.tx ? (
                              <a href={txUrl(a.tx)} target="_blank" rel="noreferrer">
                                Tx
                              </a>
                            ) : a.tx ? (
                              <span className="mono">{short(a.tx)}</span>
                            ) : (
                              "—"
                            )}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </section>

          {invoice.status === 0 && (
            <section className="card stack" aria-label="Pay" style={{ flex: "1 1 340px" }}>
              <h2>Fund this invoice</h2>
              <p className="sub">
                Pay the <strong>exact total</strong> — {formatUnits(amount, token.decimals)} {token.symbol}. The money sits in escrow until
                milestones release; it never goes straight to the merchant.
              </p>
              <div className="modes" role="radiogroup" aria-label="Payment mode">
                {(
                  [
                    { id: "gasless", title: "Gasless", tag: "EIP-3009", desc: gaslessAvailable ? "Sign once. A relayer submits it. You need no tQDAY." : "Off: set RELAYER_PRIVATE_KEY in web/.env.local to enable." },
                    { id: "standard", title: "Standard", tag: "approve + pay", desc: "Two wallet transactions. You pay gas in tQDAY." },
                  ] as const
                ).map((m) => (
                  <button
                    key={m.id}
                    type="button"
                    role="radio"
                    className="mode"
                    aria-checked={mode === m.id}
                    disabled={busy || (m.id === "gasless" && !gaslessAvailable)}
                    onClick={() => {
                      setMode(m.id);
                      setPhase("idle");
                      setError(null);
                    }}
                  >
                    <span className="mode-top">
                      {m.title}
                      <span className="tag">{m.tag}</span>
                    </span>
                    <span className="mode-desc">{m.desc}</span>
                  </button>
                ))}
              </div>

              <dl className="kv" style={{ fontSize: 13 }}>
                <dt>Your balance</dt>
                <dd>{balance.data !== undefined ? `${formatUnits(balance.data, token.decimals)} ${token.symbol}` : "—"}</dd>
                <dt>Arbiter</dt>
                <dd className="mono">{short(invoice.arbiter)}</dd>
              </dl>

              {!enoughBalance && phase !== "done" && (
                <div className="notice warn" role="status">
                  <strong>Not enough {token.symbol}</strong>
                  <span>
                    This invoice needs {formatUnits(amount, token.decimals)} {token.symbol}. See the <Link href="/">Setup</Link> page for how to
                    get test tokens.
                  </span>
                </div>
              )}
              {error && (
                <div className="notice bad" role="alert">
                  <strong>That didn&apos;t go through</strong>
                  <span>{error}</span>
                </div>
              )}
              {phase === "done" && txHash && (
                <div className="notice good" role="status">
                  <div className="row-between">
                    <strong>Done — {action ?? "confirmed"}</strong>
                    {hasExplorer && (
                      <a href={txUrl(txHash)} target="_blank" rel="noreferrer">
                        Explorer
                      </a>
                    )}
                  </div>
                </div>
              )}
              {phase === "working" && action && <p className="fine">{action} Check your wallet if it asks.</p>}

              <button
                type="button"
                className="btn big block"
                disabled={!onChain || !escrowAddress || busy || !enoughBalance}
                onClick={() => void onPay()}
              >
                {!isConnected
                  ? "Connect a wallet to pay"
                  : !onChain
                    ? "Switch network to pay"
                    : busy
                      ? "Working…"
                      : mode === "gasless"
                        ? `Sign & fund ${formatUnits(amount, token.decimals)} ${token.symbol}`
                        : `Approve & fund ${formatUnits(amount, token.decimals)} ${token.symbol}`}
              </button>
              <p className="fine">
                {mode === "gasless"
                  ? "The signature is valid for 10 minutes, for this exact amount, and only for this invoice."
                  : "The approval is for the exact invoice total, never unlimited."}
              </p>
            </section>
          )}
        </div>
      )}
    </main>
  );
}
