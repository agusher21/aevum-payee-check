"use client";

import { addressUrl, payeeCheckoutAbi, txUrl } from "@aevum-kit/aevum";
import Link from "next/link";
import { useParams, useSearchParams } from "next/navigation";
import { formatUnits, isHash, isHex, parseEventLogs, type Hex } from "viem";
import { useReadContract, useTransactionReceipt } from "wagmi";
import { useToken } from "@/components/useToken";
import { networkByChainId } from "@/lib/env";
import { useNetwork } from "@/lib/network";
import { orderLabel } from "@/lib/order";

export default function ReceiptPage() {
  const { net: appNet } = useNetwork();
  const params = useParams<{ orderId: string }>();
  const search = useSearchParams();
  // Receipt links carry their chain, so they still work after you switch networks.
  const net = networkByChainId(Number(search.get("chain"))) ?? appNet;
  const appChain = net.chain;
  const checkoutAddress = net.checkout;
  const hasExplorer = net.hasExplorer;
  const orderId = params.orderId;
  const rawTx = search.get("tx");
  // Anything else in ?tx= is ignored, never shown: a receipt must not display text from the URL.
  const tx = rawTx && isHash(rawTx) ? rawTx : undefined;
  const validOrder = isHex(orderId) && orderId.length === 66;
  const token = useToken();

  // The base order holds the merchant-signed quote (payee, name, amount, expiry),
  // its status (0 pending, 2 cancelled) and how many payers have paid it.
  const order = useReadContract({
    address: checkoutAddress,
    abi: payeeCheckoutAbi,
    functionName: "orderOf",
    args: validOrder ? [orderId as Hex] : undefined,
    chainId: appChain.id,
    query: { enabled: validOrder && Boolean(checkoutAddress) },
  });
  const receipt = useTransactionReceipt({ hash: tx, chainId: appChain.id, query: { enabled: Boolean(tx) } });

  if (!validOrder) {
    return (
      <main className="shell">
        <h1>Receipt not found</h1>
        <p className="lede">That order id isn&apos;t valid. Order ids are 32-byte hex values (0x + 64 characters).</p>
      </main>
    );
  }

  const o = order.data;
  const exists = Boolean(o && o.quote.amount > 0n);
  const cancelled = exists && o!.status === 2;
  const paidCount = exists ? Number(o!.paidCount) : 0;
  const paid = paidCount > 0;
  const expected = exists ? o!.quote.amount : 0n;
  // Only show transaction details if that transaction really emitted Paid for this order.
  const paidLog =
    receipt.data && checkoutAddress
      ? parseEventLogs({ abi: payeeCheckoutAbi, logs: receipt.data.logs, eventName: "Paid" }).find(
          (l) => l.address.toLowerCase() === checkoutAddress.toLowerCase() && l.args.orderId.toLowerCase() === orderId.toLowerCase(),
        )
      : undefined;
  const txMatches = Boolean(paidLog);
  // The amount in this transaction must equal the quoted amount — "paid" alone proves nothing.
  const txAmountMatches = txMatches && paidLog!.args.amount === expected;

  return (
    <main className="shell" style={{ maxWidth: 760 }}>
      <div>
        <p className="eyebrow">Receipt · read from {appChain.name}</p>
        <h1>Order {orderLabel(orderId as Hex)}</h1>
      </div>

      <section className="card stack">
        {!checkoutAddress ? (
          <div className="stack">
            <span className="status-pill warn">Can&apos;t check</span>
            <p style={{ color: "var(--text-muted)" }}>No PayeeCheckout is configured for {appChain.name} in this app.</p>
          </div>
        ) : order.isLoading ? (
          <p className="empty">Reading PayeeCheckout.orderOf…</p>
        ) : order.isError ? (
          <div className="stack">
            <span className="status-pill warn">Can&apos;t check</span>
            <p style={{ color: "var(--text-muted)" }}>
              Couldn&apos;t read the order from {appChain.name}. The RPC may be busy.{" "}
              <button type="button" className="btn small" onClick={() => order.refetch()}>
                Try again
              </button>
            </p>
          </div>
        ) : !exists ? (
          <div className="stack">
            <span className="status-pill warn">No such order</span>
            <p style={{ color: "var(--text-muted)" }}>
              No payment request with this id exists on {appChain.name}. Check the order id — orders are single-use and ids are unguessable.
            </p>
          </div>
        ) : (
          <>
            <div className="check-top" style={{ alignItems: "center" }}>
              <span className={`status-pill ${cancelled ? "warn" : paid ? "good" : "warn"}`}>
                {cancelled ? "Cancelled" : paid ? `Paid × ${paidCount}` : "Awaiting payment"}
              </span>
              <span className="fine">Expires {new Date(Number(o!.quote.expiry) * 1000).toLocaleString()}</span>
            </div>
            <div className="receipt-amount">
              {formatUnits(expected, token.decimals)} <small style={{ fontSize: "0.4em", color: "var(--text-muted)" }}>{token.symbol}</small>
            </div>
            <dl className="kv">
              <dt>Order id</dt>
              <dd>{orderId}</dd>
              <dt>Payee</dt>
              <dd>
                {o!.quote.payeeName} (
                {hasExplorer ? <a href={addressUrl(o!.quote.payee)} target="_blank" rel="noreferrer">{o!.quote.payee}</a> : o!.quote.payee})
              </dd>
              <dt>PayeeCheckout</dt>
              <dd>{checkoutAddress}</dd>
              <dt>Payments received</dt>
              <dd>{paidCount}</dd>
              {paidLog && (
                <>
                  <dt>This transaction paid</dt>
                  <dd>
                    {formatUnits(paidLog.args.amount, token.decimals)} {token.symbol} from{" "}
                    {hasExplorer ? (
                      <a href={addressUrl(paidLog.args.payer)} target="_blank" rel="noreferrer">{paidLog.args.payer}</a>
                    ) : (
                      paidLog.args.payer
                    )}{" "}
                    {txAmountMatches ? "(matches the quote)" : "(does NOT match the quote — do not treat as settled)"}
                  </dd>
                </>
              )}
              {txMatches && receipt.data && (
                <>
                  <dt>Block</dt>
                  <dd>{receipt.data.blockNumber.toString()}</dd>
                  <dt>Gas used</dt>
                  <dd>{receipt.data.gasUsed.toString()}</dd>
                  <dt>Submitted by</dt>
                  <dd>{receipt.data.from}</dd>
                  <dt>Transaction</dt>
                  <dd>{hasExplorer ? <a href={txUrl(tx!)} target="_blank" rel="noreferrer">{tx}</a> : tx}</dd>
                </>
              )}
            </dl>
            {tx && receipt.data && !txMatches && (
              <p className="fine">The transaction in this link isn&apos;t the payment for this order, so it isn&apos;t shown.</p>
            )}
            {txMatches && receipt.data && paidLog && receipt.data.from.toLowerCase() !== paidLog.args.payer.toLowerCase() && (
              <p className="fine">The payer didn&apos;t send this transaction: a relayer submitted the payer&apos;s signature (gasless mode).</p>
            )}
          </>
        )}
      </section>

      <p className="fine">
        This page trusts nothing but the chain: it calls <code>PayeeCheckout.orderOf(orderId)</code> and checks the amount against the
        merchant-signed quote. Your backend should do the same before it ships an order. <Link href="/create-request">New payment request</Link>
      </p>
    </main>
  );
}
