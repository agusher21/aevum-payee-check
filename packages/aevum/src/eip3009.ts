import type { Address, Hex } from "viem";
import { tusd8Domain } from "./contracts";

/** EIP-712 types for the message a buyer signs to pay `Checkout.payWithAuthorization` / `PayeeCheckout.payWithAuthorization`. */
export const receiveWithAuthorizationTypes = {
  ReceiveWithAuthorization: [
    { name: "from", type: "address" },
    { name: "to", type: "address" },
    { name: "value", type: "uint256" },
    { name: "validAfter", type: "uint256" },
    { name: "validBefore", type: "uint256" },
    { name: "nonce", type: "bytes32" },
  ],
} as const;

export interface CheckoutAuthorization {
  from: Address;
  /** Must be the Checkout contract. */
  to: Address;
  value: bigint;
  validAfter: bigint;
  validBefore: bigint;
  /** Must be `Checkout.authorizationNonce(orderId)` or `PayeeCheckout.authorizationNonce(from, orderId)`. */
  nonce: Hex;
}

/**
 * Typed data for `signTypedData` (viem / wagmi). Pass the result straight to the wallet.
 *
 *   const sig = await walletClient.signTypedData({ account, ...checkoutTypedData(...) })
 */
export function checkoutTypedData(chainId: number, token: Address, message: CheckoutAuthorization) {
  return {
    domain: tusd8Domain(chainId, token),
    types: receiveWithAuthorizationTypes,
    primaryType: "ReceiveWithAuthorization" as const,
    message,
  };
}

/** EIP-712 types for the merchant-signed quote in PayeeCheckout. */
export const quoteTypes = {
  Quote: [
    { name: "payee", type: "address" },
    { name: "payeeName", type: "string" },
    { name: "amount", type: "uint256" },
    { name: "orderId", type: "bytes32" },
    { name: "expiry", type: "uint64" },
  ],
} as const;

export interface QuoteMessage {
  payee: Address;
  payeeName: string;
  amount: bigint;
  orderId: Hex;
  expiry: bigint;
}

/** EIP-712 domain for PayeeCheckout (name: "PayeeCheckout", version: "1"). */
export function payeeCheckoutDomain(chainId: number, verifyingContract: Address) {
  return { name: "PayeeCheckout", version: "1", chainId, verifyingContract } as const;
}

/**
 * Typed data for signing a merchant quote.
 */
export function quoteTypedData(chainId: number, checkout: Address, message: QuoteMessage) {
  return {
    domain: payeeCheckoutDomain(chainId, checkout),
    types: quoteTypes,
    primaryType: "Quote" as const,
    message,
  };
}

/** A signature window that is valid at once (validAfter = 0, so clock drift can't reject it) and lasts `seconds`. */
export function authorizationWindow(seconds = 600, nowMs = Date.now()) {
  const now = BigInt(Math.floor(nowMs / 1000));
  return { validAfter: 0n, validBefore: now + BigInt(seconds) };
}
