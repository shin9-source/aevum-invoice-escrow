// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {InvoiceEscrow} from "../../src/InvoiceEscrow.sol";
import {Signing} from "../Signing.sol";

interface ITUSD8 is IERC20 {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
    function authorizationState(address, bytes32) external view returns (bool);
}

/// @notice Runs InvoiceEscrow against the REAL tUSD8 on a local fork of Aevum testnet.
///         No funds needed: `deal` writes a balance into the fork only.
///         Run with: make test-fork   (or: forge test --match-path 'test/fork/*' --fork-url aevum --evm-version shanghai)
contract InvoiceEscrowForkTest is Test {
    ITUSD8 constant TUSD8 = ITUSD8(0x456569838f1d43009A91ebA4263147Afd7233483);

    address merchant = makeAddr("merchant");
    address arbiter = makeAddr("arbiter");
    address buyer;
    uint256 buyerKey;

    uint256 constant TOTAL = 100e6;

    function setUp() public {
        (buyer, buyerKey) = makeAddrAndKey("buyer");
    }

    function _escrow() internal returns (InvoiceEscrow) {
        return new InvoiceEscrow(TUSD8);
    }

    function _milestones() internal view returns (InvoiceEscrow.MilestoneInput[] memory ms) {
        ms = new InvoiceEscrow.MilestoneInput[](2);
        ms[0] = InvoiceEscrow.MilestoneInput({amount: 30e6, releaseAfter: uint64(block.timestamp + 1 days)});
        ms[1] = InvoiceEscrow.MilestoneInput({amount: 70e6, releaseAfter: uint64(block.timestamp + 2 days)});
    }

    function test_realTusd8_fullFlow() public {
        InvoiceEscrow escrow = _escrow();
        deal(address(TUSD8), buyer, 200e6);

        vm.prank(merchant);
        bytes32 id = escrow.createInvoice(arbiter, _milestones(), uint64(block.timestamp + 7 days), "Fork demo");

        vm.startPrank(buyer);
        TUSD8.approve(address(escrow), TOTAL);
        escrow.pay(id, TOTAL);
        vm.stopPrank();

        assertEq(TUSD8.balanceOf(address(escrow)), TOTAL);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Funded));

        // Milestone 0: buyer confirms delivery.
        vm.prank(buyer);
        escrow.confirmMilestone(id, 0);
        assertEq(TUSD8.balanceOf(merchant), 30e6);

        // Milestone 1: auto-release after its releaseAfter time.
        vm.warp(block.timestamp + 2 days);
        escrow.releaseMilestone(id, 1);
        assertEq(TUSD8.balanceOf(merchant), TOTAL);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Completed));
    }

    function test_realTusd8_payWithAuthorization() public {
        InvoiceEscrow escrow = _escrow();
        deal(address(TUSD8), buyer, 200e6);

        vm.prank(merchant);
        bytes32 id = escrow.createInvoice(arbiter, _milestones(), uint64(block.timestamp + 7 days), "Gasless demo");

        uint256 deadline = block.timestamp + 1 hours;
        Signing.Auth memory a = Signing.Auth({
            from: buyer,
            to: address(escrow),
            value: TOTAL,
            validAfter: 0,
            validBefore: deadline,
            nonce: escrow.authorizationNonce(id)
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, buyerKey, TUSD8.DOMAIN_SEPARATOR(), a);

        // A relayer with no tUSD8 of its own submits it; the buyer paid no gas.
        vm.prank(makeAddr("relayer"));
        escrow.payWithAuthorization(id, buyer, TOTAL, 0, deadline, v, r, s);

        assertEq(TUSD8.balanceOf(address(escrow)), TOTAL);
        assertTrue(TUSD8.authorizationState(buyer, escrow.authorizationNonce(id)));
        assertEq(TUSD8.balanceOf(buyer), 100e6);
    }

    function test_realTusd8_disputeRefunds() public {
        InvoiceEscrow escrow = _escrow();
        deal(address(TUSD8), buyer, 200e6);

        vm.prank(merchant);
        bytes32 id = escrow.createInvoice(arbiter, _milestones(), uint64(block.timestamp + 7 days), "Dispute demo");

        vm.startPrank(buyer);
        TUSD8.approve(address(escrow), TOTAL);
        escrow.pay(id, TOTAL);
        escrow.openDispute(id, 0, "Not delivered");
        vm.stopPrank();

        vm.prank(arbiter);
        escrow.resolveDispute(id, 0, false); // refund

        assertEq(TUSD8.balanceOf(buyer), 200e6 - TOTAL + 30e6);
        assertEq(TUSD8.balanceOf(merchant), 0);
        assertEq(uint8(escrow.statusOf(id)), uint8(InvoiceEscrow.Status.Funded)); // milestone 1 still pending
    }
}
