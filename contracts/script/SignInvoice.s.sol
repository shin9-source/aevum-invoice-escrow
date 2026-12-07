// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {InvoiceEscrow} from "../src/InvoiceEscrow.sol";
import {Signing} from "../test/Signing.sol";

/// @notice Build (but do NOT submit) an EIP-3009 signature funding one InvoiceEscrow
///         invoice, for testing the web relayer (`POST /api/relay`) or a wallet.
///         The buyer is anvil's public account 0. Usage:
///           ESCROW=0x... INVOICE_ID=0x... AMOUNT=10000000 \
///             forge script script/SignInvoice.s.sol --rpc-url http://127.0.0.1:8555
///         Prints validAfter / validBefore / signature (65-byte hex) for the POST body.
contract SignInvoice is Script {
    address constant AEVUM_TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;
    string constant ANVIL_MNEMONIC = "test test test test test test test test test test test junk";

    function run() external view {
        address escrowAddr = vm.envOr("ESCROW", address(0));
        require(escrowAddr != address(0), "set ESCROW=0x...");
        bytes32 invoiceId = vm.envBytes32("INVOICE_ID");
        uint256 amount = vm.envUint("AMOUNT");
        InvoiceEscrow escrow = InvoiceEscrow(escrowAddr);

        uint256 buyerKey = vm.deriveKey(ANVIL_MNEMONIC, 0);
        address buyer = vm.addr(buyerKey);
        uint256 validAfter = 0;
        uint256 validBefore = block.timestamp + 600;
        bytes32 domain = _domainSeparator();
        Signing.Auth memory a = Signing.Auth({
            from: buyer,
            to: escrowAddr,
            value: amount,
            validAfter: validAfter,
            validBefore: validBefore,
            nonce: escrow.authorizationNonce(invoiceId)
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, buyerKey, domain, a);
        console.log("from       ", buyer);
        console.log("validAfter ", validAfter);
        console.log("validBefore", validBefore);
        console.log("signature  ");
        console.logBytes(abi.encodePacked(r, s, v));
    }

    function _domainSeparator() internal view returns (bytes32) {
        (bool ok, bytes memory ret) = AEVUM_TUSD8.staticcall(abi.encodeWithSignature("DOMAIN_SEPARATOR()"));
        require(ok, "no DOMAIN_SEPARATOR");
        return abi.decode(ret, (bytes32));
    }
}
