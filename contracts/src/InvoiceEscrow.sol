// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @notice EIP-3009 (USDC-style) signed transfers. tUSD8 on Aevum implements this.
interface IERC3009 {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

/// @title InvoiceEscrow
/// @notice Milestone escrow for invoices paid in tUSD8 on Aevum.
///
/// A merchant creates an invoice with a list of milestones (amount + earliest
/// release time each), an arbiter they choose, and an expiry. The buyer funds the
/// whole invoice once, in full, into this contract. Each milestone is then released
/// to the merchant either when the buyer confirms delivery, or automatically once
/// its `releaseAfter` time has passed. If the buyer disputes a milestone before it
/// is released, the funds freeze until the arbiter decides: pay the merchant or
/// refund the buyer. If the arbiter stays silent for 14 days, anyone can trigger
/// a refund to the buyer. The arbiter can never redirect funds to itself or to
/// any third address — only merchant or payer.
///
/// Payment works two ways (same pattern as the starter kit's Checkout):
///   1. `pay`: the buyer approves this contract, then calls `pay` (buyer pays gas).
///   2. `payWithAuthorization`: the buyer signs an EIP-3009 message off-chain and
///      anyone (a relayer, the merchant) submits it. The buyer needs no native gas.
///
/// The contract never decides the price: `pay`/`payWithAuthorization` require the
/// amount to equal the invoice total exactly, and the app must show the buyer the
/// invoice (merchant, arbiter, milestones, expiry) before they pay.
///
/// Emergency pause (owner = deployer) only blocks creating NEW invoices. It never
/// freezes releases or refunds of money already in escrow.
contract InvoiceEscrow is ReentrancyGuard, Ownable, Pausable {
    using SafeERC20 for IERC20;

    enum Status {
        Created, // invoice exists, not yet funded
        Funded, // paid in full, milestones pending
        Disputed, // at least one milestone is under dispute
        Completed, // every milestone released (or released + refunded mix)
        Refunded, // every milestone refunded to the payer
        Cancelled // merchant cancelled before payment
    }

    struct Milestone {
        uint256 amount;
        uint64 releaseAfter;
        bool released;
        bool refunded;
        bool disputed;
        uint64 disputeOpenedAt;
    }

    struct Invoice {
        address merchant;
        address payer;
        address arbiter;
        uint64 createdAt;
        uint64 expiresAt;
        uint256 totalAmount;
        Status status;
        string memo;
        Milestone[] milestones;
    }

    struct MilestoneInput {
        uint256 amount;
        uint64 releaseAfter;
    }

    /// @notice Arbiter silence window: after this long an open dispute refunds the buyer.
    uint256 public constant DISPUTE_TIMEOUT = 14 days;
    uint256 public constant MAX_MILESTONES = 10;

    IERC20 public immutable token;

    uint256 private _nonce;
    mapping(bytes32 invoiceId => Invoice) private _invoices;

    event InvoiceCreated(
        bytes32 indexed invoiceId,
        address indexed merchant,
        address indexed arbiter,
        uint256 totalAmount,
        uint64 expiresAt,
        string memo
    );
    event InvoicePaid(bytes32 indexed invoiceId, address indexed payer, uint256 amount);
    event MilestoneReleased(bytes32 indexed invoiceId, uint256 indexed index, address indexed to, uint256 amount);
    event MilestoneRefunded(bytes32 indexed invoiceId, uint256 indexed index, address indexed to, uint256 amount);
    event DisputeOpened(bytes32 indexed invoiceId, uint256 indexed index, address indexed by, string reason);
    event DisputeResolved(
        bytes32 indexed invoiceId, uint256 indexed index, address indexed resolvedBy, bool releasedToMerchant
    );
    event InvoiceCancelled(bytes32 indexed invoiceId, address indexed merchant);

    error ZeroAddress();
    error ZeroAmount();
    error NoMilestones();
    error TooManyMilestones();
    error Expired();
    error NotExpired();
    error NotFound();
    error WrongStatus(Status expected, Status actual);
    error WrongAmount(uint256 expected, uint256 actual);
    error NotPayer();
    error NotMerchant();
    error NotArbiter();
    error MilestoneSettled();
    error MilestoneNotDisputed();
    error MilestoneDisputed();
    error TooEarly(uint64 releaseAfter);
    error DisputeNotTimedOut();

    constructor(IERC20 token_) Ownable(msg.sender) {
        if (address(token_) == address(0)) revert ZeroAddress();
        token = token_;
    }

    // ---------- create ----------

    /// @notice Create an invoice. The caller is the merchant (payee).
    /// @dev `invoiceId` = keccak256(merchant, nonce, chainId): unique per chain, no collisions.
    function createInvoice(address arbiter, MilestoneInput[] calldata milestones, uint64 expiresAt, string calldata memo)
        external
        whenNotPaused
        returns (bytes32 invoiceId)
    {
        if (arbiter == address(0)) revert ZeroAddress();
        if (milestones.length == 0) revert NoMilestones();
        if (milestones.length > MAX_MILESTONES) revert TooManyMilestones();
        if (expiresAt <= block.timestamp) revert Expired();

        uint256 total;
        for (uint256 i = 0; i < milestones.length; i++) {
            if (milestones[i].amount == 0) revert ZeroAmount();
            total += milestones[i].amount;
        }

        invoiceId = keccak256(abi.encode(msg.sender, _nonce++, block.chainid));
        Invoice storage inv = _invoices[invoiceId];
        inv.merchant = msg.sender;
        inv.arbiter = arbiter;
        inv.createdAt = uint64(block.timestamp);
        inv.expiresAt = expiresAt;
        inv.totalAmount = total;
        inv.status = Status.Created;
        inv.memo = memo;
        for (uint256 i = 0; i < milestones.length; i++) {
            inv.milestones.push(
                Milestone({
                    amount: milestones[i].amount,
                    releaseAfter: milestones[i].releaseAfter,
                    released: false,
                    refunded: false,
                    disputed: false,
                    disputeOpenedAt: 0
                })
            );
        }

        emit InvoiceCreated(invoiceId, msg.sender, arbiter, total, expiresAt, memo);
    }

    /// @notice Merchant cancels an invoice that nobody has paid yet.
    function cancelInvoice(bytes32 invoiceId) external {
        Invoice storage inv = _invoice(invoiceId);
        if (msg.sender != inv.merchant) revert NotMerchant();
        if (inv.status != Status.Created) revert WrongStatus(Status.Created, inv.status);
        inv.status = Status.Cancelled;
        emit InvoiceCancelled(invoiceId, msg.sender);
    }

    // ---------- pay ----------

    /// @notice Fund an invoice in full with tokens you have approved to this contract.
    function pay(bytes32 invoiceId, uint256 amount) external nonReentrant {
        Invoice storage inv = _invoice(invoiceId);
        _recordPayment(inv, invoiceId, msg.sender, amount);
        token.safeTransferFrom(msg.sender, address(this), amount);
    }

    /// @notice Fund an invoice in full with an EIP-3009 `ReceiveWithAuthorization` signed by `from`.
    /// @dev The signed nonce must be `authorizationNonce(invoiceId)`. That ties the signature to
    ///      this invoice, so a relayer can't reuse it to fund a different invoice.
    ///      `to` in the signed message must be this contract.
    function payWithAuthorization(
        bytes32 invoiceId,
        address from,
        uint256 amount,
        uint256 validAfter,
        uint256 validBefore,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant {
        Invoice storage inv = _invoice(invoiceId);
        _recordPayment(inv, invoiceId, from, amount);
        bytes32 nonce = authorizationNonce(invoiceId);
        IERC3009(address(token)).receiveWithAuthorization(from, address(this), amount, validAfter, validBefore, nonce, v, r, s);
    }

    /// @notice The EIP-3009 nonce a buyer must sign to fund `invoiceId` through this contract.
    function authorizationNonce(bytes32 invoiceId) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), invoiceId));
    }

    // ---------- milestones ----------

    /// @notice The payer confirms delivery: the milestone is released to the merchant.
    function confirmMilestone(bytes32 invoiceId, uint256 index) external nonReentrant {
        Invoice storage inv = _invoice(invoiceId);
        if (msg.sender != inv.payer) revert NotPayer();
        _release(inv, invoiceId, index, inv.merchant);
    }

    /// @notice Anyone may release a milestone once its `releaseAfter` time has passed.
    function releaseMilestone(bytes32 invoiceId, uint256 index) external nonReentrant {
        Invoice storage inv = _invoice(invoiceId);
        Milestone storage m = _milestone(inv, index);
        if (block.timestamp < m.releaseAfter) revert TooEarly(m.releaseAfter);
        _release(inv, invoiceId, index, inv.merchant);
    }

    /// @notice The payer freezes a milestone before it is released, with a reason.
    function openDispute(bytes32 invoiceId, uint256 index, string calldata reason) external {
        Invoice storage inv = _invoice(invoiceId);
        if (msg.sender != inv.payer) revert NotPayer();
        if (inv.status != Status.Funded && inv.status != Status.Disputed) {
            revert WrongStatus(Status.Funded, inv.status);
        }
        Milestone storage m = _milestone(inv, index);
        if (m.released || m.refunded) revert MilestoneSettled();
        if (m.disputed) revert MilestoneDisputed();
        m.disputed = true;
        m.disputeOpenedAt = uint64(block.timestamp);
        inv.status = Status.Disputed;
        emit DisputeOpened(invoiceId, index, msg.sender, reason);
    }

    /// @notice The arbiter decides a dispute: pay the merchant, or refund the payer.
    /// @dev The arbiter can only choose between those two addresses — never itself or a third party.
    function resolveDispute(bytes32 invoiceId, uint256 index, bool releaseToMerchant) external nonReentrant {
        Invoice storage inv = _invoice(invoiceId);
        if (msg.sender != inv.arbiter) revert NotArbiter();
        Milestone storage m = _milestone(inv, index);
        if (!m.disputed) revert MilestoneNotDisputed();
        m.disputed = false;
        if (releaseToMerchant) {
            _settle(inv, invoiceId, index, inv.merchant, true);
        } else {
            _settle(inv, invoiceId, index, inv.payer, false);
        }
        emit DisputeResolved(invoiceId, index, msg.sender, releaseToMerchant);
    }

    /// @notice If the arbiter stays silent for 14 days, anyone can trigger a refund to the payer.
    function resolveDisputeTimeout(bytes32 invoiceId, uint256 index) external nonReentrant {
        Invoice storage inv = _invoice(invoiceId);
        Milestone storage m = _milestone(inv, index);
        if (!m.disputed) revert MilestoneNotDisputed();
        if (block.timestamp <= m.disputeOpenedAt + DISPUTE_TIMEOUT) revert DisputeNotTimedOut();
        m.disputed = false;
        _settle(inv, invoiceId, index, inv.payer, false);
        emit DisputeResolved(invoiceId, index, msg.sender, false);
    }

    // ---------- emergency pause ----------

    /// @notice Pause creating NEW invoices only. Releases and refunds keep working.
    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // ---------- views ----------

    function invoiceOf(bytes32 invoiceId) external view returns (Invoice memory) {
        return _invoice(invoiceId);
    }

    function statusOf(bytes32 invoiceId) external view returns (Status) {
        return _invoice(invoiceId).status;
    }

    function isPaid(bytes32 invoiceId) external view returns (bool) {
        return _invoice(invoiceId).payer != address(0);
    }

    function milestoneCount(bytes32 invoiceId) external view returns (uint256) {
        return _invoice(invoiceId).milestones.length;
    }

    function milestoneOf(bytes32 invoiceId, uint256 index) external view returns (Milestone memory) {
        return _milestone(_invoice(invoiceId), index);
    }

    function nextInvoiceNonce() external view returns (uint256) {
        return _nonce;
    }

    // ---------- internals ----------

    function _invoice(bytes32 invoiceId) private view returns (Invoice storage inv) {
        inv = _invoices[invoiceId];
        if (inv.merchant == address(0)) revert NotFound();
    }

    function _milestone(Invoice storage inv, uint256 index) private view returns (Milestone storage) {
        if (index >= inv.milestones.length) revert NotFound();
        return inv.milestones[index];
    }

    function _recordPayment(Invoice storage inv, bytes32 invoiceId, address payer, uint256 amount) private {
        if (amount == 0) revert ZeroAmount();
        if (inv.status != Status.Created) revert WrongStatus(Status.Created, inv.status);
        if (block.timestamp >= inv.expiresAt) revert Expired();
        if (amount != inv.totalAmount) revert WrongAmount(inv.totalAmount, amount);
        inv.payer = payer;
        inv.status = Status.Funded;
        emit InvoicePaid(invoiceId, payer, amount);
    }

    /// @dev Shared release path for confirmMilestone / releaseMilestone. Marks state first, then pays.
    ///      Allowed while Funded, or while Disputed over a *different* milestone: only the
    ///      disputed milestone itself is frozen, the rest of the invoice keeps moving.
    function _release(Invoice storage inv, bytes32 invoiceId, uint256 index, address to) private {
        if (inv.status != Status.Funded && inv.status != Status.Disputed) {
            revert WrongStatus(Status.Funded, inv.status);
        }
        _settle(inv, invoiceId, index, to, true);
    }

    function _settle(Invoice storage inv, bytes32 invoiceId, uint256 index, address to, bool released) private {
        Milestone storage m = _milestone(inv, index);
        if (m.released || m.refunded) revert MilestoneSettled();
        if (m.disputed) revert MilestoneDisputed();
        if (released) {
            m.released = true;
        } else {
            m.refunded = true;
        }
        _refreshStatus(inv);
        if (released) {
            emit MilestoneReleased(invoiceId, index, to, m.amount);
        } else {
            emit MilestoneRefunded(invoiceId, index, to, m.amount);
        }
        token.safeTransfer(to, m.amount);
    }

    function _refreshStatus(Invoice storage inv) private {
        bool anyDisputed;
        bool allSettled = true;
        bool allRefunded = true;
        for (uint256 i = 0; i < inv.milestones.length; i++) {
            Milestone storage m = inv.milestones[i];
            if (m.disputed) anyDisputed = true;
            if (!m.released && !m.refunded) allSettled = false;
            if (!m.refunded) allRefunded = false;
        }
        if (anyDisputed) {
            inv.status = Status.Disputed;
        } else if (allSettled) {
            inv.status = allRefunded ? Status.Refunded : Status.Completed;
        } else {
            inv.status = Status.Funded;
        }
    }
}
