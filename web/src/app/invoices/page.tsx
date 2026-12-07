"use client";

import { getLogsChunked, invoiceEscrowAbi, txUrl } from "@aevum-kit/aevum";
import { useQuery } from "@tanstack/react-query";
import Link from "next/link";
import { useState } from "react";
import { formatUnits, getAbiItem, type PublicClient } from "viem";
import { useAccount, usePublicClient } from "wagmi";
import { useToken } from "@/components/useToken";
import { invoiceLabel } from "@/lib/invoice";
import { useNetwork } from "@/lib/network";
import { short } from "@/lib/order";

const WINDOWS = [
  { blocks: 1_000n, label: "Last 1k blocks" },
  { blocks: 5_000n, label: "Last 5k blocks" },
  { blocks: 20_000n, label: "Last 20k blocks" },
];

export default function InvoicesPage() {
  const { net } = useNetwork();
  const appChain = net.chain;
  const escrowAddress = net.escrow;
  const deployBlock = net.deployBlock;
  const hasExplorer = net.hasExplorer;
  const client = usePublicClient({ chainId: appChain.id }) as PublicClient | undefined;
  const { address } = useAccount();
  const token = useToken();
  const [windowSize, setWindowSize] = useState(5_000n);
  const [onlyMine, setOnlyMine] = useState(false);
  const [progress, setProgress] = useState(0);

  const logs = useQuery({
    queryKey: ["invoice-created-logs", appChain.id, escrowAddress, windowSize.toString(), onlyMine ? address : null],
    enabled: Boolean(client && escrowAddress),
    queryFn: async () => {
      const head = await client!.getBlockNumber();
      let from = head > windowSize ? head - windowSize + 1n : 0n;
      if (deployBlock !== undefined && deployBlock > from) from = deployBlock;
      setProgress(0);
      const result = await getLogsChunked(client!, {
        address: escrowAddress!,
        event: getAbiItem({ abi: invoiceEscrowAbi, name: "InvoiceCreated" }),
        args: onlyMine && address ? { merchant: address } : undefined,
        fromBlock: from,
        toBlock: head,
        onProgress: (done, total) => setProgress(total ? Number((done * 100n) / total) : 100),
      });
      return { from, head, items: [...result].reverse() };
    },
  });

  return (
    <main className="shell">
      <div className="page-head">
        <div>
          <p className="eyebrow">Invoice Escrow</p>
          <h1>Invoices</h1>
          <p className="lede">
            Every <code>InvoiceCreated</code> event from your InvoiceEscrow. Open one to fund it, confirm milestones, or settle a dispute.
          </p>
        </div>
        <Link href="/invoices/new" className="btn big">
          + Create invoice
        </Link>
      </div>

      {!escrowAddress ? (
        <div className="card empty">
          No InvoiceEscrow configured for {net.label}. Deploy it with <code>make deploy-escrow-fork</code> (or{" "}
          <code>make deploy-escrow-aevum</code>), then set <code>NEXT_PUBLIC_ESCROW_{net.key.toUpperCase()}</code> in{" "}
          <code>web/.env.local</code>.
        </div>
      ) : (
        <section className="card flush">
          <div style={{ display: "flex", flexWrap: "wrap", gap: 10, alignItems: "center", padding: "16px 20px", borderBottom: "1px solid var(--line)" }}>
            {WINDOWS.map((w) => (
              <button
                key={w.label}
                type="button"
                className={`btn small ${windowSize === w.blocks ? "" : "secondary"}`}
                aria-pressed={windowSize === w.blocks}
                onClick={() => setWindowSize(w.blocks)}
              >
                {w.label}
              </button>
            ))}
            <label style={{ display: "inline-flex", gap: 8, alignItems: "center", marginLeft: "auto", fontSize: 14, color: "var(--text-muted)" }}>
              <input type="checkbox" checked={onlyMine} disabled={!address} onChange={(e) => setOnlyMine(e.target.checked)} />
              Only invoices I created
            </label>
          </div>

          {logs.isFetching && (
            <div style={{ padding: "16px 20px" }} aria-live="polite">
              <div className="progress" role="progressbar" aria-valuenow={progress} aria-valuemin={0} aria-valuemax={100}>
                <span style={{ width: `${progress}%` }} />
              </div>
              <p className="fine" style={{ marginTop: 8 }}>
                Scanning {windowSize.toLocaleString("en-US")} blocks, 1,000 at a time… {progress}%
              </p>
            </div>
          )}

          {logs.error && <p className="empty">Couldn&apos;t read events: {(logs.error as Error).message}</p>}

          {logs.data && logs.data.items.length === 0 && !logs.isFetching && (
            <p className="empty">
              No invoices in blocks {logs.data.from.toString()}–{logs.data.head.toString()}.{" "}
              <Link href="/invoices/new">Create the first one</Link>.
            </p>
          )}

          {logs.data && logs.data.items.length > 0 && (
            <div className="table-wrap">
              <table className="data">
                <thead>
                  <tr>
                    <th>Invoice</th>
                    <th>Merchant</th>
                    <th>Arbiter</th>
                    <th className="right">Total</th>
                    <th>Memo</th>
                    <th className="right">Block</th>
                    <th>Links</th>
                  </tr>
                </thead>
                <tbody>
                  {logs.data.items.map((l) => (
                    <tr key={`${l.transactionHash}-${l.logIndex}`}>
                      <td className="mono">
                        <Link href={`/invoices/${l.args.invoiceId}`}>{l.args.invoiceId ? invoiceLabel(l.args.invoiceId) : "—"}</Link>
                      </td>
                      <td className="mono">{short(l.args.merchant ?? "")}</td>
                      <td className="mono">{short(l.args.arbiter ?? "")}</td>
                      <td className="right num">
                        {formatUnits(l.args.totalAmount ?? 0n, token.decimals)} {token.symbol}
                      </td>
                      <td>{l.args.memo ?? ""}</td>
                      <td className="right num">{l.blockNumber?.toString()}</td>
                      <td style={{ display: "flex", gap: 14 }}>
                        <Link href={`/invoices/${l.args.invoiceId}`}>Open</Link>
                        {hasExplorer && l.transactionHash && (
                          <a href={txUrl(l.transactionHash)} target="_blank" rel="noreferrer">
                            Tx
                          </a>
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      )}
    </main>
  );
}
