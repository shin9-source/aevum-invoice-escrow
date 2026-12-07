#!/bin/bash
# Fork demo for InvoiceEscrow. Run with the fork up. Prints tx hash + gas for every step.
# Actors are anvil's public test accounts (local fork only).
set -u
export PATH="$HOME/.foundry/bin:$PATH"
FORK=http://127.0.0.1:8555
ESCROW=${ESCROW:?set ESCROW=0x... (deployed InvoiceEscrow)}
TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483
MERCHANT=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
BUYER=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
ARBITER=0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
RELAYER=0x90F79bf6EB2c4f870365E785982E1f101E93b906

send() { # $1=from $2=label $3...=cast send args; prints "label txhash gas"
  local from="$1"; local label="$2"; shift 2
  local out
  out=$(cast send --rpc-url $FORK --unlocked --from "$from" --json "$@" 2>/tmp/demo-err.txt)
  if [ $? -ne 0 ]; then echo "FAIL $label"; cat /tmp/demo-err.txt; return 1; fi
  local hash gas
  hash=$(echo "$out" | python3 -c "import sys,json;print(json.load(sys.stdin)['transactionHash'])")
  gas=$(cast receipt "$hash" --rpc-url $FORK --json 2>/dev/null | python3 -c "import sys,json;d=json.load(sys.stdin);print(int(d['gasUsed'],16))")
  echo "$label hash=$hash gas=$gas"
  echo "$hash" >> /tmp/demo-hashes.txt
  return 0
}

NOW=$(date +%s)
EXPIRY=$((NOW + 7*86400))
: > /tmp/demo-hashes.txt

# ---- Invoice A: 30 + 70, pay in full, buyer confirms milestone 0 ----
ID_A=$(cast keccak $(cast abi-encode "f(address,uint256,uint256)" $MERCHANT 0 440050))
echo "invoice A id=$ID_A"
send $MERCHANT createA $ESCROW "createInvoice(address,(uint256,uint64)[],uint64,string)" $ARBITER "[(30000000,$((NOW+3600))),(70000000,$((NOW+7200)))]" $EXPIRY "Demo A: website build"
send $BUYER approveA $TUSD8 "approve(address,uint256)" $ESCROW 100000000
send $BUYER payA $ESCROW "pay(bytes32,uint256)" $ID_A 100000000
send $BUYER confirmA0 $ESCROW "confirmMilestone(bytes32,uint256)" $ID_A 0
echo "A merchant bal: $(cast call $TUSD8 'balanceOf(address)(uint256)' $MERCHANT --rpc-url $FORK)"
echo "A escrow bal:   $(cast call $TUSD8 'balanceOf(address)(uint256)' $ESCROW --rpc-url $FORK)"
echo "A status:       $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_A --rpc-url $FORK)"

# ---- auto-release milestone 1 after its releaseAfter ----
cast rpc evm_increaseTime 7201 --rpc-url $FORK > /dev/null
cast rpc evm_mine --rpc-url $FORK > /dev/null
send $RELAYER releaseA1 $ESCROW "releaseMilestone(bytes32,uint256)" $ID_A 1
echo "A merchant bal: $(cast call $TUSD8 'balanceOf(address)(uint256)' $MERCHANT --rpc-url $FORK)"
echo "A status:       $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_A --rpc-url $FORK)"

# ---- Invoice B: 50, pay, dispute, arbiter refunds ----
ID_B=$(cast keccak $(cast abi-encode "f(address,uint256,uint256)" $MERCHANT 1 440050))
echo "invoice B id=$ID_B"
send $MERCHANT createB $ESCROW "createInvoice(address,(uint256,uint64)[],uint64,string)" $ARBITER "[(50000000,$((NOW+86400)))]" $EXPIRY "Demo B: disputed logo"
send $BUYER approveB $TUSD8 "approve(address,uint256)" $ESCROW 50000000
echo "--- wrong-amount pay on B (must FAIL with WrongAmount) ---"
cast send --rpc-url $FORK --unlocked --from $BUYER $ESCROW "pay(bytes32,uint256)" $ID_B 49999999 2>&1 | tail -2
send $BUYER payB $ESCROW "pay(bytes32,uint256)" $ID_B 50000000
send $BUYER disputeB $ESCROW "openDispute(bytes32,uint256,string)" $ID_B 0 "Logo not delivered"
echo "B status (2=Disputed): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_B --rpc-url $FORK)"
send $ARBITER resolveB $ESCROW "resolveDispute(bytes32,uint256,bool)" $ID_B 0 false
echo "B status (4=Refunded): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_B --rpc-url $FORK)"
echo "B buyer bal:    $(cast call $TUSD8 'balanceOf(address)(uint256)' $BUYER --rpc-url $FORK)"

# ---- Invoice C: 25, gasless payWithAuthorization ----
# (cast wallet sign does NOT sign a raw digest — the signature is built with forge vm.sign
#  in contracts/script/GaslessPay.s.sol, submitted by the relayer.)
ID_C=$(cast keccak $(cast abi-encode "f(address,uint256,uint256)" $MERCHANT 2 440050))
echo "invoice C id=$ID_C"
send $MERCHANT createC $ESCROW "createInvoice(address,(uint256,uint64)[],uint64,string)" $ARBITER "[(25000000,$((NOW+86400)))]" $EXPIRY "Demo C: gasless"
(cd ~/workspace/aevum-builder/contracts && ESCROW=$ESCROW INVOICE_ID=$ID_C AMOUNT=25000000 forge script script/GaslessPay.s.sol --rpc-url $FORK --broadcast --unlocked --sender $RELAYER 2>&1 | grep -E "gasless|hash|status|buyer|relayer" ; echo "gasless rc=$?")
GASLESS_HASH=$(python3 -c "import json;d=json.load(open('/home/hatch/workspace/aevum-builder/contracts/broadcast/GaslessPay.s.sol/440050/run-latest.json'));print(d['transactions'][0]['hash'])")
GASLESS_GAS=$(cast receipt $GASLESS_HASH --rpc-url $FORK --json | python3 -c "import sys,json;d=json.load(sys.stdin);print(int(d['gasUsed'],16))")
echo "payGaslessC hash=$GASLESS_HASH gas=$GASLESS_GAS"
echo "C status (1=Funded): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_C --rpc-url $FORK)"
echo "C escrow bal:   $(cast call $TUSD8 'balanceOf(address)(uint256)' $ESCROW --rpc-url $FORK)"
echo "buyer final:    $(cast call $TUSD8 'balanceOf(address)(uint256)' $BUYER --rpc-url $FORK)"
echo "merchant final: $(cast call $TUSD8 'balanceOf(address)(uint256)' $MERCHANT --rpc-url $FORK)"
