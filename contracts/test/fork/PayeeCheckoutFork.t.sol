// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PayeeRegistry} from "../../src/PayeeRegistry.sol";
import {PayeeCheckout} from "../../src/PayeeCheckout.sol";
import {Signing} from "../Signing.sol";

interface ITUSD8 is IERC20 {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
    function authorizationState(address, bytes32) external view returns (bool);
    function name() external view returns (string memory);
    function decimals() external view returns (uint8);
}

/// @notice Runs PayeeCheckout against the REAL tUSD8 on a local fork of Aevum testnet.
///         No funds needed: `deal` writes a balance into the fork only.
///         Run with: make test-fork   (or: forge test --match-path 'test/fork/*' --fork-url aevum --evm-version shanghai)
contract PayeeCheckoutForkTest is Test {
    // tUSD8 on Aevum testnet — confirmed against the starter kit config
    // (packages/aevum/src/contracts.ts) and the deploy script.
    ITUSD8 constant TUSD8 = ITUSD8(0x456569838f1d43009A91ebA4263147Afd7233483);

    PayeeRegistry registry;
    PayeeCheckout checkout;
    address merchant;
    uint256 merchantKey;
    address buyer;
    uint256 buyerKey;

    bytes32 constant ORDER = keccak256("fork-order-payee");
    uint256 constant PRICE = 5e6; // 5 tUSD8
    string constant NAME = "Alice's Shop";

    function setUp() public {
        (merchant, merchantKey) = makeAddrAndKey("merchant");
        (buyer, buyerKey) = makeAddrAndKey("buyer");

        registry = new PayeeRegistry();
        checkout = new PayeeCheckout(IERC20(address(TUSD8)), registry);

        vm.prank(merchant);
        registry.register(NAME, merchant, "Coffee shop");

        deal(address(TUSD8), buyer, 100e6);
    }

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

    function _createOrder(bytes32 orderId) internal {
        PayeeCheckout.Quote memory q = PayeeCheckout.Quote({
            payee: merchant, payeeName: NAME, amount: PRICE, orderId: orderId, expiry: uint64(block.timestamp + 1 hours)
        });
        checkout.createOrder(q, _signQuote(q, merchantKey));
    }

    function test_realTusd8_tokenIdentity() public view {
        // Pin the real token's identity: 6 decimals, EIP-712 domain tUSD8 v2 on chain 44005.
        assertEq(TUSD8.decimals(), 6);
        assertEq(TUSD8.name(), "tUSD8");
        bytes32 expectedDomain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes("tUSD8")),
                keccak256(bytes("2")),
                44005,
                address(TUSD8)
            )
        );
        assertEq(TUSD8.DOMAIN_SEPARATOR(), expectedDomain);
    }

    function test_realTusd8_payeeCheckout_standardPay() public {
        _createOrder(ORDER);

        vm.startPrank(buyer);
        TUSD8.approve(address(checkout), PRICE);
        checkout.pay(ORDER, PRICE);
        vm.stopPrank();

        assertEq(TUSD8.balanceOf(merchant), PRICE);
        assertEq(TUSD8.balanceOf(buyer), 100e6 - PRICE);
        assertTrue(checkout.isPaid(buyer, ORDER));
        assertEq(checkout.orderOf(ORDER).paidCount, 1);
    }

    function test_realTusd8_payeeCheckout_tinyAmountReverts() public {
        // The starter-kit flaw, on the real token: pay(orderId, 1) must NOT mark paid.
        _createOrder(ORDER);

        vm.prank(buyer);
        TUSD8.approve(address(checkout), PRICE);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(PayeeCheckout.QuoteAmountMismatch.selector, PRICE, 1));
        checkout.pay(ORDER, 1);
        assertFalse(checkout.isPaid(buyer, ORDER));
    }

    function test_realTusd8_payeeCheckout_gasless() public {
        _createOrder(ORDER);
        uint256 deadline = block.timestamp + 1 hours;
        Signing.Auth memory a = Signing.Auth({
            from: buyer,
            to: address(checkout),
            value: PRICE,
            validAfter: 0,
            validBefore: deadline,
            nonce: checkout.authorizationNonce(buyer, ORDER)
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, buyerKey, TUSD8.DOMAIN_SEPARATOR(), a);

        vm.prank(makeAddr("relayer"));
        checkout.payWithAuthorization(ORDER, buyer, PRICE, 0, deadline, v, r, s);

        assertEq(TUSD8.balanceOf(merchant), PRICE);
        assertEq(TUSD8.balanceOf(buyer), 100e6 - PRICE);
        assertTrue(TUSD8.authorizationState(buyer, checkout.authorizationNonce(buyer, ORDER)));
    }

    function test_realTusd8_payeeCheckout_checkScreen() public {
        _createOrder(ORDER);

        (bool isMatch,,,,,,,,) = checkout.verifyPaymentRequest(ORDER, buyer, PRICE);
        assertTrue(isMatch);

        (bool isMatchWrong,,,,,,,,) = checkout.verifyPaymentRequest(ORDER, buyer, PRICE - 1);
        assertFalse(isMatchWrong);
    }
}
