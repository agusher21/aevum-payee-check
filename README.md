# Aevum Payee Check

**Confirmation of Payee for stablecoin payments on QDay Aevum testnet.**

Before tUSD8 leaves the payer's wallet, the app verifies the recipient is who they claim to be — on-chain, with a merchant-signed quote and a gasless path. The safety layer IS the product.

## Problem

Traditional stablecoin checkouts (like the Aevum starter kit's `Checkout.sol`) have a critical flaw: anyone can pay any order any amount. `pay(orderId, 1)` marks an order paid for 0.000001 tUSD8 and can front-run the real buyer. The starter kit ships on `isPaid` alone without verifying amount or payer.

## Solution

**Payee Check** fixes this with:

1. **Payee Registry** — Human-readable names mapped to addresses in our own contract (ERC-8004 is not open for this challenge). Only the payee can register/update/revoke themselves.

2. **Merchant-Signed Quotes** — Every order requires an EIP-712 signed quote binding: payee address, payee name, amount, orderId, expiry (1h default). The quote is signed by the payee's private key.

3. **Confirmation of Payee (CHECK screen)** — Before paying, the UI verifies:
   - ✅ Payee is registered and active
   - ✅ Registered name matches quote name
   - ✅ Amount matches quote amount
   - ✅ Quote not expired
   - ✅ Order not already paid by this payer
   - ✅ Order not cancelled
   - Mismatch blocks the Pay button unless payer explicitly overrides

4. **Dual Payment Paths**
   - **Standard**: `approve` + `pay` (payer pays gas)
   - **Gasless**: EIP-3009 `ReceiveWithAuthorization` + server relayer (payer needs no tQDAY)

5. **Spend Caps**
   - Per-payment cap (max single payment to a payee)
   - Per-payee daily cap (max total per day)

6. **Instant Revocation** — Payee can unregister instantly; merchant can cancel orders before payment.

7. **Payment Keys by `keccak256(payer, orderId)`** — Prevents the `pay(orderId, 1)` flaw. Different payers can pay the same orderId independently.

8. **Receipts** — `Paid(orderId, payer, amount)` events with explorer links; activity list reads events with chunked logs (1,000-block limit).

## Architecture

```
┌─────────────┐     ┌──────────────────┐     ┌─────────────────┐
│   Payee     │     │  PayeeRegistry   │     │  PayeeCheckout  │
│  (Merchant) │────▶│  (name ↔ address)│◀───▶│  (orders, caps,  │
└─────────────┘     └──────────────────┘     │   payments)     │
                                              └────────┬────────┘
                                                       │
                    ┌──────────────────────────────────┼──────────────────┐
                    ▼                                  ▼                  ▼
             ┌─────────────┐                  ┌─────────────────┐  ┌─────────────┐
             │   Payer     │                  │    Relayer      │  │   tUSD8     │
             │  (Wallet)   │                  │  (EIP-3009)     │  │  (token)    │
             └─────────────┘                  └─────────────────┘  └─────────────┘
```

### Core Workflows

#### 1. Register Payee
```
Payee calls PayeeRegistry.register("Business Name", "metadata")
→ Emits PayeeRegistered
→ Name → address mapping stored on-chain
```

#### 2. Create Payment Request (Order)
```
Payee creates Quote { payeeAddress, payeeName, amount, orderId, expiry }
Payee signs quote with EIP-712 (domain: PayeeCheckout v1)
Payee calls PayeeCheckout.createOrder(quote, signature)
→ Verifies payee active, quote not expired, signature valid, caps OK
→ Stores order, emits OrderCreated
```

#### 3. Check Before Paying (CHECK Screen)
```
Payer enters payee address / opens payment link
UI calls PayeeCheckout.verifyPaymentRequest(orderId, payer, amount)
→ Returns match/mismatch flags for all safety checks
→ Mismatch blocks Pay unless explicit override
```

#### 4. Pay (Standard)
```
Payer approves tUSD8 to PayeeCheckout (exact amount)
Payer calls pay(orderId, amount)
→ Verifies order exists, not cancelled, not expired, payee active
→ Verifies amount matches quote, caps not exceeded
→ Keys payment by keccak256(payer, orderId)
→ Transfers tokens to payee, emits Paid
```

#### 5. Pay (Gasless)
```
Payer signs EIP-3009 ReceiveWithAuthorization off-chain
Sends signature to relayer API
Relayer simulates, checks caps, submits payWithAuthorization
→ Same on-chain verification as standard path
→ Payer needs no tQDAY
```

#### 6. Receipt & Activity
```
Paid event emitted with orderId, payer, amount
Activity page reads Paid events via chunked eth_getLogs (1,000 blocks)
Explorer links for each transaction
```

## Contracts

| Contract | Address (Testnet) | Deploy Tx |
|----------|-------------------|-----------|
| PayeeRegistry | TBD | TBD |
| PayeeCheckout | TBD | TBD |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` | — |

*Testnet addresses and transaction hashes to be filled after deployment.*

## Deployed Commit

`https://github.com/agusher21/aevum-payee-check/tree/<COMMIT_HASH>`

*Exact commit hash to be filled after deployment.*

## Environment Variables

### Contracts (Foundry)
```bash
# For deploy-aevum
ACCOUNT=<keystore_name>  # Created with: cast wallet import <name> --interactive
MERCHANT=<address>       # Optional, defaults to deployer
```

### Web (Next.js)
```bash
# web/.env.local
NEXT_PUBLIC_NETWORKS=aevum,fork,local
NEXT_PUBLIC_CHECKOUT_AEVUM=<PayeeCheckout address on Aevum>
NEXT_PUBLIC_CHECKOUT_FORK=<PayeeCheckout address on local fork>
NEXT_PUBLIC_CHECKOUT_LOCAL=<PayeeCheckout address on local anvil>
NEXT_PUBLIC_DEPLOY_BLOCK_AEVUM=<block number of deployment on Aevum>
NEXT_PUBLIC_DEPLOY_BLOCK_FORK=<block number of deployment on fork>
NEXT_PUBLIC_REGISTRY_AEVUM=<PayeeRegistry address on Aevum>
NEXT_PUBLIC_REGISTRY_FORK=<PayeeRegistry address on fork>
NEXT_PUBLIC_REGISTRY_LOCAL=<PayeeRegistry address on local anvil>
RELAYER_PRIVATE_KEY=<fresh wallet private key, NOT anvil key>  # For gasless mode
NEXT_PUBLIC_WC_PROJECT_ID=<WalletConnect Project ID>
NEXT_PUBLIC_REPO_URL=https://github.com/agusher21/aevum-payee-check
```

### Relayer
```bash
# Server environment
RELAYER_PRIVATE_KEY=<fresh wallet private key with tQDAY for gas>
RELAYER_DAILY_TX_LIMIT=500  # Optional
TRUSTED_IP_HEADER=x-vercel-forwarded-for  # For Vercel
```

## Quick Start

### Prerequisites
- Foundry (`forge`, `cast`, `anvil`)
- Node.js 22+ and pnpm
- Git

### Local Development

```bash
# 1. Install dependencies
git clone --recursive https://github.com/agusher21/aevum-payee-check
cd aevum-payee-check
pnpm install

# 2. Start local anvil (Shanghai)
make anvil
# In another terminal:
make deploy-local
# Note the Registry and Checkout addresses

# 3. Configure web app
cd web
cp .env.example .env.local
# Edit .env.local with the addresses from step 2

# 4. Start web app
pnpm dev
# Open http://localhost:3000
```

### Local Fork Testing (Real tUSD8)

```bash
# 1. Start Aevum fork (chain 440050)
make fork
# In another terminal:
make deploy-fork
# Note the addresses

# 2. Fund test accounts
make deal TO=<your_address> AMOUNT=100
# Gives 100 tUSD8 + 10 tQDAY for gas

# 3. Configure web app with fork addresses
# 4. Run web app and test end-to-end
```

### Testnet Deployment

```bash
# 1. Create deployer keystore
cast wallet import deployer --interactive
# Enter private key (throwaway testnet key only!)

# 2. Get testnet funds via Discord
# Join QDay Discord, react ✅ in #verify
# Run /faucet <deployer_address> in #faucet
# Returns 1 tQDAY + 5 tUSD8

# 3. Deploy
make deploy-aevum ACCOUNT=deployer

# 4. Fund payer account (for demo)
# Same Discord faucet process for payer address

# 5. Configure web app with testnet addresses
# 5. Deploy to Vercel (Root Directory: web)
```

## Testing

```bash
# Unit tests (no network)
cd contracts
forge test --no-match-path 'test/fork/*' -vv

# Fork tests (requires local fork running on 127.0.0.1:8555)
make fork
# In another terminal:
forge test --match-path 'test/fork/*' --fork-url http://127.0.0.1:8555 -vv

# All tests
forge test -vv
```

### Test Coverage
- **PayeeRegistry**: register/update/revoke, events, fuzz
- **PayeeCheckout**: 
  - Order creation with quote verification
  - Quote validation: wrong amount, wrong payer, expired, replayed
  - Standard pay: amount mismatch, zero amount, cancelled, expired, revoked, already paid
  - Gasless pay: same verifications + signature window, replay protection
  - Caps: per-payment, daily, daily reset
  - CHECK screen: match, unregistered, name mismatch, amount mismatch, expired, paid, cancelled
  - Flaw fix: `pay(orderId, 1)` fails, different payers can pay same orderId
  - Fuzz tests for various amounts

## Safety Controls (Judged 15/100)

| Control | Implementation |
|---------|----------------|
| Least privilege | Only registered payee address receives funds; quote binds name+address+amount+orderId+expiry |
| Spend caps | Per-payment cap + per-payee daily cap (configurable on-chain) |
| Session expiry | Quotes expire (1h default); registration revocable instantly |
| Instant revocation | Payee can unregister; merchant can cancel order before payment |
| Transaction review | CHECK screen shows name, address, amount, expiry, quote validity BEFORE any signature |
| Privacy | No personal data beyond registered display name; no KYC |

## The Flaw This Fixes

The starter kit's `Checkout.sol` lets anyone pay any order any amount:
```solidity
function pay(bytes32 orderId, uint256 amount) external {
    _record(orderId, msg.sender, amount);  // Only checks isPaid(orderId)
    token.safeTransferFrom(msg.sender, merchant, amount);
}
```
`pay(orderId, 1)` marks an order paid for 0.000001 tUSD8 and can front-run the real buyer.

**Payee Check NEVER ships on `isPaid` alone:**
- Compares **amount AND payer**
- Keys payments by `keccak256(payer, orderId)`
- Requires merchant-signed quote
- Uses unguessable order IDs

## Tech Stack

- **Contracts**: Solidity 0.8.24, Foundry, OpenZeppelin
- **EVM**: Shanghai (no Cancun opcodes)
- **Web**: Next.js 16, React 19, wagmi, viem, RainbowKit, TanStack Query
- **Relayer**: Next.js API route, viem, in-memory rate limits
- **Token**: tUSD8 (6 decimals, EIP-2612, EIP-3009, EIP-712 domain "tUSD8" v2)

## Aevum Testnet Specifics

- Chain ID: 44005 (0xABE5)
- RPC: https://rpc-test.qday.info (HTTPS only, no WebSocket)
- Explorer: https://explorer-test.qday.info
- Gas token: tQDAY (~1 gwei)
- `eth_getLogs` limit: 1,000 blocks (use `getLogsChunked`)
- Legacy (type 0) transactions required
- Contract verification not available on explorer (use README for addresses + commit)

## License

MIT — see [LICENSE](LICENSE). Third-party notices in [NOTICE.md](NOTICE.md).

## Acknowledgments

Built on the [Aevum Starter Kit](https://github.com/qday-io/aevum-starter-kit) by PQA Labs.