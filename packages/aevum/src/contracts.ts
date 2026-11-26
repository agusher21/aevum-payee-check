import { parseAbi, type Address } from "viem";

/** tUSD8 on Aevum testnet: a USDC-style token (FiatTokenV2) with 6 decimals, EIP-2612 and EIP-3009. */
export const TUSD8_ADDRESS: Address = "0x456569838f1d43009A91ebA4263147Afd7233483";
export const TUSD8_DECIMALS = 6;

/** EIP-712 domain of tUSD8. MockUSD8 (local) uses the same name and version. */
export function tusd8Domain(chainId: number, verifyingContract: Address) {
  return { name: "tUSD8", version: "2", chainId, verifyingContract } as const;
}

export const erc20Abi = parseAbi([
  "function name() view returns (string)",
  "function symbol() view returns (string)",
  "function decimals() view returns (uint8)",
  "function balanceOf(address) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function approve(address spender, uint256 amount) returns (bool)",
  "function transfer(address to, uint256 amount) returns (bool)",
  "event Transfer(address indexed from, address indexed to, uint256 value)",
]);

export const eip3009Abi = parseAbi([
  "function authorizationState(address authorizer, bytes32 nonce) view returns (bool)",
  "function transferWithAuthorization(address from, address to, uint256 value, uint256 validAfter, uint256 validBefore, bytes32 nonce, uint8 v, bytes32 r, bytes32 s)",
  "function receiveWithAuthorization(address from, address to, uint256 value, uint256 validAfter, uint256 validBefore, bytes32 nonce, uint8 v, bytes32 r, bytes32 s)",
]);

/** ABI of contracts/src/PayeeRegistry.sol. */
export const payeeRegistryAbi = parseAbi([
  "function register(string name, address payee, string metadata)",
  "function update(string name, address newPayee, string metadata)",
  "function revoke(string name)",
  "function getPayee(string name) view returns ((string name, address payee, string metadata, bool active, uint64 registeredAt, uint64 updatedAt))",
  "function getPayeeByAddress(address payee) view returns ((string name, address payee, string metadata, bool active, uint64 registeredAt, uint64 updatedAt))",
  "function isPayeeActive(string name) view returns (bool)",
  "function isPayeeActiveByAddress(address payee) view returns (bool)",
  "function getPayeeAddress(string name) view returns (address)",
  "function getPayeeName(address payee) view returns (string)",
  "function nameHash(string name) view returns (bytes32)",
  "event PayeeRegistered(bytes32 indexed nameHash, string name, address indexed payee, string metadata)",
  "event PayeeUpdated(bytes32 indexed nameHash, string name, address indexed payee, string metadata)",
  "event PayeeRevoked(bytes32 indexed nameHash, address indexed payee)",
  "error NameAlreadyRegistered(bytes32 nameHash)",
  "error PayeeNotFound(bytes32 nameHash)",
  "error AddressAlreadyRegistered(address payee)",
  "error OnlyPayeeCanAct(address payee)",
  "error EmptyName()",
  "error EmptyAddress()",
]);

/** ABI of contracts/src/PayeeCheckout.sol. */
export const payeeCheckoutAbi = parseAbi([
  "function token() view returns (address)",
  "function registry() view returns (address)",
  "function perPaymentCap(address payee) view returns (uint256)",
  "function perPayeeDailyCap(address payee) view returns ((uint256 cap, uint64 day, uint256 spent))",
  "function orders(bytes32 orderId) view returns ((address payee, string payeeName, uint256 amount, bytes32 orderId, uint64 expiry))",
  "function cancelledOrders(bytes32 orderId) view returns (bool)",
  "function createOrder((address payee, string payeeName, uint256 amount, bytes32 orderId, uint64 expiry) quote, bytes signature) returns (bytes32 orderId)",
  "function cancelOrder(bytes32 orderId)",
  "function setPerPaymentCap(address payee, uint256 cap)",
  "function setDailyCap(address payee, uint256 cap)",
  "function pay(bytes32 orderId, uint256 amount)",
  "function payWithAuthorization(bytes32 orderId, address from, uint256 amount, uint256 validAfter, uint256 validBefore, uint8 v, bytes32 r, bytes32 s)",
  "function authorizationNonce(address from, bytes32 orderId) view returns (bytes32)",
  "function paymentOf(address payer, bytes32 orderId) view returns (( (address payee, string payeeName, uint256 amount, bytes32 orderId, uint64 expiry) quote, uint8 status ))",
  "function isPaid(address payer, bytes32 orderId) view returns (bool)",
  "function orderOf(bytes32 orderId) view returns (( (address payee, string payeeName, uint256 amount, bytes32 orderId, uint64 expiry) quote, uint8 status ))",
  "function verifyPaymentRequest(bytes32 orderId, address payer, uint256 amount) view returns (bool isMatch, bool payeeRegistered, bool nameMatches, bool amountMatches, bool notExpired, bool notPaid, bool notCancelled, string payeeName, address payeeAddress)",
  "event OrderCreated(bytes32 indexed orderId, address indexed payee, string payeeName, uint256 amount, uint64 expiry)",
  "event OrderCancelled(bytes32 indexed orderId, address indexed payee)",
  "event Paid(bytes32 indexed orderId, address indexed payer, address indexed payee, uint256 amount)",
  "event PerPaymentCapSet(address indexed payee, uint256 cap)",
  "event DailyCapSet(address indexed payee, uint256 cap)",
  "error AlreadyPaid(bytes32 orderId)",
  "error ZeroAmount()",
  "error ZeroAddress()",
  "error QuoteExpired(uint64 expiry)",
  "error InvalidQuoteSignature()",
  "error QuotePayeeMismatch(address expected, address actual)",
  "error QuoteAmountMismatch(uint256 expected, uint256 actual)",
  "error QuotePayeeNameMismatch(string expected, string actual)",
  "error OrderNotFound(bytes32 orderId)",
  "error OrderCancelledError(bytes32 orderId)",
  "error PayeeNotActive(address payee)",
  "error ExceedsPerPaymentCap(address payee, uint256 cap, uint256 amount)",
  "error ExceedsDailyCap(address payee, uint256 cap, uint256 spent, uint256 amount)",
  "error NotPayeeOrOwner(address caller, address payee)",
]);

/** ABI of contracts/src/Checkout.sol (legacy, for backwards compatibility). */
export const checkoutAbi = parseAbi([
  "function token() view returns (address)",
  "function merchant() view returns (address)",
  "function pay(bytes32 orderId, uint256 amount)",
  "function payWithAuthorization(bytes32 orderId, address from, uint256 amount, uint256 validAfter, uint256 validBefore, uint8 v, bytes32 r, bytes32 s)",
  "function authorizationNonce(bytes32 orderId) view returns (bytes32)",
  "function isPaid(bytes32 orderId) view returns (bool)",
  "function paymentOf(bytes32 orderId) view returns ((address payer, uint64 paidAt, uint256 amount))",
  "event Paid(bytes32 indexed orderId, address indexed payer, uint256 amount)",
  "error AlreadyPaid(bytes32 orderId)",
  "error ZeroAmount()",
  "error ZeroAddress()",
]);