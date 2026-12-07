// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {InvoiceEscrow} from "../src/InvoiceEscrow.sol";
import {MockUSD8} from "../src/mocks/MockUSD8.sol";
import {Signing} from "./Signing.sol";

/// @notice Reentrancy note: tUSD8 is a plain ERC20 with no transfer hooks, so a token
///         callback re-entry is impossible; every fund-moving function is nonReentrant
///         anyway, and state is marked before each external transfer.
contract InvoiceEscrowTest is Test {
    MockUSD8 token;
    InvoiceEscrow escrow;
    address merchant = makeAddr("merchant");
    address arbiter = makeAddr("arbiter");
    address buyer;
    uint256 buyerKey;
    address stranger = makeAddr("stranger");

    uint256 constant M0 = 30e6; // 30 tUSD8
    uint256 constant M1 = 70e6; // 70 tUSD8
    uint256 constant TOTAL = 100e6;

    function setUp() public {
        (buyer, buyerKey) = makeAddrAndKey("buyer");
        token = new MockUSD8();
        escrow = new InvoiceEscrow(IERC20(address(token)));
        token.mint(buyer, 1_000e6);
    }

    function _milestones() internal view returns (InvoiceEscrow.MilestoneInput[] memory ms) {
        ms = new InvoiceEscrow.MilestoneInput[](2);
        ms[0] = InvoiceEscrow.MilestoneInput({amount: M0, releaseAfter: uint64(block.timestamp + 1 days)});
        ms[1] = InvoiceEscrow.MilestoneInput({amount: M1, releaseAfter: uint64(block.timestamp + 2 days)});
    }

    function _create() internal returns (bytes32 id) {
        vm.prank(merchant);
        id = escrow.createInvoice(arbiter, _milestones(), uint64(block.timestamp + 7 days), "Website build");
    }

    function _createAndPay() internal returns (bytes32 id) {
        id = _create();
        vm.startPrank(buyer);
        token.approve(address(escrow), TOTAL);
        escrow.pay(id, TOTAL);
        vm.stopPrank();
    }

    // ---------- create ----------

    function test_create_setsFieldsAndTotal() public {
        bytes32 id = _create();
        InvoiceEscrow.Invoice memory inv = escrow.invoiceOf(id);
        assertEq(inv.merchant, merchant);
        assertEq(inv.arbiter, arbiter);
        assertEq(inv.payer, address(0));
        assertEq(inv.totalAmount, TOTAL);
        assertEq(uint8(inv.status), uint8(InvoiceEscrow.Status.Created));
        assertEq(inv.milestones.length, 2);
        assertEq(inv.milestones[0].amount, M0);
        assertEq(inv.milestones[1].amount, M1);
        assertEq(inv.memo, "Website build");
        assertEq(escrow.milestoneCount(id), 2);
    }

    function test_create_revertsZeroArbiter() public {
        vm.prank(merchant);
        vm.expectRevert(InvoiceEscrow.ZeroAddress.selector);
        escrow.createInvoice(address(0), _milestones(), uint64(block.timestamp + 1 days), "");
    }

    function test_create_revertsZeroMilestoneAmount() public {
        InvoiceEscrow.MilestoneInput[] memory ms = new InvoiceEscrow.MilestoneInput[](1);
        ms[0] = InvoiceEscrow.MilestoneInput({amount: 0, releaseAfter: 0});
        vm.prank(merchant);
        vm.expectRevert(InvoiceEscrow.ZeroAmount.selector);
        escrow.createInvoice(arbiter, ms, uint64(block.timestamp + 1 days), "");
    }

    function test_create_revertsNoMilestones() public {
        InvoiceEscrow.MilestoneInput[] memory ms = new InvoiceEscrow.MilestoneInput[](0);
        vm.prank(merchant);
        vm.expectRevert(InvoiceEscrow.NoMilestones.selector);
        escrow.createInvoice(arbiter, ms, uint64(block.timestamp + 1 days), "");
    }

    function test_create_revertsExpiredExpiry() public {
        vm.prank(merchant);
        vm.expectRevert(InvoiceEscrow.Expired.selector);
        escrow.createInvoice(arbiter, _milestones(), uint64(block.timestamp), "");
    }

    function test_invoiceIdsDiffer() public {
        bytes32 a = _create();
        bytes32 b = _create();
        assertTrue(a != b);
    }

    function test_cancel_beforePay() public {
        bytes32 id = _create();
        vm.prank(merchant);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit InvoiceEscrow.InvoiceCancelled(id, merchant);
        escrow.cancelInvoice(id);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Cancelled));
    }

    function test_cancel_revertsNotMerchant() public {
        bytes32 id = _create();
        vm.prank(stranger);
        vm.expectRevert(InvoiceEscrow.NotMerchant.selector);
        escrow.cancelInvoice(id);
    }

    function test_cancel_revertsAfterPay() public {
        bytes32 id = _createAndPay();
        vm.prank(merchant);
        vm.expectRevert(
            abi.encodeWithSelector(
                InvoiceEscrow.WrongStatus.selector, InvoiceEscrow.Status.Created, InvoiceEscrow.Status.Funded
            )
        );
        escrow.cancelInvoice(id);
    }

    // ---------- pay ----------

    function test_pay_movesFundsToEscrow() public {
        bytes32 id = _create();
        vm.startPrank(buyer);
        token.approve(address(escrow), TOTAL);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit InvoiceEscrow.InvoicePaid(id, buyer, TOTAL);
        escrow.pay(id, TOTAL);
        vm.stopPrank();

        assertEq(token.balanceOf(address(escrow)), TOTAL);
        assertEq(token.balanceOf(buyer), 1_000e6 - TOTAL);
        assertTrue(escrow.isPaid(id));
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Funded));
        assertEq(escrow.invoiceOf(id).payer, buyer);
    }

    function test_pay_revertsWrongAmount() public {
        bytes32 id = _create();
        vm.startPrank(buyer);
        token.approve(address(escrow), TOTAL);
        vm.expectRevert(
            abi.encodeWithSelector(InvoiceEscrow.WrongAmount.selector, TOTAL, TOTAL - 1)
        );
        escrow.pay(id, TOTAL - 1);
        vm.stopPrank();
    }

    function test_pay_revertsDoublePay() public {
        bytes32 id = _createAndPay();
        vm.startPrank(buyer);
        token.approve(address(escrow), TOTAL);
        vm.expectRevert(
            abi.encodeWithSelector(
                InvoiceEscrow.WrongStatus.selector, InvoiceEscrow.Status.Created, InvoiceEscrow.Status.Funded
            )
        );
        escrow.pay(id, TOTAL);
        vm.stopPrank();
    }

    function test_pay_revertsAfterExpiry() public {
        bytes32 id = _create();
        vm.warp(block.timestamp + 8 days);
        vm.startPrank(buyer);
        token.approve(address(escrow), TOTAL);
        vm.expectRevert(InvoiceEscrow.Expired.selector);
        escrow.pay(id, TOTAL);
        vm.stopPrank();
    }

    function test_payWithAuthorization_gasless() public {
        bytes32 id = _create();
        uint256 deadline = block.timestamp + 1 hours;
        Signing.Auth memory a = Signing.Auth({
            from: buyer,
            to: address(escrow),
            value: TOTAL,
            validAfter: 0,
            validBefore: deadline,
            nonce: escrow.authorizationNonce(id)
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, buyerKey, token.DOMAIN_SEPARATOR(), a);

        vm.prank(stranger); // anyone (relayer) may submit
        escrow.payWithAuthorization(id, buyer, TOTAL, 0, deadline, v, r, s);

        assertEq(token.balanceOf(address(escrow)), TOTAL);
        assertTrue(token.authorizationState(buyer, escrow.authorizationNonce(id)));
        assertTrue(escrow.isPaid(id));
    }

    function test_payWithAuthorization_revertsWrongNonce() public {
        bytes32 id = _create();
        bytes32 other = _create();
        uint256 deadline = block.timestamp + 1 hours;
        // Sign with the nonce of a DIFFERENT invoice: the signature must not fund `id`.
        Signing.Auth memory a = Signing.Auth({
            from: buyer,
            to: address(escrow),
            value: TOTAL,
            validAfter: 0,
            validBefore: deadline,
            nonce: escrow.authorizationNonce(other)
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, buyerKey, token.DOMAIN_SEPARATOR(), a);
        vm.prank(stranger);
        vm.expectRevert();
        escrow.payWithAuthorization(id, buyer, TOTAL, 0, deadline, v, r, s);
    }

    // ---------- milestones: confirm / auto-release ----------

    function test_confirmMilestone_releasesToMerchant() public {
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        vm.expectEmit(true, true, true, true, address(escrow));
        emit InvoiceEscrow.MilestoneReleased(id, 0, merchant, M0);
        escrow.confirmMilestone(id, 0);

        assertEq(token.balanceOf(merchant), M0);
        assertEq(token.balanceOf(address(escrow)), M1);
        assertTrue(escrow.milestoneOf(id, 0).released);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Funded)); // one milestone left
    }

    function test_confirmMilestone_completesInvoice() public {
        bytes32 id = _createAndPay();
        vm.startPrank(buyer);
        escrow.confirmMilestone(id, 0);
        escrow.confirmMilestone(id, 1);
        vm.stopPrank();
        assertEq(token.balanceOf(merchant), TOTAL);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Completed));
    }

    function test_confirmMilestone_revertsNotPayer() public {
        bytes32 id = _createAndPay();
        vm.prank(stranger);
        vm.expectRevert(InvoiceEscrow.NotPayer.selector);
        escrow.confirmMilestone(id, 0);
    }

    function test_confirmMilestone_revertsDoubleRelease() public {
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        escrow.confirmMilestone(id, 0);
        vm.prank(buyer);
        vm.expectRevert(InvoiceEscrow.MilestoneSettled.selector);
        escrow.confirmMilestone(id, 0);
    }

    function test_releaseMilestone_tooEarly() public {
        bytes32 id = _createAndPay();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(InvoiceEscrow.TooEarly.selector, uint64(block.timestamp + 1 days)));
        escrow.releaseMilestone(id, 0);
    }

    function test_releaseMilestone_afterReleaseAfter_anyone() public {
        bytes32 id = _createAndPay();
        vm.warp(block.timestamp + 1 days);
        vm.prank(stranger); // anyone may trigger the auto-release
        escrow.releaseMilestone(id, 0);
        assertEq(token.balanceOf(merchant), M0);
    }

    function test_releaseMilestone_revertsBeforePay() public {
        bytes32 id = _create();
        vm.warp(block.timestamp + 3 days);
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(
                InvoiceEscrow.WrongStatus.selector, InvoiceEscrow.Status.Funded, InvoiceEscrow.Status.Created
            )
        );
        escrow.releaseMilestone(id, 0);
    }

    // ---------- disputes ----------

    function test_dispute_thenArbiterRefunds() public {
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        escrow.openDispute(id, 0, "Work not delivered");
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Disputed));
        assertTrue(escrow.milestoneOf(id, 0).disputed);

        // Disputed milestone cannot be released while frozen.
        vm.prank(buyer);
        vm.expectRevert(InvoiceEscrow.MilestoneDisputed.selector);
        escrow.confirmMilestone(id, 0);

        // The OTHER milestone still works while one is disputed.
        vm.prank(buyer);
        escrow.confirmMilestone(id, 1);
        assertEq(token.balanceOf(merchant), M1);

        vm.prank(arbiter);
        vm.expectEmit(true, true, true, true, address(escrow));
        emit InvoiceEscrow.MilestoneRefunded(id, 0, buyer, M0);
        escrow.resolveDispute(id, 0, false);

        assertEq(token.balanceOf(buyer), 1_000e6 - TOTAL + M0);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Completed)); // released + refunded mix
    }

    function test_dispute_thenArbiterReleasesToMerchant() public {
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        escrow.openDispute(id, 1, "Late delivery");
        vm.prank(arbiter);
        escrow.resolveDispute(id, 1, true);
        assertEq(token.balanceOf(merchant), M1);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Funded));
    }

    function test_dispute_revertsNotPayer() public {
        bytes32 id = _createAndPay();
        vm.prank(stranger);
        vm.expectRevert(InvoiceEscrow.NotPayer.selector);
        escrow.openDispute(id, 0, "nope");
    }

    function test_dispute_revertsAfterSettled() public {
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        escrow.confirmMilestone(id, 0);
        vm.prank(buyer);
        vm.expectRevert(InvoiceEscrow.MilestoneSettled.selector);
        escrow.openDispute(id, 0, "too late");
    }

    function test_resolveDispute_revertsNotArbiter() public {
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        escrow.openDispute(id, 0, "bad work");
        vm.prank(stranger);
        vm.expectRevert(InvoiceEscrow.NotArbiter.selector);
        escrow.resolveDispute(id, 0, true);
    }

    function test_resolveDispute_revertsWhenNotDisputed() public {
        bytes32 id = _createAndPay();
        vm.prank(arbiter);
        vm.expectRevert(InvoiceEscrow.MilestoneNotDisputed.selector);
        escrow.resolveDispute(id, 0, true);
    }

    function test_arbiterCannotStealFunds() public {
        // The arbiter's only choices are merchant or payer. There is no code path
        // that sends escrowed funds to the arbiter (or anyone else).
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        escrow.openDispute(id, 0, "bad work");
        uint256 arbiterBefore = token.balanceOf(arbiter);
        vm.prank(arbiter);
        escrow.resolveDispute(id, 0, true); // merchant
        assertEq(token.balanceOf(arbiter), arbiterBefore);
        assertEq(token.balanceOf(merchant), M0);

        bytes32 id2 = _createAndPay();
        vm.prank(buyer);
        escrow.openDispute(id2, 0, "bad work");
        vm.prank(arbiter);
        escrow.resolveDispute(id2, 0, false); // payer
        assertEq(token.balanceOf(arbiter), arbiterBefore);
        assertEq(token.balanceOf(buyer), 1_000e6 - 2 * TOTAL + M0);
    }

    function test_disputeTimeout_refundsBuyer() public {
        bytes32 id = _createAndPay();
        vm.prank(buyer);
        escrow.openDispute(id, 0, "no delivery");

        // Too early: arbiter still has time.
        vm.prank(stranger);
        vm.expectRevert(InvoiceEscrow.DisputeNotTimedOut.selector);
        escrow.resolveDisputeTimeout(id, 0);

        // 14 days + 1 second of silence: anyone may trigger the buyer refund.
        vm.warp(block.timestamp + 14 days + 1);
        vm.prank(stranger);
        escrow.resolveDisputeTimeout(id, 0);
        assertEq(token.balanceOf(buyer), 1_000e6 - TOTAL + M0);
        assertTrue(escrow.milestoneOf(id, 0).refunded);
    }

    function test_allRefunded_statusRefunded() public {
        bytes32 id = _createAndPay();
        vm.startPrank(buyer);
        escrow.openDispute(id, 0, "a");
        escrow.openDispute(id, 1, "b");
        vm.stopPrank();
        vm.startPrank(arbiter);
        escrow.resolveDispute(id, 0, false);
        escrow.resolveDispute(id, 1, false);
        vm.stopPrank();
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Refunded));
        assertEq(token.balanceOf(buyer), 1_000e6);
    }

    // ---------- pause ----------

    function test_pause_blocksCreateOnly() public {
        bytes32 id = _createAndPay();
        escrow.pause();
        vm.prank(merchant);
        vm.expectRevert();
        escrow.createInvoice(arbiter, _milestones(), uint64(block.timestamp + 1 days), "");

        // Money already in escrow still moves while paused.
        vm.prank(buyer);
        escrow.confirmMilestone(id, 0);
        assertEq(token.balanceOf(merchant), M0);
        escrow.unpause();
        _create(); // works again
    }

    function test_pause_revertsNotOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        escrow.pause();
    }

    // ---------- single-milestone fallback ----------

    function test_singleMilestone_fullFlow() public {
        InvoiceEscrow.MilestoneInput[] memory ms = new InvoiceEscrow.MilestoneInput[](1);
        ms[0] = InvoiceEscrow.MilestoneInput({amount: 50e6, releaseAfter: uint64(block.timestamp)});
        vm.prank(merchant);
        bytes32 id = escrow.createInvoice(arbiter, ms, uint64(block.timestamp + 7 days), "One-off job");
        assertEq(escrow.invoiceOf(id).totalAmount, 50e6);

        vm.startPrank(buyer);
        token.approve(address(escrow), 50e6);
        escrow.pay(id, 50e6);
        escrow.confirmMilestone(id, 0);
        vm.stopPrank();
        assertEq(token.balanceOf(merchant), 50e6);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Completed));
    }

    function test_singleMilestone_autoRelease() public {
        InvoiceEscrow.MilestoneInput[] memory ms = new InvoiceEscrow.MilestoneInput[](1);
        ms[0] = InvoiceEscrow.MilestoneInput({amount: 50e6, releaseAfter: uint64(block.timestamp + 1 hours)});
        vm.prank(merchant);
        bytes32 id = escrow.createInvoice(arbiter, ms, uint64(block.timestamp + 7 days), "One-off job");
        vm.startPrank(buyer);
        token.approve(address(escrow), 50e6);
        escrow.pay(id, 50e6);
        vm.stopPrank();
        vm.warp(block.timestamp + 1 hours);
        escrow.releaseMilestone(id, 0);
        assertEq(token.balanceOf(merchant), 50e6);
    }
}
