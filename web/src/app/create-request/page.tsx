"use client";

import { useState } from "react";
import { useAccount, useConfig, useSignTypedData, useWriteContract, useWaitForTransactionReceipt, useReadContract } from "wagmi";
import { parseUnits, type Address, type Hash, type Hex } from "viem";
import { keccak256, toHex } from "viem";
import { useNetwork } from "@/lib/network";
import { payeeCheckoutAbi, quoteTypedData, authorizationWindow } from "@aevum-kit/aevum";
import { explain } from "@/lib/errors";
import { CheckIcon, CrossIcon, LoaderIcon, WarnIcon } from "@/components/Icons";
import { newOrderId, orderLabel, short } from "@/lib/order";

type Phase = "idle" | "signing" | "submitting" | "done" | "error";

interface Quote {
  payee: Address;
  payeeName: string;
  amount: bigint;
  orderId: Hex;
  expiry: bigint;
}

export default function CreateRequestPage() {
  const { net } = useNetwork();
  const config = useConfig();
  const { address, isConnected, chainId } = useAccount();
  const onChain = isConnected && chainId === net.chain.id;
  const checkoutAddress = net.checkout;

  // Read payee info from registry
  const { data: payeeData } = useReadContract({
    address: net.payeeRegistry,
    abi: [{
      "inputs": [{"name": "payee", "type": "address"}],
      "name": "getPayeeByAddress",
      "outputs": [{"components": [
        {"name": "name", "type": "string"},
        {"name": "payee", "type": "address"},
        {"name": "metadata", "type": "string"},
        {"name": "active", "type": "bool"},
        {"name": "registeredAt", "type": "uint64"},
        {"name": "updatedAt", "type": "uint64"}
      ], "name": "", "type": "tuple"}],
      "stateMutability": "view",
      "type": "function"
    }],
    functionName: "getPayeeByAddress",
    args: address ? [address] : undefined,
    chainId: net.chain.id,
    query: { enabled: onChain && Boolean(net.payeeRegistry) && Boolean(address) },
  });

  const [amountStr, setAmountStr] = useState("1.00");
  const [expiryHours, setExpiryHours] = useState(1);
  const [phase, setPhase] = useState<Phase>("idle");
  const [error, setError] = useState<string | null>(null);
  const [txHash, setTxHash] = useState<Hash | undefined>(undefined);
  const [createdOrderId, setCreatedOrderId] = useState<Hex | null>(null);
  const [quote, setQuote] = useState<Quote | null>(null);

  const { writeContractAsync } = useWriteContract();
  const { data: receipt } = useWaitForTransactionReceipt({ hash: txHash });
  const { signTypedDataAsync } = useSignTypedData();

  const busy = phase !== "idle" && phase !== "done" && phase !== "error";
  const amount = amountStr ? parseUnits(amountStr, 6) : 0n;
  const canCreate = onChain && checkoutAddress && payeeData?.active && amount > 0n && !busy;

  // Generate order ID
  const [orderId] = useState<Hex>(() => {
    const bytes = crypto.getRandomValues(new Uint8Array(32));
    return keccak256(toHex(bytes));
  });

  // Build quote object
  const quoteData: Quote | null = payeeData?.active ? {
    payee: address!,
    payeeName: payeeData.name,
    amount,
    orderId,
    expiry: BigInt(Math.floor(Date.now() / 1000) + expiryHours * 3600),
  } : null;

  async function onCreateRequest() {
    if (!quoteData || !address || !checkoutAddress) return;
    setError(null);
    setPhase("signing");
    try {
      // 1. Sign the quote with EIP-712
      const { domain, types, primaryType, message } = quoteTypedData(net.chain.id, checkoutAddress, quoteData);
      const signature = await signTypedDataAsync({
        account: address,
        domain,
        types,
        primaryType,
        message,
      });
      setPhase("submitting");
      // 2. Submit to contract
      const hash = await writeContractAsync({
        account: address,
        address: checkoutAddress,
        abi: payeeCheckoutAbi,
        functionName: "createOrder",
        args: [quoteData, signature],
        chainId: net.chain.id,
      });
      setTxHash(hash);
      setPhase("done");
      setCreatedOrderId(orderId);
      setQuote(quoteData);
    } catch (e) {
      setError(explain(e));
      setPhase("error");
    }
  }

  const amountDisplay = amountStr ? parseFloat(amountStr).toFixed(2) : "0.00";

  return (
    <main className="shell">
      <div className="page-head">
        <div>
          <p className="eyebrow">Payee Check · Step 2</p>
          <h1>Create Payment Request</h1>
          <p className="lede">
            Create a signed payment quote for a payer. The quote binds the amount, your name, and an expiry time.
            Share the order ID with the payer to initiate the CHECK screen.
          </p>
        </div>
      </div>

      <div className="row">
        <section className="card stack" aria-label="Create Request" style={{ flex: "1 1 400px", maxWidth: 520 }}>
          {!payeeData?.active ? (
            <div className="notice warn">
              <WarnIcon />
              <strong>Not registered as a payee</strong>
              <span>Register first at <a href="/register-payee">/register-payee</a> to create payment requests.</span>
            </div>
          ) : (
            <>
              <div className="check-top" style={{ alignItems: "baseline" }}>
                <h2>Payment Details</h2>
                <span className="mono" style={{ color: "var(--text-muted)" }}>{orderLabel(orderId)}</span>
              </div>

              <div className="field">
                <label htmlFor="amount">Amount (tUSD8) *</label>
                <input
                  id="amount"
                  type="number"
                  step="0.01"
                  min="0.01"
                  value={amountStr}
                  onChange={(e) => setAmountStr(e.target.value)}
                  placeholder="1.00"
                  disabled={busy}
                  required
                />
              </div>

              <div className="field">
                <label htmlFor="expiry">Quote Expiry (hours) *</label>
                <input
                  id="expiry"
                  type="number"
                  step="1"
                  min="1"
                  max="168"
                  value={expiryHours}
                  onChange={(e) => setExpiryHours(Number(e.target.value) || 1)}
                  disabled={busy}
                  required
                />
                <p className="fine">Default 1 hour. Max 168 hours (1 week).</p>
              </div>

              <div className="lines">
                <div className="line">
                  <span>Payee</span>
                  <span className="num">{payeeData?.name}</span>
                </div>
                <div className="line muted">
                  <span>Address</span>
                  <span className="num mono">{short(address!)}</span>
                </div>
                <div className="line muted">
                  <span>Amount</span>
                  <span className="num">{amountDisplay} tUSD8</span>
                </div>
                <div className="line muted">
                  <span>Expires</span>
                  <span className="num">{expiryHours} hour{expiryHours !== 1 ? "s" : ""}</span>
                </div>
                <div className="rule" />
                <div className="line" style={{ alignItems: "baseline", fontWeight: 600 }}>
                  <span>Order ID</span>
                  <span className="mono">{orderLabel(orderId)}</span>
                </div>
              </div>

              {error && (
                <div className="notice bad" role="alert">
                  <strong>Failed to create request</strong>
                  <span>{error}</span>
                </div>
              )}

              {phase === "done" && txHash && createdOrderId && (
                <div className="notice good" role="status">
                  <div className="row-between">
                    <strong>Payment request created</strong>
                    <span style={{ display: "flex", gap: 16 }}>
                      {net.hasExplorer && (
                        <a href={`https://explorer-test.qday.info/tx/${txHash}`} target="_blank" rel="noreferrer">
                          Explorer
                        </a>
                      )}
                    </span>
                  </div>
                  <p className="fine" style={{ marginTop: 8 }}>
                    Share this Order ID with the payer: <code className="mono">{orderLabel(createdOrderId)}</code>
                    <br />Full ID: <code className="mono">{createdOrderId}</code>
                  </p>
                </div>
              )}

              <button type="button" className="btn big block" disabled={!canCreate} onClick={onCreateRequest}>
                {phase === "signing" && <LoaderIcon />} {phase === "submitting" && <LoaderIcon />}
                {phase === "signing" ? "Signing quote…" : phase === "submitting" ? "Submitting…" : "Create Payment Request"}
              </button>

              <p className="fine">
                The quote is signed with your wallet (EIP-712). It binds your name, address, amount, order ID, and expiry.
                Payers will verify this on the CHECK screen before paying.
              </p>
            </>
          )}
        </section>

        <section className="card stack" aria-label="Flow" style={{ flex: "1 1 340px" }}>
          <h2>Request Flow</h2>
          <ol className="steps">
            <li className="step done">
              <div className="step-dot"><CheckIcon /></div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Registered</span><span className="step-state">Done</span></div>
                <p className="step-who">Payee registered on-chain</p>
              </div>
            </li>
            <li className={phase !== "idle" ? "step active" : "step"}>
              <div className="step-dot">{phase !== "idle" ? <LoaderIcon /> : 2}</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Create Quote</span><span className="step-state">{phase !== "idle" ? "In progress…" : "Next"}</span></div>
                <p className="step-who">Sign EIP-712 quote with amount & expiry</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">3</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Share Order ID</span><span className="step-state">Later</span></div>
                <p className="step-who">Payer enters ID on CHECK screen</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">4</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Payer Pays</span><span className="step-state">Later</span></div>
                <p className="step-who">Standard or gasless payment</p>
              </div>
            </li>
          </ol>
        </section>
      </div>
    </main>
  );
}