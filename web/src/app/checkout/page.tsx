import { redirect } from "next/navigation";

/**
 * The starter kit's demo checkout lived here. Payee Check has no demo order:
 * every payment goes through a merchant-signed quote and the CHECK screen,
 * so /checkout forwards to /check (enter an order id, verify, then pay).
 */
export default function CheckoutRedirect() {
  redirect("/check");
}
