// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PayeeRegistry} from "../src/PayeeRegistry.sol";
import {PayeeCheckout} from "../src/PayeeCheckout.sol";
import {MockUSD8} from "../src/mocks/MockUSD8.sol";
import {Signing} from "./Signing.sol";

/// @notice Unit tests for PayeeCheckout (MockUSD8 stands in for the real tUSD8).
///         Covers the brief's verification list: quote verification (wrong-amount,
///         wrong-payer, expired, replayed), caps, cancel, and the gasless EIP-3009 path.
///         Plus the review-point decisions: multi-payer per orderId is deliberate,
///         orderIds are single-use, quotes are rejected when already expired at
///         creation, and the double-pay guard is the payer-keyed status check.
contract PayeeCheckoutTest is Test {
    MockUSD8 token;
    PayeeRegistry registry;
    PayeeCheckout checkout;

    address merchant;
    uint256 merchantKey;
    address buyer1;
    uint256 buyer1Key;
    address buyer2;
    uint256 buyer2Key;
    address relayer = makeAddr("relayer");
    address stranger = makeAddr("stranger");

    bytes32 constant ORDER = keccak256("order-1");
    bytes32 constant ORDER2 = keccak256("order-2");
    uint256 constant PRICE = 5e6; // 5 tUSD8 (6 decimals)
    string constant NAME = "Alice's Shop";

    function setUp() public {
        (merchant, merchantKey) = makeAddrAndKey("merchant");
        (buyer1, buyer1Key) = makeAddrAndKey("buyer1");
        (buyer2, buyer2Key) = makeAddrAndKey("buyer2");

        token = new MockUSD8();
        registry = new PayeeRegistry();
        checkout = new PayeeCheckout(IERC20(address(token)), registry);

        vm.prank(merchant);
        registry.register(NAME, merchant, "Coffee shop");

        token.mint(buyer1, 100e6);
        token.mint(buyer2, 100e6);
    }

    // ---------- helpers ----------

    function _quote(bytes32 orderId, uint256 amount, uint64 expiry) internal view returns (PayeeCheckout.Quote memory) {
        return PayeeCheckout.Quote({payee: merchant, payeeName: NAME, amount: amount, orderId: orderId, expiry: expiry});
    }

    /// @dev Signs a quote with standard EIP-712 encoding (what viem/ethers produce).
    function _signQuote(PayeeCheckout.Quote memory q, uint256 key) internal view returns (bytes memory) {
        bytes32 domainSeparator = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes("PayeeCheckout")),
                keccak256(bytes("1")),
                block.chainid,
                address(checkout)
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(checkout.QUOTE_TYPEHASH(), q.payee, keccak256(bytes(q.payeeName)), q.amount, q.orderId, q.expiry)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _createOrder(bytes32 orderId, uint256 amount, uint64 expiry) internal returns (bytes32) {
        PayeeCheckout.Quote memory q = _quote(orderId, amount, expiry);
        return checkout.createOrder(q, _signQuote(q, merchantKey));
    }

    function _createOrderDefault() internal returns (bytes32) {
        return _createOrder(ORDER, PRICE, uint64(block.timestamp + 1 hours));
    }

    function _signAuth(address from, uint256 key, bytes32 orderId, uint256 value, uint256 validBefore)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        Signing.Auth memory a = Signing.Auth({
            from: from,
            to: address(checkout),
            value: value,
            validAfter: 0,
            validBefore: validBefore,
            nonce: checkout.authorizationNonce(from, orderId)
        });
        return Signing.signReceive(vm, key, token.DOMAIN_SEPARATOR(), a);
    }

    // ---------- createOrder ----------

    function test_createOrder_success() public {
        vm.expectEmit(true, true, false, true, address(checkout));
        emit PayeeCheckout.OrderCreated(ORDER, merchant, NAME, PRICE, uint64(block.timestamp + 1 hours));

        bytes32 orderId = _createOrderDefault();
        assertEq(orderId, ORDER);

        PayeeCheckout.Order memory o = checkout.orderOf(ORDER);
        assertEq(o.quote.amount, PRICE);
        assertEq(o.quote.payee, merchant);
        assertEq(o.status, 0);
        assertEq(o.paidCount, 0);
    }

    function test_createOrder_revertsDuplicateOrderId() public {
        _createOrderDefault();

        // Same orderId, fresh signature: orderIds are single-use.
        PayeeCheckout.Quote memory q = _quote(ORDER, PRICE, uint64(block.timestamp + 2 hours));
        bytes memory sig = _signQuote(q, merchantKey);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.OrderAlreadyExists.selector, ORDER));
        checkout.createOrder(q, sig);
    }

    function test_createOrder_revertsDuplicateAfterCancel() public {
        _createOrderDefault();

        vm.prank(merchant);
        checkout.cancelOrder(ORDER);

        // Even a cancelled orderId can never be re-created (stale per-payer
        // payment records from v1 would otherwise leak into v2).
        PayeeCheckout.Quote memory q = _quote(ORDER, PRICE, uint64(block.timestamp + 2 hours));
        bytes memory sig = _signQuote(q, merchantKey);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.OrderAlreadyExists.selector, ORDER));
        checkout.createOrder(q, sig);
    }

    function test_createOrder_revertsExpiredQuote() public {
        uint64 past = uint64(block.timestamp - 1);
        PayeeCheckout.Quote memory q = _quote(ORDER, PRICE, past);
        bytes memory sig = _signQuote(q, merchantKey);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteExpired.selector, past));
        checkout.createOrder(q, sig);
    }

    function test_createOrder_revertsQuoteExpiringNow() public {
        uint64 now_ = uint64(block.timestamp);
        PayeeCheckout.Quote memory q = _quote(ORDER, PRICE, now_);
        bytes memory sig = _signQuote(q, merchantKey);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteExpired.selector, now_));
        checkout.createOrder(q, sig);
    }

    function test_createOrder_revertsBadSignature() public {
        // Quote signed by someone who is not the payee.
        PayeeCheckout.Quote memory q = _quote(ORDER, PRICE, uint64(block.timestamp + 1 hours));
        bytes memory sig = _signQuote(q, buyer1Key);
        vm.expectRevert(PayeeCheckout.InvalidQuoteSignature.selector);
        checkout.createOrder(q, sig);
    }

    function test_createOrder_revertsNameMismatch() public {
        // Quote names a different business than the registry has for this address.
        PayeeCheckout.Quote memory q = PayeeCheckout.Quote({
            payee: merchant,
            payeeName: "Bob's Store",
            amount: PRICE,
            orderId: ORDER,
            expiry: uint64(block.timestamp + 1 hours)
        });
        bytes memory sig = _signQuote(q, merchantKey);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuotePayeeNameMismatch.selector, NAME, "Bob's Store"));
        checkout.createOrder(q, sig);
    }

    function test_createOrder_revertsUnregisteredPayee() public {
        (address ghost, uint256 ghostKey) = makeAddrAndKey("ghost");
        PayeeCheckout.Quote memory q = PayeeCheckout.Quote({
            payee: ghost,
            payeeName: "Ghost Shop",
            amount: PRICE,
            orderId: ORDER,
            expiry: uint64(block.timestamp + 1 hours)
        });
        bytes memory sig = _signQuote(q, ghostKey);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.PayeeNotActive.selector, ghost));
        checkout.createOrder(q, sig);
    }

    function test_createOrder_revertsExceedsPerPaymentCap() public {
        checkout.setPerPaymentCap(merchant, PRICE - 1);
        PayeeCheckout.Quote memory q = _quote(ORDER, PRICE, uint64(block.timestamp + 1 hours));
        bytes memory sig = _signQuote(q, merchantKey);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.ExceedsPerPaymentCap.selector, merchant, PRICE - 1, PRICE));
        checkout.createOrder(q, sig);
    }

    // ---------- pay (approve + call) ----------

    function test_pay_success() public {
        _createOrderDefault();

        vm.startPrank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.expectEmit(true, true, true, true, address(checkout));
        emit PayeeCheckout.Paid(ORDER, buyer1, merchant, PRICE);
        checkout.pay(ORDER, PRICE);
        vm.stopPrank();

        assertEq(token.balanceOf(merchant), PRICE);
        assertEq(token.balanceOf(buyer1), 100e6 - PRICE);
        assertEq(token.balanceOf(address(checkout)), 0);
        assertTrue(checkout.isPaid(buyer1, ORDER));
        assertEq(checkout.orderOf(ORDER).paidCount, 1);
    }

    function test_pay_revertsOnTinyAmount_flawFix() public {
        // The starter kit flaw: pay(orderId, 1) marked an order paid for 0.000001
        // tUSD8 and could front-run the real buyer. Payee Check compares amount.
        _createOrderDefault();

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteAmountMismatch.selector, PRICE, 1));
        checkout.pay(ORDER, 1);
        assertFalse(checkout.isPaid(buyer1, ORDER));
    }

    function test_pay_revertsWrongAmount() public {
        _createOrderDefault();

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteAmountMismatch.selector, PRICE, PRICE - 1));
        checkout.pay(ORDER, PRICE - 1);
    }

    function test_pay_revertsDoublePay_samePayer() public {
        // The double-pay guard is the payer-keyed status check (the base order is
        // never marked paid under the multi-payer design).
        _createOrderDefault();

        vm.startPrank(buyer1);
        token.approve(address(checkout), 2 * PRICE);
        checkout.pay(ORDER, PRICE);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.AlreadyPaid.selector, ORDER));
        checkout.pay(ORDER, PRICE);
        vm.stopPrank();
    }

    function test_pay_allowsDifferentPayer() public {
        // Multi-payer per orderId is deliberate (README): a payment link can be
        // paid by N distinct payers, each paying the full quoted amount.
        _createOrderDefault();

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        checkout.pay(ORDER, PRICE);

        vm.prank(buyer2);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer2);
        checkout.pay(ORDER, PRICE);

        assertEq(token.balanceOf(merchant), 2 * PRICE);
        assertTrue(checkout.isPaid(buyer1, ORDER));
        assertTrue(checkout.isPaid(buyer2, ORDER));
        assertEq(checkout.orderOf(ORDER).paidCount, 2);
    }

    function test_pay_revertsAfterExpiry() public {
        uint64 expiry = uint64(block.timestamp + 1 hours);
        _createOrder(ORDER, PRICE, expiry);

        vm.warp(expiry); // quote valid while block.timestamp < expiry
        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteExpired.selector, expiry));
        checkout.pay(ORDER, PRICE);
    }

    function test_pay_revertsCancelled() public {
        _createOrderDefault();

        vm.prank(merchant);
        checkout.cancelOrder(ORDER);

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.OrderCancelledError.selector, ORDER));
        checkout.pay(ORDER, PRICE);
    }

    function test_pay_revertsAfterPayeeRevoked() public {
        _createOrderDefault();

        vm.prank(merchant);
        registry.revoke(NAME);

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.PayeeNotActive.selector, merchant));
        checkout.pay(ORDER, PRICE);
    }

    function test_pay_revertsZeroAmount() public {
        _createOrderDefault();
        vm.prank(buyer1);
        vm.expectRevert(PayeeCheckout.ZeroAmount.selector);
        checkout.pay(ORDER, 0);
    }

    function test_pay_revertsUnknownOrder() public {
        vm.prank(buyer1);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.OrderNotFound.selector, ORDER));
        checkout.pay(ORDER, PRICE);
    }

    function test_pay_revertsWithoutApproval() public {
        _createOrderDefault();
        vm.prank(buyer1);
        vm.expectRevert();
        checkout.pay(ORDER, PRICE);
        assertFalse(checkout.isPaid(buyer1, ORDER));
    }

    // ---------- cancel ----------

    function test_cancel_success() public {
        _createOrderDefault();

        vm.expectEmit(true, true, false, true, address(checkout));
        emit PayeeCheckout.OrderCancelled(ORDER, merchant);
        vm.prank(merchant);
        checkout.cancelOrder(ORDER);

        assertEq(checkout.orderOf(ORDER).status, 2);
    }

    function test_cancel_revertsAfterPayment() public {
        // Once anyone has paid, cancel is blocked: funds already moved and the
        // payment record stands. (paidCount is the "has payments" signal, since
        // the base order is never status 1 under multi-payer.)
        _createOrderDefault();

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        checkout.pay(ORDER, PRICE);

        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.AlreadyPaid.selector, ORDER));
        checkout.cancelOrder(ORDER);
    }

    function test_cancel_revertsNotPayeeOrOwner() public {
        _createOrderDefault();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.NotPayeeOrOwner.selector, stranger, merchant));
        checkout.cancelOrder(ORDER);
    }

    function test_cancel_revertsUnknownOrder() public {
        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.OrderNotFound.selector, ORDER));
        checkout.cancelOrder(ORDER);
    }

    // ---------- caps ----------

    function test_perPaymentCap_enforcedAtPay() public {
        checkout.setPerPaymentCap(merchant, PRICE);
        _createOrderDefault();

        // Owner lowers the cap after the order was created: the pay-time check
        // still blocks the payment.
        checkout.setPerPaymentCap(merchant, 1e6);
        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.ExceedsPerPaymentCap.selector, merchant, 1e6, PRICE));
        checkout.pay(ORDER, PRICE);
    }

    function test_dailyCap_blocksSecondPayment() public {
        checkout.setDailyCap(merchant, PRICE);
        _createOrderDefault();

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        checkout.pay(ORDER, PRICE);

        // A second payer the same day would push daily spend over the cap.
        vm.prank(buyer2);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer2);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.ExceedsDailyCap.selector, merchant, PRICE, PRICE, PRICE));
        checkout.pay(ORDER, PRICE);
    }

    function test_dailyCap_resetsNextDay() public {
        checkout.setDailyCap(merchant, PRICE);
        // Long quote expiry: the second payment happens a day later, so the
        // quote must still be valid then (the 1h default would have expired).
        _createOrder(ORDER, PRICE, uint64(block.timestamp + 2 days));

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        checkout.pay(ORDER, PRICE);

        vm.warp(block.timestamp + 1 days);

        vm.prank(buyer2);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer2);
        checkout.pay(ORDER, PRICE);

        assertEq(token.balanceOf(merchant), 2 * PRICE);
    }

    // ---------- payWithAuthorization (EIP-3009, gasless for the buyer) ----------

    function test_gasless_success() public {
        _createOrderDefault();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(buyer1, buyer1Key, ORDER, PRICE, deadline);

        vm.prank(relayer); // the buyer never sends a transaction
        checkout.payWithAuthorization(ORDER, buyer1, PRICE, 0, deadline, v, r, s);

        assertEq(token.balanceOf(merchant), PRICE);
        assertEq(token.balanceOf(buyer1), 100e6 - PRICE);
        assertEq(token.balanceOf(address(checkout)), 0);
        assertTrue(checkout.isPaid(buyer1, ORDER));
        assertTrue(token.authorizationState(buyer1, checkout.authorizationNonce(buyer1, ORDER)));
    }

    function test_gasless_revertsReplay() public {
        _createOrderDefault();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(buyer1, buyer1Key, ORDER, PRICE, deadline);

        checkout.payWithAuthorization(ORDER, buyer1, PRICE, 0, deadline, v, r, s);

        // Same authorization again: the payer-keyed guard fires before the token call.
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.AlreadyPaid.selector, ORDER));
        checkout.payWithAuthorization(ORDER, buyer1, PRICE, 0, deadline, v, r, s);
    }

    function test_gasless_revertsWrongAmount() public {
        _createOrderDefault();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(buyer1, buyer1Key, ORDER, PRICE, deadline);

        // Authorization is for PRICE, but the call asks for PRICE + 1: the
        // amount check in _payCommon fires before the token is touched.
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteAmountMismatch.selector, PRICE, PRICE + 1));
        checkout.payWithAuthorization(ORDER, buyer1, PRICE + 1, 0, deadline, v, r, s);
    }

    function test_gasless_revertsExpiredWindow() public {
        uint64 quoteExpiry = uint64(block.timestamp + 2 hours);
        _createOrder(ORDER, PRICE, quoteExpiry);
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(buyer1, buyer1Key, ORDER, PRICE, deadline);

        vm.warp(deadline); // quote still valid, but the auth window has closed
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteExpired.selector, uint64(deadline)));
        checkout.payWithAuthorization(ORDER, buyer1, PRICE, 0, deadline, v, r, s);
    }

    function test_gasless_signatureBoundToOrder() public {
        // Two orders, same payee and amount, different orderIds. An authorization
        // signed for ORDER must not pay ORDER2: the token nonce differs.
        _createOrder(ORDER, PRICE, uint64(block.timestamp + 1 hours));
        _createOrder(ORDER2, PRICE, uint64(block.timestamp + 1 hours));
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(buyer1, buyer1Key, ORDER, PRICE, deadline);

        vm.expectRevert(MockUSD8.InvalidSignature.selector);
        checkout.payWithAuthorization(ORDER2, buyer1, PRICE, 0, deadline, v, r, s);
    }

    // ---------- verifyPaymentRequest (CHECK screen) ----------

    function test_verifyPaymentRequest_match() public {
        _createOrderDefault();

        (
            bool isMatch,
            bool payeeRegistered,
            bool nameMatches,
            bool amountMatches,
            bool notExpired,
            bool notPaid,
            bool notCancelled,
            string memory payeeName,
            address payeeAddress
        ) = checkout.verifyPaymentRequest(ORDER, buyer1, PRICE);

        assertTrue(isMatch);
        assertTrue(payeeRegistered);
        assertTrue(nameMatches);
        assertTrue(amountMatches);
        assertTrue(notExpired);
        assertTrue(notPaid);
        assertTrue(notCancelled);
        assertEq(payeeName, NAME);
        assertEq(payeeAddress, merchant);
    }

    function test_verifyPaymentRequest_mismatchWrongAmount() public {
        _createOrderDefault();

        (bool isMatch,,, bool amountMatches,,,,,) = checkout.verifyPaymentRequest(ORDER, buyer1, PRICE - 1);
        assertFalse(isMatch);
        assertFalse(amountMatches);
    }

    function test_verifyPaymentRequest_mismatchExpired() public {
        uint64 expiry = uint64(block.timestamp + 1 hours);
        _createOrder(ORDER, PRICE, expiry);
        vm.warp(expiry);

        (bool isMatch,,,, bool notExpired,,,,) = checkout.verifyPaymentRequest(ORDER, buyer1, PRICE);
        assertFalse(isMatch);
        assertFalse(notExpired);
    }

    function test_verifyPaymentRequest_mismatchAlreadyPaid() public {
        _createOrderDefault();

        vm.prank(buyer1);
        token.approve(address(checkout), PRICE);
        vm.prank(buyer1);
        checkout.pay(ORDER, PRICE);

        (bool isMatch,,,,, bool notPaid,,,) = checkout.verifyPaymentRequest(ORDER, buyer1, PRICE);
        assertFalse(isMatch);
        assertFalse(notPaid);

        // …but a different payer still sees a match (multi-payer design).
        (bool isMatch2,,,,, bool notPaid2,,,) = checkout.verifyPaymentRequest(ORDER, buyer2, PRICE);
        assertTrue(isMatch2);
        assertTrue(notPaid2);
    }

    function test_verifyPaymentRequest_mismatchCancelled() public {
        _createOrderDefault();
        vm.prank(merchant);
        checkout.cancelOrder(ORDER);

        (bool isMatch,,,,,, bool notCancelled,,) = checkout.verifyPaymentRequest(ORDER, buyer1, PRICE);
        assertFalse(isMatch);
        assertFalse(notCancelled);
    }

    function test_verifyPaymentRequest_mismatchRevokedPayee() public {
        _createOrderDefault();
        vm.prank(merchant);
        registry.revoke(NAME);

        (bool isMatch, bool payeeRegistered,,,,,,,) = checkout.verifyPaymentRequest(ORDER, buyer1, PRICE);
        assertFalse(isMatch);
        assertFalse(payeeRegistered);
    }

    function test_verifyPaymentRequest_unknownOrder() public {
        (bool isMatch, bool payeeRegistered,,,,,,,) = checkout.verifyPaymentRequest(ORDER, buyer1, PRICE);
        assertFalse(isMatch);
        assertFalse(payeeRegistered);
    }
}
