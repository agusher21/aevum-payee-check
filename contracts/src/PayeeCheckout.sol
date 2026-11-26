// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PayeeRegistry} from "./PayeeRegistry.sol";

/// @notice EIP-3009 (USDC-style) signed transfers. tUSD8 on Aevum implements this.
interface IERC3009 {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

/// @title PayeeCheckout
/// @notice Orders with merchant-signed EIP-712 quotes (payee address + payee name + amount + orderId + expiry).
///         Amount AND payer verified on-chain. Standard approve+pay + gasless EIP-3009 paths.
///         Per-payment cap + per-payee daily cap. Order cancel, payee revocation, Paid receipts.
///         Keys payments by keccak256(payer, orderId) — never ships on isPaid alone.
contract PayeeCheckout is EIP712, Ownable {
    using SafeERC20 for IERC20;

    struct Quote {
        address payee;
        string payeeName;
        uint256 amount;
        bytes32 orderId;
        uint64 expiry;
    }

    struct Order {
        Quote quote;
        uint8 status; // 0 = pending, 1 = paid, 2 = cancelled
        uint256 paidCount; // payments recorded against this orderId (base order only; 0 on payer-keyed records)
    }

    struct DailyCap {
        uint256 cap;
        uint64 day;
        uint256 spent;
    }

    IERC20 public immutable token;
    PayeeRegistry public immutable registry;

    mapping(bytes32 payerOrderHash => Order) private _orders;
    mapping(address payee => uint256) public perPaymentCap;
    mapping(address payee => DailyCap) public perPayeeDailyCap;

    event OrderCreated(bytes32 indexed orderId, address indexed payee, string payeeName, uint256 amount, uint64 expiry);
    event OrderCancelled(bytes32 indexed orderId, address indexed payee);
    event Paid(bytes32 indexed orderId, address indexed payer, address indexed payee, uint256 amount);
    event PerPaymentCapSet(address indexed payee, uint256 cap);
    event DailyCapSet(address indexed payee, uint256 cap);

    error AlreadyPaid(bytes32 orderId);
    error OrderAlreadyExists(bytes32 orderId);
    error ZeroAmount();
    error ZeroAddress();
    error QuoteExpired(uint64 expiry);
    error InvalidQuoteSignature();
    error QuotePayeeMismatch(address expected, address actual);
    error QuoteAmountMismatch(uint256 expected, uint256 actual);
    error QuotePayeeNameMismatch(string expected, string actual);
    error OrderNotFound(bytes32 orderId);
    error OrderCancelledError(bytes32 orderId);
    error PayeeNotActive(address payee);
    error ExceedsPerPaymentCap(address payee, uint256 cap, uint256 amount);
    error ExceedsDailyCap(address payee, uint256 cap, uint256 spent, uint256 amount);
    error NotPayeeOrOwner(address caller, address payee);

    bytes32 public constant QUOTE_TYPEHASH =
        keccak256("Quote(address payee,string payeeName,uint256 amount,bytes32 orderId,uint64 expiry)");

    constructor(IERC20 token_, PayeeRegistry registry_) EIP712("PayeeCheckout", "1") Ownable(msg.sender) {
        if (address(token_) == address(0) || address(registry_) == address(0)) revert ZeroAddress();
        token = token_;
        registry = registry_;
    }

    /// @notice Create an order with a merchant-signed quote.
    /// @param quote The quote signed by the payee (merchant).
    /// @param signature EIP-712 signature of the quote by the payee.
    function createOrder(Quote calldata quote, bytes calldata signature) external returns (bytes32 orderId) {
        orderId = quote.orderId;

        // Verify the payee is registered and active
        if (!registry.isPayeeActiveByAddress(quote.payee)) revert PayeeNotActive(quote.payee);

        // Verify the quote signature
        _verifyQuote(quote, signature);

        // OrderIds are single-use: an existing base order (pending, paid-by-someone, or
        // cancelled) blocks re-creation. Re-creating would leave stale per-payer payment
        // records behind (a payer who paid v1 could never pay v2). Ids are unguessable
        // (keccak256 of random bytes), so honest collisions are a non-issue.
        bytes32 baseKey = keccak256(abi.encodePacked(address(0), orderId));
        if (_orders[baseKey].quote.amount != 0) revert OrderAlreadyExists(orderId);

        // Reject quotes that are already expired at creation (not just at pay time).
        if (quote.expiry <= block.timestamp) revert QuoteExpired(quote.expiry);

        // Verify per-payment cap
        uint256 paymentCap = perPaymentCap[quote.payee];
        if (paymentCap > 0 && quote.amount > paymentCap) {
            revert ExceedsPerPaymentCap(quote.payee, paymentCap, quote.amount);
        }

        // Store order - base order keyed by zero address + orderId
        _orders[baseKey] = Order({
            quote: quote,
            status: 0, // pending
            paidCount: 0
        });

        emit OrderCreated(orderId, quote.payee, quote.payeeName, quote.amount, quote.expiry);
    }

    /// @notice Pay for `orderId` with tokens you have approved to this contract.
    ///         Verifies amount AND payer on-chain. Keys payment by keccak256(payer, orderId).
    function pay(bytes32 orderId, uint256 amount) external {
        bytes32 payerOrderHash = _payerOrderHash(msg.sender, orderId);
        _payCommon(payerOrderHash, orderId, msg.sender, amount);
        token.safeTransferFrom(
            msg.sender, _orders[keccak256(abi.encodePacked(address(0), orderId))].quote.payee, amount
        );
    }

    /// @notice Gasless pay via EIP-3009 ReceiveWithAuthorization.
    ///         Buyer signs off-chain, relayer submits. Verifies amount + payer + quote.
    function payWithAuthorization(
        bytes32 orderId,
        address from,
        uint256 amount,
        uint256 validAfter,
        uint256 validBefore,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        bytes32 payerOrderHash = _payerOrderHash(from, orderId);
        _payCommon(payerOrderHash, orderId, from, amount);

        // Verify EIP-3009 authorization window
        if (block.timestamp <= validAfter || block.timestamp >= validBefore) revert QuoteExpired(uint64(validBefore));

        // Verify the nonce matches this payer+order
        bytes32 expectedNonce = _authorizationNonce(from, orderId);
        IERC3009(address(token))
            .receiveWithAuthorization(from, address(this), amount, validAfter, validBefore, expectedNonce, v, r, s);

        // Transfer tokens to payee
        token.safeTransfer(_orders[keccak256(abi.encodePacked(address(0), orderId))].quote.payee, amount);
    }

    /// @notice Cancel an order before payment. Only payee or owner can cancel.
    function cancelOrder(bytes32 orderId) external {
        bytes32 baseKey = keccak256(abi.encodePacked(address(0), orderId));
        Order storage baseOrder = _orders[baseKey];
        if (baseOrder.quote.amount == 0) revert OrderNotFound(orderId);
        if (baseOrder.status != 0) revert OrderCancelledError(orderId); // already paid or cancelled
        // Cannot cancel once anyone has paid: funds already moved and the payment
        // record stands. (The base order is never status 1 under multi-payer, so
        // paidCount is the "has payments" signal.)
        if (baseOrder.paidCount > 0) revert AlreadyPaid(orderId);

        if (msg.sender != baseOrder.quote.payee && msg.sender != owner()) {
            revert NotPayeeOrOwner(msg.sender, baseOrder.quote.payee);
        }

        baseOrder.status = 2; // cancelled
        emit OrderCancelled(orderId, baseOrder.quote.payee);
    }

    /// @notice Set per-payment cap for a payee (max amount per single payment).
    function setPerPaymentCap(address payee, uint256 cap) external onlyOwner {
        if (payee == address(0)) revert ZeroAddress();
        perPaymentCap[payee] = cap;
        emit PerPaymentCapSet(payee, cap);
    }

    /// @notice Set per-payee daily cap (max total per day).
    function setDailyCap(address payee, uint256 cap) external onlyOwner {
        if (payee == address(0)) revert ZeroAddress();
        perPayeeDailyCap[payee] = DailyCap({cap: cap, day: 0, spent: 0});
        emit DailyCapSet(payee, cap);
    }

    /// @notice Get the EIP-3009 nonce a buyer must sign to pay `orderId` as `from`.
    function authorizationNonce(address from, bytes32 orderId) public view returns (bytes32) {
        return _authorizationNonce(from, orderId);
    }

    /// @notice Get payment by payer and orderId (key = keccak256(payer, orderId)).
    function paymentOf(address payer, bytes32 orderId) external view returns (Order memory) {
        return _orders[_payerOrderHash(payer, orderId)];
    }

    /// @notice Check if a specific payer has paid this orderId.
    function isPaid(address payer, bytes32 orderId) external view returns (bool) {
        return _orders[_payerOrderHash(payer, orderId)].status == 1;
    }

    /// @notice Get base order (by orderId only, for lookup).
    function orderOf(bytes32 orderId) external view returns (Order memory) {
        return _orders[keccak256(abi.encodePacked(address(0), orderId))];
    }

    /// @notice CHECK screen: verify a payment request before paying.
    ///         Returns match/mismatch details for the UI.
    ///         This is the core "Confirmation of Payee" safety check.
    function verifyPaymentRequest(bytes32 orderId, address payer, uint256 amount)
        external
        view
        returns (
            bool isMatch,
            bool payeeRegistered,
            bool nameMatches,
            bool amountMatches,
            bool notExpired,
            bool notPaid,
            bool notCancelled,
            string memory payeeName,
            address payeeAddress
        )
    {
        bytes32 baseKey = keccak256(abi.encodePacked(address(0), orderId));
        Order memory baseOrder = _orders[baseKey];
        if (baseOrder.quote.amount == 0) {
            return (false, false, false, false, false, true, true, "", address(0));
        }

        Quote memory quote = baseOrder.quote;
        payeeRegistered = registry.isPayeeActiveByAddress(quote.payee);
        nameMatches = payeeRegistered
            && (keccak256(abi.encodePacked(registry.getPayeeName(quote.payee)))
                    == keccak256(abi.encodePacked(quote.payeeName)));
        amountMatches = amount == quote.amount;
        notExpired = block.timestamp < quote.expiry;
        notPaid = _orders[_payerOrderHash(payer, orderId)].status != 1;
        notCancelled = baseOrder.status != 2;
        payeeName = registry.getPayeeName(quote.payee);
        payeeAddress = quote.payee;

        isMatch = payeeRegistered && nameMatches && amountMatches && notExpired && notPaid && notCancelled;
    }

    function _verifyQuote(Quote calldata quote, bytes calldata signature) internal view {
        // Recover signer from signature. Standard EIP-712 encoding: string fields are
        // hashed (keccak256(bytes(name))) so quotes can be signed with normal tooling
        // (viem/ethers signTypedData). A raw abi.encode of the string would NOT match
        // what standard signers produce and every quote would fail in production.
        bytes32 structHash = keccak256(
            abi.encode(
                QUOTE_TYPEHASH,
                quote.payee,
                keccak256(bytes(quote.payeeName)),
                quote.amount,
                quote.orderId,
                quote.expiry
            )
        );
        bytes32 digest = _hashTypedDataV4(structHash);
        address signer = ECDSA.recover(digest, signature);

        // Verify signer matches quote payee
        if (signer != quote.payee) revert InvalidQuoteSignature();

        // Verify payee name matches registry
        string memory registeredName = registry.getPayeeName(quote.payee);
        if (keccak256(abi.encodePacked(registeredName)) != keccak256(abi.encodePacked(quote.payeeName))) {
            revert QuotePayeeNameMismatch(registeredName, quote.payeeName);
        }
    }

    function _payCommon(bytes32 payerOrderHash, bytes32 orderId, address payer, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();

        bytes32 baseKey = keccak256(abi.encodePacked(address(0), orderId));
        Order storage baseOrder = _orders[baseKey];
        if (baseOrder.quote.amount == 0) revert OrderNotFound(orderId);
        // NOTE: no `baseOrder.status == 1` check here — under the multi-payer design the
        // base order is never marked paid (only per-payer records are). The double-pay
        // guard is the payer-keyed status check below.
        if (baseOrder.status == 2) revert OrderCancelledError(orderId);
        if (block.timestamp >= baseOrder.quote.expiry) revert QuoteExpired(baseOrder.quote.expiry);
        if (!registry.isPayeeActiveByAddress(baseOrder.quote.payee)) revert PayeeNotActive(baseOrder.quote.payee);
        if (amount != baseOrder.quote.amount) revert QuoteAmountMismatch(baseOrder.quote.amount, amount);

        // Check per-payment cap
        uint256 paymentCap = perPaymentCap[baseOrder.quote.payee];
        if (paymentCap > 0 && amount > paymentCap) {
            revert ExceedsPerPaymentCap(baseOrder.quote.payee, paymentCap, amount);
        }

        // Check daily cap
        _checkDailyCap(baseOrder.quote.payee, amount);

        // Check if already paid by THIS payer (keyed by payer + orderId).
        // This is the double-pay guard: the base order stays "pending" so other
        // payers can still pay the same orderId (deliberate multi-payer design).
        if (_orders[payerOrderHash].status == 1) revert AlreadyPaid(orderId);

        // Record payment keyed by payer+orderId
        _orders[payerOrderHash] = Order({
            quote: baseOrder.quote,
            status: 1, // paid
            paidCount: 0
        });

        // Track that the base order has received a payment (blocks later cancel).
        baseOrder.paidCount += 1;

        // Update daily spend
        _updateDailySpend(baseOrder.quote.payee, amount);

        emit Paid(orderId, payer, baseOrder.quote.payee, amount);
    }

    function _checkDailyCap(address payee, uint256 amount) internal {
        DailyCap storage cap = perPayeeDailyCap[payee];
        if (cap.cap == 0) return; // no daily cap set

        uint64 today = uint64(block.timestamp / 1 days);
        if (cap.day != today) {
            cap.day = today;
            cap.spent = 0;
        }

        if (cap.spent + amount > cap.cap) {
            revert ExceedsDailyCap(payee, cap.cap, cap.spent, amount);
        }
    }

    function _updateDailySpend(address payee, uint256 amount) internal {
        DailyCap storage cap = perPayeeDailyCap[payee];
        if (cap.cap == 0) return;

        uint64 today = uint64(block.timestamp / 1 days);
        if (cap.day != today) {
            cap.day = today;
            cap.spent = amount;
        } else {
            cap.spent += amount;
        }
    }

    function _payerOrderHash(address payer, bytes32 orderId) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(payer, orderId));
    }

    function _authorizationNonce(address from, bytes32 orderId) internal view returns (bytes32) {
        return keccak256(abi.encode(address(this), from, orderId));
    }
}
