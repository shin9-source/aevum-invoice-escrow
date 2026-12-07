// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {InvoiceEscrow} from "../src/InvoiceEscrow.sol";
import {Signing} from "../test/Signing.sol";

/// @notice Pay one InvoiceEscrow invoice gaslessly (EIP-3009) on Aevum testnet.
///         Testnet twin of GaslessPay.s.sol: the buyer key comes from the
///         BUYER_PRIVATE_KEY env var (never committed, never printed) instead
///         of the anvil mnemonic. The relayer is the --sender.
///           ESCROW=0x... INVOICE_ID=0x... AMOUNT=1000000 BUYER_PRIVATE_KEY=0x... \
///             forge script script/GaslessPayTestnet.s.sol --rpc-url https://rpc-test.qday.info \
///             --broadcast --legacy --sender <relayer>
///         The buyer and the relayer may be the same address on testnet.
contract GaslessPayTestnet is Script {
    address constant AEVUM_TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external {
        address escrowAddr = vm.envOr("ESCROW", address(0));
        require(escrowAddr != address(0), "set ESCROW=0x... (the InvoiceEscrow on testnet)");
        bytes32 invoiceId = vm.envBytes32("INVOICE_ID");
        uint256 amount = vm.envUint("AMOUNT");
        InvoiceEscrow escrow = InvoiceEscrow(escrowAddr);

        uint256 buyerKey = vm.envUint("BUYER_PRIVATE_KEY");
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
