import type { Hex } from "viem";
import type { InvoiceStatus } from "@aevum-kit/aevum";

export const INVOICE_STATUSES: { id: InvoiceStatus; label: string; hint: string }[] = [
  { id: 0, label: "Created", hint: "Waiting for the buyer to fund it in full." },
  { id: 1, label: "Funded", hint: "Paid in full. Milestones release as they are confirmed or time out." },
  { id: 2, label: "Disputed", hint: "At least one milestone is frozen until the arbiter decides." },
  { id: 3, label: "Completed", hint: "Every milestone is settled." },
  { id: 4, label: "Refunded", hint: "Every milestone was refunded to the buyer." },
  { id: 5, label: "Cancelled", hint: "The merchant cancelled it before anyone paid." },
];

export function statusLabel(status: number): string {
  return INVOICE_STATUSES[status]?.label ?? `Status ${status}`;
}

export function statusHint(status: number): string {
  return INVOICE_STATUSES[status]?.hint ?? "";
}

/** Short, human-friendly label for a bytes32 invoice id. */
export function invoiceLabel(invoiceId: Hex): string {
  return `#${invoiceId.slice(2, 6).toUpperCase()}-${invoiceId.slice(-4).toUpperCase()}`;
}

/** "2d 3h left" / "expired 1h ago" for a unix timestamp (seconds). */
export function countdownLabel(expiresAt: bigint, nowSec: number): string {
  const diff = Number(expiresAt) - nowSec;
  const abs = Math.abs(diff);
  const days = Math.floor(abs / 86400);
  const hours = Math.floor((abs % 86400) / 3600);
  const mins = Math.floor((abs % 3600) / 60);
  const parts = [
    days ? `${days}d` : "",
    hours || days ? `${hours}h` : "",
    `${mins}m`,
  ]
    .filter(Boolean)
    .join(" ");
  return diff >= 0 ? `${parts} left` : `expired ${parts} ago`;
}

/** "in 2d" / "now" / "3h ago" for a releaseAfter timestamp. */
export function releaseLabel(releaseAfter: bigint, nowSec: number): string {
  const diff = Number(releaseAfter) - nowSec;
  if (diff <= 0) return "releasable now";
  const days = Math.floor(diff / 86400);
  const hours = Math.floor((diff % 86400) / 3600);
  const mins = Math.floor((diff % 3600) / 60);
  if (days) return `in ${days}d ${hours}h`;
  if (hours) return `in ${hours}h ${mins}m`;
  return `in ${mins}m`;
}
