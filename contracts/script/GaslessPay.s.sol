// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {InvoiceEscrow} from "../src/InvoiceEscrow.sol";
import {Signing} from "../test/Signing.sol";

/// @notice Pay one InvoiceEscrow invoice gaslessly (EIP-3009) on a local fork.
///         The buyer is anvil's public account 0; the signature is built with vm.sign
///         (cast wallet sign does NOT sign a raw digest — it transforms the input).
///         The relayer is the --sender, so broadcast with:
///           INVOICE_ID=0x... AMOUNT=25000000 \
///             forge script script/GaslessPay.s.sol --rpc-url http://127.0.0.1:8555 \
///             --broadcast --unlocked --sender <relayer>
///         ESCROW defaults to the fork deployment; override with ESCROW=0x....
contract GaslessPay is Script {
    address constant AEVUM_TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;
    string constant ANVIL_MNEMONIC = "test test test test test test test test test test test junk";

    function run() external {
        address escrowAddr = vm.envOr("ESCROW", address(0));
        require(escrowAddr != address(0), "set ESCROW=0x... (the InvoiceEscrow on your fork)");
        bytes32 invoiceId = vm.envBytes32("INVOICE_ID");
        uint256 amount = vm.envUint("AMOUNT");
        InvoiceEscrow escrow = InvoiceEscrow(escrowAddr);

        uint256 buyerKey = vm.deriveKey(ANVIL_MNEMONIC, 0);
        address buyer = vm.addr(buyerKey);
        (, address relayer,) = vm.readCallers();

        uint256 deadline = block.timestamp + 1 hours;
        bytes32 domain = _domainSeparator();
        Signing.Auth memory a = Signing.Auth({
            from: buyer,
            to: escrowAddr,
            value: amount,
            validAfter: 0,
            validBefore: deadline,
            nonce: escrow.authorizationNonce(invoiceId)
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, buyerKey, domain, a);
        console.log("buyer   ", buyer);
        console.log("relayer ", relayer);
        console.log("deadline", deadline);

        vm.startBroadcast(relayer);
        escrow.payWithAuthorization(invoiceId, buyer, amount, 0, deadline, v, r, s);
        vm.stopBroadcast();
        console.log("status  ", uint8(escrow.statusOf(invoiceId))); // 1 = Funded
    }

    function _domainSeparator() internal view returns (bytes32) {
        (bool ok, bytes memory ret) = AEVUM_TUSD8.staticcall(abi.encodeWithSignature("DOMAIN_SEPARATOR()"));
        require(ok, "no DOMAIN_SEPARATOR");
        return abi.decode(ret, (bytes32));
    }
}
