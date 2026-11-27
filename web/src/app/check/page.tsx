"use client";

import { useState, useEffect } from "react";
import { useAccount, useConfig, useWriteContract, useWaitForTransactionReceipt } from "wagmi";
import { parseUnits, type Address, type Hash, type Hex } from "viem";
import { useNetwork } from "@/lib/network";
import { payeeCheckoutAbi, erc20Abi, authorizationWindow, checkoutTypedData, TUSD8_ADDRESS } from "@aevum-kit/aevum";
import { explain } from "@/lib/errors";
import { CheckIcon, CrossIcon, LoaderIcon, WarnIcon } from "@/components/Icons";
import { short } from "@/lib/order";
import { readContract, signTypedData, writeContract, waitForTransactionReceipt, simulateContract } from "wagmi/actions";

type CheckStatus = "idle" | "checking" | "match" | "mismatch";
type PayPhase = "idle" | "working" | "done" | "error";
type PayMode = "gasless" | "standard";

interface CheckResult {
  isMatch: boolean;
  payeeRegistered: boolean;
  nameMatches: boolean;
  amountMatches: boolean;
  notExpired: boolean;
  notPaid: boolean;
  notCancelled: boolean;
  payeeName: string;
  payeeAddress: Address;
}

export default function CheckScreenPage() {
  const { net } = useNetwork();
  const config = useConfig();
  const { address, isConnected, chainId } = useAccount();
  const onChain = isConnected && chainId === net.chain.id;
  const checkoutAddress = net.checkout;
  const token = TUSD8_ADDRESS;

  const [orderId, setOrderId] = useState<Hex>("0x");
  const [amountStr, setAmountStr] = useState("");
  const [checkStatus, setCheckStatus] = useState<CheckStatus>("idle");
  const [checkResult, setCheckResult] = useState<CheckResult | null>(null);
  const [payPhase, setPayPhase] = useState<PayPhase>("idle");
  const [payMode, setPayMode] = useState<PayMode>("gasless");
  const [payError, setPayError] = useState<string | null>(null);
  const [txHash, setTxHash] = useState<Hash | undefined>(undefined);
  const [override, setOverride] = useState(false);

  const { writeContractAsync } = useWriteContract();
  const { data: receipt } = useWaitForTransactionReceipt({ hash: txHash });

  const canCheck = onChain && checkoutAddress && orderId.startsWith("0x") && orderId.length === 66 && amountStr.trim() !== "";

  // Amounts come from a text field: anything unparseable means "not ready yet", never a crash.
  function parseAmount(): bigint | null {
    try {
      return parseUnits(amountStr, 6);
    } catch {
      return null;
    }
  }

  // The Pay section shows on MATCH, or on MISMATCH once the payer explicitly overrides.
  const showPay = checkStatus === "match" || (checkStatus === "mismatch" && override);

  // Run check when orderId or amount changes
  useEffect(() => {
    if (!canCheck) {
      setCheckStatus("idle");
      setCheckResult(null);
      return;
    }
    const amount = parseAmount();
    if (amount === null) {
      setCheckStatus("idle");
      setCheckResult(null);
      return;
    }
    setCheckStatus("checking");
    runCheck(amount);
  }, [orderId, amountStr, canCheck]);

  async function runCheck(amount: bigint) {
    if (!checkoutAddress) return;
    try {
      const raw = await readContract(config, {
        address: checkoutAddress,
        abi: payeeCheckoutAbi,
        functionName: "verifyPaymentRequest",
        args: [orderId, address || "0x0000000000000000000000000000000000000000", amount],
        chainId: net.chain.id,
      }) as unknown as [boolean, boolean, boolean, boolean, boolean, boolean, boolean, string, Address];
      // viem returns flat multi-outputs as a plain ARRAY, not a named object —
      // `raw.isMatch` would always be undefined and CHECK could never show MATCH.
      // (Struct outputs like orderOf DO carry names; flat tuples don't.) Map by index.
      const result: CheckResult = {
        isMatch: raw[0],
        payeeRegistered: raw[1],
        nameMatches: raw[2],
        amountMatches: raw[3],
        notExpired: raw[4],
        notPaid: raw[5],
        notCancelled: raw[6],
        payeeName: raw[7],
        payeeAddress: raw[8],
      };
      setCheckResult(result);
      setCheckStatus(result.isMatch ? "match" : "mismatch");
    } catch (e) {
      setCheckStatus("mismatch");
      setCheckResult(null);
    }
  }

  async function onPay() {
    if (!address || !checkoutAddress || !token || !orderId) return;
    if (!checkResult?.isMatch && !override) return;
    const amount = parseAmount();
    if (amount === null) return;
    setPayError(null);
    setPayPhase("working");
    try {
      let hash: Hash;
      if (payMode === "gasless") {
        // Gasless: sign EIP-3009
        const nonce = await readContract(config, {
          address: checkoutAddress,
          abi: payeeCheckoutAbi,
          functionName: "authorizationNonce",
          args: [address, orderId],
          chainId: net.chain.id,
        });
        const { validAfter, validBefore } = authorizationWindow(600);
        const signature = await signTypedData(config, {
          account: address,
          ...checkoutTypedData(net.chain.id, TUSD8_ADDRESS, {
            from: address,
            to: checkoutAddress,
            value: amount,
            validAfter,
            validBefore,
            nonce,
          }),
        });
        const res = await fetch("/api/relay", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            chainId: net.chain.id,
            orderId,
            from: address,
            amount: amount.toString(),
            validAfter: validAfter.toString(),
            validBefore: validBefore.toString(),
            signature,
          }),
        });
        const data = await res.json() as { hash?: Hash; error?: string };
        if (!res.ok || !data.hash) throw new Error(data.error ?? "Relayer rejected payment");
        hash = data.hash;
      } else {
        // Standard: approve + pay
        const allowance = await readContract(config, {
          address: token,
          abi: erc20Abi,
          functionName: "allowance",
          args: [address, checkoutAddress],
          chainId: net.chain.id,
        });
        if (allowance < amount) {
          const approveHash = await writeContract(config, {
            address: token,
            abi: erc20Abi,
            functionName: "approve",
            args: [checkoutAddress, amount],
            chainId: net.chain.id,
          });
          await waitForTransactionReceipt(config, { hash: approveHash, chainId: net.chain.id });
        }
        const { request } = await simulateContract(config, {
          account: address,
          address: checkoutAddress,
          abi: payeeCheckoutAbi,
          functionName: "pay",
          args: [orderId, amount],
          chainId: net.chain.id,
        });
        hash = await writeContract(config, request);
      }
      setTxHash(hash);
      setPayPhase("done");
    } catch (e) {
      setPayError(explain(e));
      setPayPhase("error");
    }
  }

  const busy = payPhase === "working";

  return (
    <main className="shell">
      <div className="page-head">
        <div>
          <p className="eyebrow">Payee Check · Step 3</p>
          <h1>Check Before You Pay</h1>
          <p className="lede">Enter the Order ID and amount to verify the payment request. The CHECK screen confirms the payee details match before you send any funds.</p>
        </div>
      </div>

      <div className="row">
        <section className="card stack" aria-label="Check Screen" style={{ flex: "1 1 400px", maxWidth: 520 }}>
          <div className="check-top" style={{ alignItems: "baseline" }}>
            <h2>Payment Request</h2>
          </div>

          <div className="field">
            <label htmlFor="orderId">Order ID *</label>
            <input
              id="orderId"
              type="text"
              value={orderId}
              onChange={(e) => setOrderId(e.target.value as Hex)}
              placeholder="0x..."
              disabled={checkStatus === "checking"}
            />
            <p className="fine">Paste the Order ID shared by the merchant.</p>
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
              disabled={checkStatus === "checking"}
            />
          </div>

          <button
            type="button"
            className="btn block"
            disabled={!canCheck || checkStatus === "checking"}
            onClick={() => {
              const amount = parseAmount();
              if (amount !== null) runCheck(amount);
            }}
          >
            {checkStatus === "checking" ? (
              <>
                <LoaderIcon /> Checking…
              </>
            ) : (
              "Run CHECK"
            )}
          </button>

          {checkStatus === "match" && checkResult && (
            <div className="notice good" role="status">
              <div className="row-between">
                <strong>✓ MATCH — Safe to pay</strong>
                <CheckIcon />
              </div>
              <div className="check-details" style={{ marginTop: 12 }}>
                <div className="check-row"><span>Payee registered</span><CheckIcon /></div>
                <div className="check-row"><span>Name matches quote</span><CheckIcon /></div>
                <div className="check-row"><span>Amount matches</span><CheckIcon /></div>
                <div className="check-row"><span>Quote not expired</span><CheckIcon /></div>
                <div className="check-row"><span>Not already paid</span><CheckIcon /></div>
                <div className="check-row"><span>Order not cancelled</span><CheckIcon /></div>
              </div>
              <dl className="kv" style={{ marginTop: 12, fontSize: 13 }}>
                <dt>Payee</dt>
                <dd>{checkResult.payeeName}</dd>
                <dt>Address</dt>
                <dd>{short(checkResult.payeeAddress)}</dd>
                <dt>Order ID</dt>
                <dd className="mono">{orderId}</dd>
              </dl>
            </div>
          )}

          {checkStatus === "mismatch" && (
            <div className="notice bad" role="alert">
              <div className="row-between">
                <strong>✗ MISMATCH — Do not pay unless you're certain</strong>
                <CrossIcon />
              </div>
              {checkResult && (
                <div className="check-details" style={{ marginTop: 12 }}>
                  <div className="check-row"><span>Payee registered</span>{checkResult.payeeRegistered ? <CheckIcon /> : <CrossIcon />}</div>
                  <div className="check-row"><span>Name matches quote</span>{checkResult.nameMatches ? <CheckIcon /> : <CrossIcon />}</div>
                  <div className="check-row"><span>Amount matches</span>{checkResult.amountMatches ? <CheckIcon /> : <CrossIcon />}</div>
                  <div className="check-row"><span>Quote not expired</span>{checkResult.notExpired ? <CheckIcon /> : <CrossIcon />}</div>
                  <div className="check-row"><span>Not already paid</span>{checkResult.notPaid ? <CheckIcon /> : <CrossIcon />}</div>
                  <div className="check-row"><span>Order not cancelled</span>{checkResult.notCancelled ? <CheckIcon /> : <CrossIcon />}</div>
                </div>
              )}
              {!override && (
                <p className="fine" style={{ marginTop: 12 }}>
                  One or more checks failed. Only proceed if you're certain the request is legitimate.
                </p>
              )}
              <label style={{ display: "flex", alignItems: "center", gap: 8, marginTop: 12 }}>
                <input
                  type="checkbox"
                  checked={override}
                  onChange={(e) => setOverride(e.target.checked)}
                />
                <span>I understand the risks and want to proceed anyway</span>
              </label>
            </div>
          )}

          {checkStatus === "idle" && (
            <p className="fine" style={{ textAlign: "center", color: "var(--text-muted)" }}>
              Enter an Order ID and amount, then click <strong>Run CHECK</strong> to verify the payment request.
            </p>
          )}

          {showPay && (
            <div style={{ marginTop: 16, paddingTop: 16, borderTop: "1px solid var(--line)" }}>
              <h3>Pay Now</h3>
              <div className="modes" role="radiogroup" aria-label="Payment mode" style={{ marginBottom: 12 }}>
                {(["gasless", "standard"] as const).map((m) => (
                  <button
                    key={m}
                    type="button"
                    role="radio"
                    className={`mode ${payMode === m ? "" : "secondary"}`}
                    aria-checked={payMode === m}
                    disabled={busy}
                    onClick={() => setPayMode(m)}
                  >
                    <span className="mode-top">{m === "gasless" ? "Gasless" : "Standard"} <span className="tag">{m === "gasless" ? "EIP-3009" : "approve + pay"}</span></span>
                    <span className="mode-desc">{m === "gasless" ? "Sign once, relayer pays gas" : "Two wallet transactions, you pay gas"}</span>
                  </button>
                ))}
              </div>
              {payError && (
                <div className="notice bad" role="alert">
                  <strong>Payment failed</strong>
                  <span>{payError}</span>
                </div>
              )}
              <button
                type="button"
                className="btn big block"
                disabled={busy || (checkStatus !== "match" && !override)}
                onClick={onPay}
              >
                {busy ? <LoaderIcon /> : `Pay ${amountStr} tUSD8`}
              </button>
              {payPhase === "done" && txHash && (
                <div className="notice good" role="status" style={{ marginTop: 12 }}>
                  <strong>Payment successful</strong>
                  <span style={{ display: "flex", gap: 16, marginTop: 8 }}>
                    {net.hasExplorer && (
                      <a href={`https://explorer-test.qday.info/tx/${txHash}`} target="_blank" rel="noreferrer">
                        View on Explorer
                      </a>
                    )}
                    <a href={`/receipts/${orderId}?tx=${txHash}&chain=${net.chain.id}`}>View receipt</a>
                  </span>
                </div>
              )}
            </div>
          )}
        </section>

        <section className="card stack" aria-label="How CHECK works" style={{ flex: "1 1 340px" }}>
          <h2>What CHECK verifies</h2>
          <ol className="steps">
            <li className="step">
              <div className="step-dot">1</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Payee registered</span></div>
                <p className="step-who">Address exists in PayeeRegistry and is active</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">2</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Name matches</span></div>
                <p className="step-who">Quote payeeName equals registry name</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">3</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Amount matches</span></div>
                <p className="step-who">Entered amount equals quote amount</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">4</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Not expired</span></div>
                <p className="step-who">Current time {"<"} quote expiry</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">5</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Not paid</span></div>
                <p className="step-who">This payer hasn't paid this order</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">6</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Not cancelled</span></div>
                <p className="step-who">Merchant hasn't cancelled the order</p>
              </div>
            </li>
          </ol>
          <div className="notice warn" style={{ marginTop: 16 }}>
            <WarnIcon />
            <strong>Mismatch blocks Pay</strong>
            <span>If any check fails, the Pay button is disabled. You must explicitly override to proceed.</span>
          </div>
        </section>
      </div>
    </main>
  );
}