import { parseAbi, type Address } from "viem";

/** tUSD8 on Aevum testnet: a USDC-style token (FiatTokenV2) with 6 decimals, EIP-2612 and EIP-3009. */
export const TUSD8_ADDRESS: Address = "0x456569838f1d43009A91ebA4263147Afd7233483";
export const TUSD8_DECIMALS = 6;

/** EIP-712 domain of tUSD8. MockUSD8 (local) uses the same name and version. */
export function tusd8Domain(chainId: number, verifyingContract: Address) {
  return { name: "tUSD8", version: "2", chainId, verifyingContract } as const;
}

export const erc20Abi = parseAbi([
  "function name() view returns (string)",
  "function symbol() view returns (string)",
  "function decimals() view returns (uint8)",
  "function balanceOf(address) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function approve(address spender, uint256 amount) returns (bool)",
  "function transfer(address to, uint256 amount) returns (bool)",
  "event Transfer(address indexed from, address indexed to, uint256 value)",
]);

export const eip3009Abi = parseAbi([
  "function authorizationState(address authorizer, bytes32 nonce) view returns (bool)",
  "function transferWithAuthorization(address from, address to, uint256 value, uint256 validAfter, uint256 validBefore, bytes32 nonce, uint8 v, bytes32 r, bytes32 s)",
  "function receiveWithAuthorization(address from, address to, uint256 value, uint256 validAfter, uint256 validBefore, bytes32 nonce, uint8 v, bytes32 r, bytes32 s)",
]);

/** ABI of contracts/src/Checkout.sol. */
export const checkoutAbi = parseAbi([
  "function token() view returns (address)",
  "function merchant() view returns (address)",
  "function pay(bytes32 orderId, uint256 amount)",
  "function payWithAuthorization(bytes32 orderId, address from, uint256 amount, uint256 validAfter, uint256 validBefore, uint8 v, bytes32 r, bytes32 s)",
  "function authorizationNonce(bytes32 orderId) view returns (bytes32)",
  "function isPaid(bytes32 orderId) view returns (bool)",
  "function paymentOf(bytes32 orderId) view returns ((address payer, uint64 paidAt, uint256 amount))",
  "event Paid(bytes32 indexed orderId, address indexed payer, uint256 amount)",
  "error AlreadyPaid(bytes32 orderId)",
  "error ZeroAmount()",
  "error ZeroAddress()",
]);

export type InvoiceStatus = 0 | 1 | 2 | 3 | 4 | 5;

export interface InvoiceMilestone {
  amount: bigint;
  releaseAfter: bigint;
  released: boolean;
  refunded: boolean;
  disputed: boolean;
  disputeOpenedAt: bigint;
}

export interface Invoice {
  merchant: Address;
  payer: Address;
  arbiter: Address;
  createdAt: bigint;
  expiresAt: bigint;
  totalAmount: bigint;
  status: InvoiceStatus;
  memo: string;
  milestones: readonly InvoiceMilestone[];
}

/** ABI of contracts/src/InvoiceEscrow.sol. */
export const invoiceEscrowAbi = parseAbi([
  "function token() view returns (address)",
  "function owner() view returns (address)",
  "function paused() view returns (bool)",
  "function DISPUTE_TIMEOUT() view returns (uint256)",
  "function createInvoice(address arbiter, (uint256 amount, uint64 releaseAfter)[] milestones, uint64 expiresAt, string memo) returns (bytes32)",
  "function cancelInvoice(bytes32 invoiceId)",
  "function pay(bytes32 invoiceId, uint256 amount)",
  "function payWithAuthorization(bytes32 invoiceId, address from, uint256 amount, uint256 validAfter, uint256 validBefore, uint8 v, bytes32 r, bytes32 s)",
  "function authorizationNonce(bytes32 invoiceId) view returns (bytes32)",
  "function confirmMilestone(bytes32 invoiceId, uint256 index)",
  "function releaseMilestone(bytes32 invoiceId, uint256 index)",
  "function openDispute(bytes32 invoiceId, uint256 index, string reason)",
  "function resolveDispute(bytes32 invoiceId, uint256 index, bool releaseToMerchant)",
  "function resolveDisputeTimeout(bytes32 invoiceId, uint256 index)",
  "function invoiceOf(bytes32 invoiceId) view returns ((address merchant, address payer, address arbiter, uint64 createdAt, uint64 expiresAt, uint256 totalAmount, uint8 status, string memo, (uint256 amount, uint64 releaseAfter, bool released, bool refunded, bool disputed, uint64 disputeOpenedAt)[] milestones))",
  "function statusOf(bytes32 invoiceId) view returns (uint8)",
  "function isPaid(bytes32 invoiceId) view returns (bool)",
  "function milestoneCount(bytes32 invoiceId) view returns (uint256)",
  "function milestoneOf(bytes32 invoiceId, uint256 index) view returns ((uint256 amount, uint64 releaseAfter, bool released, bool refunded, bool disputed, uint64 disputeOpenedAt))",
  "event InvoiceCreated(bytes32 indexed invoiceId, address indexed merchant, address indexed arbiter, uint256 totalAmount, uint64 expiresAt, string memo)",
  "event InvoicePaid(bytes32 indexed invoiceId, address indexed payer, uint256 amount)",
  "event MilestoneReleased(bytes32 indexed invoiceId, uint256 indexed index, address indexed to, uint256 amount)",
  "event MilestoneRefunded(bytes32 indexed invoiceId, uint256 indexed index, address indexed to, uint256 amount)",
  "event DisputeOpened(bytes32 indexed invoiceId, uint256 indexed index, address indexed by, string reason)",
  "event DisputeResolved(bytes32 indexed invoiceId, uint256 indexed index, address indexed resolvedBy, bool releasedToMerchant)",
  "event InvoiceCancelled(bytes32 indexed invoiceId, address indexed merchant)",
  "error WrongAmount(uint256 expected, uint256 actual)",
  "error WrongStatus(uint8 expected, uint8 actual)",
  "error NotPayer()",
  "error NotMerchant()",
  "error NotArbiter()",
  "error MilestoneSettled()",
  "error MilestoneDisputed()",
  "error MilestoneNotDisputed()",
  "error TooEarly(uint64 releaseAfter)",
  "error DisputeNotTimedOut()",
  "error Expired()",
  "error NotFound()",
  "error ZeroAmount()",
  "error ZeroAddress()",
]);
