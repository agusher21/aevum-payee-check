"use client";

import { useState } from "react";
import { useAccount, useConfig, useWriteContract, useWaitForTransactionReceipt } from "wagmi";
import { parseUnits, type Address, type Hash } from "viem";
import { useNetwork } from "@/lib/network";
import { payeeRegistryAbi } from "@aevum-kit/aevum";
import { explain } from "@/lib/errors";
import { CheckIcon, CrossIcon, LoaderIcon } from "@/components/Icons";

type Phase = "idle" | "working" | "done" | "error";

export default function RegisterPayeePage() {
  const { net } = useNetwork();
  const config = useConfig();
  const { address, isConnected, chainId } = useAccount();
  const onChain = isConnected && chainId === net.chain.id;
  const registryAddress = net.payeeRegistry;

  const [name, setName] = useState("");
  const [metadata, setMetadata] = useState("");
  const [phase, setPhase] = useState<Phase>("idle");
  const [error, setError] = useState<string | null>(null);
  const [txHash, setTxHash] = useState<Hash | undefined>(undefined);

  const { writeContractAsync } = useWriteContract();
  const { data: receipt } = useWaitForTransactionReceipt({ hash: txHash });

  const busy = phase === "working" || (receipt && receipt.status !== "success" && receipt.status !== "reverted");

  async function onRegister() {
    if (!address || !registryAddress || !name.trim()) return;
    setError(null);
    setPhase("working");
    try {
      const hash = await writeContractAsync({
        account: address,
        address: registryAddress,
        abi: payeeRegistryAbi,
        functionName: "register",
        args: [name.trim(), address, metadata.trim() || ""],
        chainId: net.chain.id,
      });
      setTxHash(hash);
      setPhase("done");
    } catch (e) {
      setError(explain(e));
      setPhase("error");
    }
  }

  const canRegister = onChain && registryAddress && name.trim().length > 0 && !busy;

  return (
    <main className="shell">
      <div className="page-head">
        <div>
          <p className="eyebrow">Payee Check · Step 1</p>
          <h1>Register as a Payee</h1>
          <p className="lede">
            Register your business name and address so payers can verify you before sending tUSD8.
            Your name-to-address mapping lives on-chain in the PayeeRegistry.
          </p>
        </div>
      </div>

      <div className="row">
        <section className="card stack" aria-label="Registration" style={{ flex: "1 1 400px", maxWidth: 520 }}>
          <div className="check-top" style={{ alignItems: "baseline" }}>
            <h2>Payee Details</h2>
          </div>

          <div className="field">
            <label htmlFor="name">Display Name *</label>
            <input
              id="name"
              type="text"
              value={name}
              onChange={(e) => setName(e.target.value)}
              placeholder="e.g. Alice's Coffee Shop"
              disabled={busy}
              required
            />
            <p className="fine">Human-readable name shown to payers during verification.</p>
          </div>

          <div className="field">
            <label htmlFor="metadata">Metadata (optional)</label>
            <textarea
              id="metadata"
              value={metadata}
              onChange={(e) => setMetadata(e.target.value)}
              placeholder="e.g. Coffee shop on Main St, open 7-7"
              disabled={busy}
              rows={3}
            />
            <p className="fine">Additional info shown to payers (website, description, etc.).</p>
          </div>

          <div className="field">
            <label>Your Address</label>
            <div className="mono" style={{ padding: "8px 12px", background: "var(--bg)", borderRadius: 6, border: "1px solid var(--line)" }}>
              {address ? `${address.slice(0, 6)}…${address.slice(-4)}` : "Connect wallet"}
            </div>
            <p className="fine">Payments will be sent to this address. Must match the connected wallet.</p>
          </div>

          {error && (
            <div className="notice bad" role="alert">
              <strong>Registration failed</strong>
              <span>{error}</span>
            </div>
          )}

          {phase === "done" && txHash && (
            <div className="notice good" role="status">
              <div className="row-between">
                <strong>Payee registered successfully</strong>
                <span style={{ display: "flex", gap: 16 }}>
                  {net.hasExplorer && (
                    <a href={`https://explorer-test.qday.info/tx/${txHash}`} target="_blank" rel="noreferrer">
                      Explorer
                    </a>
                  )}
                </span>
              </div>
            </div>
          )}

          <button type="button" className="btn big block" disabled={!canRegister} onClick={onRegister}>
            {busy ? (
              <>
                <LoaderIcon /> Registering…
              </>
            ) : (
              "Register Payee"
            )}
          </button>

          <p className="fine">
            Only the connected wallet address can register itself. You can update or revoke your registration later.
          </p>
        </section>

        <section className="card stack" aria-label="How it works" style={{ flex: "1 1 340px" }}>
          <h2>How it works</h2>
          <ol className="steps">
            <li className="step done">
              <div className="step-dot"><CheckIcon /></div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Register</span><span className="step-state">Done</span></div>
                <p className="step-who">Your name + address stored on-chain</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">2</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Create Request</span><span className="step-state">Next</span></div>
                <p className="step-who">Merchant creates signed payment quote</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">3</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Payer Verifies</span><span className="step-state">Later</span></div>
                <p className="step-who">CHECK screen confirms name/amount match</p>
              </div>
            </li>
            <li className="step">
              <div className="step-dot">4</div>
              <div className="step-body">
                <div className="step-top"><span className="step-title">Pay</span><span className="step-state">Later</span></div>
                <p className="step-who">Standard or gasless payment</p>
              </div>
            </li>
          </ol>
        </section>
      </div>
    </main>
  );
}