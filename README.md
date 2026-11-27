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

8. **Receipts** — `Paid(orderId, payer, payee, amount)` events with explorer links; activity list reads events with chunked logs (1,000-block limit).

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

Deployed to **Aevum testnet (chain 44005)** on 27 Nov 2026 by the throwaway deploy key
`0x67D877De741f0e097bBd21eE2268706de3c3C1ED` (1 tQDAY + 5 tUSD8 from the QDay Discord faucet).
Legacy (type 0) transactions, EVM Shanghai.

| Contract | Address | Deploy tx | Block |
|----------|---------|-----------|-------|
| PayeeRegistry | [`0x2B5B2574eD542B1b0a281FA3d7597C52Fc9C8a16`](https://explorer-test.qday.info/address/0x2B5B2574eD542B1b0a281FA3d7597C52Fc9C8a16) | [`0x19fc3c1c2b6e718a45c53e06628445b418a9f57dc082b31a967778fd6f5bd906`](https://explorer-test.qday.info/tx/0x19fc3c1c2b6e718a45c53e06628445b418a9f57dc082b31a967778fd6f5bd906) | 4189495 |
| PayeeCheckout | [`0x83f888680136Bdc67a745eda54A34B129edcbeAa`](https://explorer-test.qday.info/address/0x83f888680136Bdc67a745eda54A34B129edcbeAa) | [`0x153a2de1d855dcebe94e9a2211123a099c6178a009af7b7601d8f0e0564045d6`](https://explorer-test.qday.info/tx/0x153a2de1d855dcebe94e9a2211123a099c6178a009af7b7601d8f0e0564045d6) | 4189498 |
| tUSD8 | [`0x456569838f1d43009A91ebA4263147Afd7233483`](https://explorer-test.qday.info/address/0x456569838f1d43009A91ebA4263147Afd7233483) | — | — |

Verified on-chain after deploy: `PayeeCheckout.token()` returns tUSD8,
`PayeeCheckout.registry()` returns the deployed PayeeRegistry.
Explorer source verification is not available yet — use the addresses + commit below.

## Deployed Commit

Contracts + web app deployed from commit
[`28e1a4e`](https://github.com/agusher21/aevum-payee-check/tree/28e1a4e)
(`Fix CHECK: Aevum multicall3 is non-standard + viem tuple misread`).
The contract code in that commit is byte-identical to what was deployed
(session 1, commit `fdaf079`, 71/71 unit + 8/8 fork tests passing); the web
app in that commit includes the two live CHECK fixes (multicall disabled —
Aevum's multicall3 returns a non-standard `Result[]` — and the CHECK result
mapped by tuple index instead of named fields).

## Live Demo

- **Vercel:** LIVE since 27 Nov 2026 — [https://aevum-payee-check.vercel.app/](https://aevum-payee-check.vercel.app/)
  (project `aevum-payee-check`, team `tonibanzais-projects`, Root Directory `web`,
  Production branch `main`, deployed from commit `28e1a4e`, deployment
  `dpl_T687V3kgnaSv4693gUMTTDk7QEtj`). Relayer key is set (Secret, Production
  only); `/api/relay?chainId=44005` returns `{"enabled":true}`.
  Local run still works:
  ```bash
  cd web && cp .env.example .env.local   # fill in the addresses from the table above
  pnpm dev                                # http://localhost:3000
  ```
- **End-to-end verified on testnet (27 Nov 2026, scripted, no browser):**
  register payee "Demo Coffee" (tx `0x8ec8c2f0…`, block 4189832) → create order
  1.00 tUSD8 (tx `0x41d377dc…`, block 4189929) → CHECK **match** for the right amount and
  **mismatch** for a wrong amount → standard pay (tx `0x16dc7ad1…`, block 4189941,
  `paidCount` 1) → second order 0.50 tUSD8 → **gasless pay via the relayer**
  (tx `0xe1359890…`, block 4189955, `paidCount` 1). Merchant balance moved exactly
  3.00 → 4.50 tUSD8. The demo payer wallet is `0xcfE49bA80de82156b9B62932f6230694dd64C9C1`
  (funded 2 tUSD8 + 0.05 tQDAY from the deploy key); the gasless relayer is the fresh wallet
  `0xF7bbc7aAAa80e4f3f2eAE3168B2DDC8C4089BCd8` (0.05 tQDAY).

## Design decisions (locked)

- **Multi-payer per orderId is deliberate.** Payments are keyed by `keccak256(payer, orderId)`,
  so different payers can pay the same order independently and a merchant can collect N × amount
  for one order. The base order tracks `paidCount` and cannot be cancelled once anyone has paid.
- **Order ids are single-use.** `createOrder` reverts `OrderAlreadyExists` if any base order
  (pending, paid-by-someone, or cancelled) already uses the id — otherwise stale per-payer
  records from v1 could leak into a v2 order with the same id.
- **Quotes use standard EIP-712.** The payee name is hashed as `keccak256(bytes(name))`,
  so quotes signed with viem/ethers `signTypedData` verify on-chain (domain `PayeeCheckout`, v1).
  A raw `abi.encode` of the string would never match what standard signers produce.
- **Quote expiry is checked at creation, not just at pay time** (`QuoteExpired` if already expired).
- **The double-pay guard is the payer-keyed status check** (`AlreadyPaid` on a second pay by the
  same payer); the base order is never marked paid under the multi-payer design.
- **The relayer trusts the chain, not the caller.** It reads `orderOf(orderId)` and only relays
  the exact quoted amount, checks `isPaid(payer, orderId)`, and locks per payer+order while submitting.

## Environment Variables

### Contracts (Foundry)
```bash
# For deploy-aevum
ACCOUNT=<keystore_name>  # Created with: cast wallet import <name> --interactive
MERCHANT=<address>       # Optional, defaults to deployer
```

### Web (Next.js)
```bash
# web/.env.local — values for the live testnet deployment are in "Contracts" above
NEXT_PUBLIC_NETWORKS=aevum
NEXT_PUBLIC_CHECKOUT_AEVUM=0x83f888680136Bdc67a745eda54A34B129edcbeAa
NEXT_PUBLIC_PAYEE_REGISTRY_AEVUM=0x2B5B2574eD542B1b0a281FA3d7597C52Fc9C8a16
NEXT_PUBLIC_DEPLOY_BLOCK_AEVUM=4189495
NEXT_PUBLIC_REPO_URL=https://github.com/agusher21/aevum-payee-check
RELAYER_PRIVATE_KEY=<fresh wallet private key, NOT an anvil key>  # For gasless mode
TRUSTED_IP_HEADER=x-vercel-forwarded-for  # For Vercel
NEXT_PUBLIC_WC_PROJECT_ID=<WalletConnect Project ID>  # Optional
```
(For a local fork / anvil, use `NEXT_PUBLIC_CHECKOUT_FORK` / `_LOCAL` and
`NEXT_PUBLIC_PAYEE_REGISTRY_FORK` / `_LOCAL` instead — see `web/.env.example`.)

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

# 4. Fund payer account (for demo) — the deploy key sent 2 tUSD8 + 0.05 tQDAY
#    to the demo payer wallet; the gasless relayer is a separate fresh wallet
#    with 0.05 tQDAY (see "Live Demo" above for addresses + tx hashes).

# 5. Configure web app with testnet addresses
# 6. Deploy to Vercel (Root Directory: web) — see vercel-prep.md in the study folder;
#    live at https://aevum-payee-check.vercel.app/ (auto-deploys from main).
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

### Test Coverage (all passing, EVM Shanghai)
- **Unit: 71/71 PASS** — PayeeCheckout 39 + Checkout 11 + PayeeRegistry 21.
- **Fork vs real tUSD8: 8/8 PASS** — standard pay, gasless EIP-3009, the `pay(orderId, 1)`
  flaw regression on the real token, CHECK screen, token identity.
- **End-to-end on testnet (scripted):** register → quote → CHECK match + mismatch →
  standard pay → gasless relay pay → receipts (see "Live Demo").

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