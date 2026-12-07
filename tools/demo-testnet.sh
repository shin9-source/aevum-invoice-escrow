#!/bin/bash
# Testnet demo for InvoiceEscrow on Aevum testnet (chain 44005).
# Small-scale version of tools/demo-fork.sh, sized to the Discord faucet
# (1 tQDAY + 5 tUSD8). Run ONLY after the faucet has landed.
#
#   ESCROW=0x... bash tools/demo-testnet.sh
#
# Single actor by necessity: the burner is merchant + buyer + arbiter +
# relayer (only it holds testnet funds). This is disclosed honestly in
# docs/ONCHAIN-EVIDENCE.md — the flow (create/pay/confirm/release/
# dispute/refund/gasless) is what is demonstrated, not role separation.
#
# Budget: Invoice A 4 tUSD8 (2+2), Invoice B 1 tUSD8 (refunded),
# Invoice C 1 tUSD8 gasless (buyer's refunded 1). Total outlay 5 tUSD8.
# Final: buyer 0, merchant 4, escrow 1 (invoice C, left funded on purpose).
#
# If a run stops halfway, re-run with NONCE_BASE=<next invoice nonce>
# (invoices already created by this merchant count toward the nonce).
set -u
export PATH="$HOME/.foundry/bin:$PATH"
RPC=https://rpc-test.qday.info
CHAIN=44005
ESCROW=${ESCROW:?set ESCROW=0x... (deployed InvoiceEscrow on testnet 44005)}
TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483
ACTOR=0x4bB6e6E8a658b3955AA67Da4a4b82508146eBb38
NONCE_BASE=${NONCE_BASE:-0}
KEYFILE=$HOME/workspace/wallets/eoa-burner-2026-11-11-backup.txt
HASHES=/tmp/demo-testnet-hashes.txt

# Private key: read from the backup file, never printed, never written anywhere.
PK="0x$(sed -n '4p' "$KEYFILE" | awk '{print $NF}' | sed 's/^0x//')"
: > "$HASHES"

# --- preflight: key matches the actor address ---
DERIVED=$(cast wallet address --private-key "$PK" 2>/dev/null)
if [ "$DERIVED" != "$ACTOR" ]; then echo "FAIL key does not match $ACTOR (got $DERIVED)"; exit 1; fi
echo "actor $ACTOR (key verified, never printed)"

# --- preflight: balances ---
TQDAY=$(cast balance "$ACTOR" --rpc-url $RPC)
TUSD8BAL=$(cast call $TUSD8 'balanceOf(address)(uint256)' $ACTOR --rpc-url $RPC)
echo "tQDAY balance: $TQDAY wei"
echo "tUSD8 balance: $TUSD8BAL (need >= 5000000)"
[ "$TUSD8BAL" -ge 5000000 ] || { echo "FAIL not enough tUSD8 — claim the faucet first"; exit 1; }

send() { # $1=label $2...=cast send args (contract + sig + args); prints "label hash=... gas=..."
  local label="$1"; shift
  local out
  out=$(cast send --rpc-url $RPC --legacy --gas-price 1000000000 --private-key "$PK" --json "$@" 2>/tmp/demo-testnet-err.txt)
  if [ $? -ne 0 ]; then echo "FAIL $label"; cat /tmp/demo-testnet-err.txt; return 1; fi
  local hash gas
  hash=$(echo "$out" | python3 -c "import sys,json;print(json.load(sys.stdin)['transactionHash'])")
  gas=$(cast receipt "$hash" --rpc-url $RPC --json 2>/dev/null | python3 -c "import sys,json;d=json.load(sys.stdin);print(int(d['gasUsed'],16))")
  echo "$label hash=$hash gas=$gas"
  echo "$hash" >> "$HASHES"
  return 0
}

invoice_id() { # $1=nonce -> keccak256(abi.encode(merchant, nonce, chainId))
  cast keccak $(cast abi-encode "f(address,uint256,uint256)" $ACTOR "$1" $CHAIN)
}

verify_id() { # $1=id $2=label — statusOf must return 0 (Created) for a real invoice
  local st
  st=$(cast call $ESCROW 'statusOf(bytes32)(uint8)' "$1" --rpc-url $RPC 2>/dev/null) || { echo "FAIL $2: invoice id $1 not found on-chain"; return 1; }
  echo "$2 id=$1 status=$st"
}

NOW=$(date +%s)
EXPIRY=$((NOW + 7*86400))

# ---- Invoice A: 2 + 2, pay in full, buyer confirms milestone 0 ----
N_A=$NONCE_BASE
ID_A=$(invoice_id $N_A)
send $ACTOR createA $ESCROW "createInvoice(address,(uint256,uint64)[],uint64,string)" $ACTOR "[(2000000,$((NOW+90))),(2000000,$((NOW+150)))]" $EXPIRY "Testnet A: small demo" || exit 1
verify_id $ID_A "invoice A" || exit 1
send $ACTOR approveA $TUSD8 "approve(address,uint256)" $ESCROW 4000000 || exit 1
send $ACTOR payA $ESCROW "pay(bytes32,uint256)" $ID_A 4000000 || exit 1
send $ACTOR confirmA0 $ESCROW "confirmMilestone(bytes32,uint256)" $ID_A 0 || exit 1
echo "A merchant bal: $(cast call $TUSD8 'balanceOf(address)(uint256)' $ACTOR --rpc-url $RPC)"
echo "A status (1=Funded): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_A --rpc-url $RPC)"

# ---- auto-release milestone 1 after its releaseAfter (real time, ~150s) ----
WAIT=$((NOW + 155 - $(date +%s)))
[ "$WAIT" -gt 0 ] && { echo "waiting ${WAIT}s for milestone 1 releaseAfter..."; sleep $WAIT; }
send $ACTOR releaseA1 $ESCROW "releaseMilestone(bytes32,uint256)" $ID_A 1 || exit 1
echo "A status (3=Completed): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_A --rpc-url $RPC)"

# ---- Invoice B: 1, wrong-amount guard, pay, dispute, arbiter refunds ----
N_B=$((NONCE_BASE + 1))
ID_B=$(invoice_id $N_B)
send $ACTOR createB $ESCROW "createInvoice(address,(uint256,uint64)[],uint64,string)" $ACTOR "[(1000000,$((NOW+86400)))]" $EXPIRY "Testnet B: disputed" || exit 1
verify_id $ID_B "invoice B" || exit 1
send $ACTOR approveB $TUSD8 "approve(address,uint256)" $ESCROW 1000000 || exit 1
echo "--- wrong-amount pay on B (must FAIL with WrongAmount) ---"
cast send --rpc-url $RPC --legacy --gas-price 1000000000 --private-key "$PK" $ESCROW "pay(bytes32,uint256)" $ID_B 999999 2>&1 | tail -2
send $ACTOR payB $ESCROW "pay(bytes32,uint256)" $ID_B 1000000 || exit 1
send $ACTOR disputeB $ESCROW "openDispute(bytes32,uint256,string)" $ID_B 0 "Testnet B: not delivered" || exit 1
echo "B status (2=Disputed): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_B --rpc-url $RPC)"
send $ACTOR resolveB $ESCROW "resolveDispute(bytes32,uint256,bool)" $ID_B 0 false || exit 1
echo "B status (4=Refunded): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_B --rpc-url $RPC)"
echo "B buyer bal (refund back): $(cast call $TUSD8 'balanceOf(address)(uint256)' $ACTOR --rpc-url $RPC)"

# ---- Invoice C: 1, gasless payWithAuthorization (buyer signs, relayer submits) ----
N_C=$((NONCE_BASE + 2))
ID_C=$(invoice_id $N_C)
send $ACTOR createC $ESCROW "createInvoice(address,(uint256,uint64)[],uint64,string)" $ACTOR "[(1000000,$((NOW+86400)))]" $EXPIRY "Testnet C: gasless" || exit 1
verify_id $ID_C "invoice C" || exit 1
(cd ~/workspace/aevum-builder/contracts && ESCROW=$ESCROW INVOICE_ID=$ID_C AMOUNT=1000000 BUYER_PRIVATE_KEY="$PK" forge script script/GaslessPayTestnet.s.sol --rpc-url $RPC --broadcast --legacy --sender $ACTOR 2>&1 | grep -E "buyer|relayer|deadline|status" ; echo "gasless rc=$?")
GASLESS_HASH=$(python3 -c "import json;d=json.load(open('/home/hatch/workspace/aevum-builder/contracts/broadcast/GaslessPayTestnet.s.sol/44005/run-latest.json'));print(d['transactions'][0]['hash'])")
GASLESS_GAS=$(cast receipt $GASLESS_HASH --rpc-url $RPC --json | python3 -c "import sys,json;d=json.load(sys.stdin);print(int(d['gasUsed'],16))")
echo "payGaslessC hash=$GASLESS_HASH gas=$GASLESS_GAS"
echo "$GASLESS_HASH" >> "$HASHES"
echo "C status (1=Funded): $(cast call $ESCROW 'statusOf(bytes32)(uint8)' $ID_C --rpc-url $RPC)"
echo "C escrow bal:   $(cast call $TUSD8 'balanceOf(address)(uint256)' $ESCROW --rpc-url $RPC)"
echo "buyer final:    $(cast call $TUSD8 'balanceOf(address)(uint256)' $ACTOR --rpc-url $RPC)"
echo "all hashes in $HASHES"
