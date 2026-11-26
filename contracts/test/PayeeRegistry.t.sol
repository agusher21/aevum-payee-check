// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PayeeRegistry} from "../src/PayeeRegistry.sol";

contract PayeeRegistryTest is Test {
    PayeeRegistry registry;
    address owner;
    address payee1;
    address payee2;
    address notPayee;

    function setUp() public {
        owner = makeAddr("owner");
        payee1 = makeAddr("payee1");
        payee2 = makeAddr("payee2");
        notPayee = makeAddr("notPayee");

        vm.startPrank(owner);
        registry = new PayeeRegistry();
        vm.stopPrank();
    }

    // ---------- register ----------

    function test_register_success() public {
        vm.prank(payee1);
        registry.register("Alice's Shop", payee1, "Coffee shop on Main St");

        PayeeRegistry.Payee memory payee = registry.getPayee("Alice's Shop");
        assertTrue(payee.active);
        assertEq(payee.payee, payee1);
        assertEq(payee.name, "Alice's Shop");
        assertEq(payee.metadata, "Coffee shop on Main St");
    }

    function test_register_emits_event() public {
        vm.expectEmit(true, true, false, true);
        emit PayeeRegistry.PayeeRegistered(keccak256(abi.encodePacked("Alice's Shop")), "Alice's Shop", payee1, "Coffee shop");

        vm.prank(payee1);
        registry.register("Alice's Shop", payee1, "Coffee shop");
    }

    function test_register_reverts_empty_name() public {
        vm.prank(payee1);
        vm.expectRevert(PayeeRegistry.EmptyName.selector);
        registry.register("", payee1, "meta");
    }

    function test_register_reverts_empty_address() public {
        vm.prank(payee1);
        vm.expectRevert(PayeeRegistry.EmptyAddress.selector);
        registry.register("Alice", address(0), "meta");
    }

    function test_register_reverts_name_already_taken() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(payee2);
        vm.expectRevert(abi.encodeWithSelector(PayeeRegistry.NameAlreadyRegistered.selector, keccak256(abi.encodePacked("Alice"))));
        registry.register("Alice", payee2, "meta2");
    }

    function test_register_reverts_address_already_registered() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(payee1);
        vm.expectRevert(abi.encodeWithSelector(PayeeRegistry.AddressAlreadyRegistered.selector, payee1));
        registry.register("Bob", payee1, "meta2");
    }

    // ---------- update ----------

    function test_update_success() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(payee1);
        registry.update("Alice", payee1, "meta2");

        PayeeRegistry.Payee memory payee = registry.getPayee("Alice");
        assertEq(payee.name, "Alice");
        assertEq(payee.metadata, "meta2");
    }

    function test_update_changes_payee_address() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(payee1);
        registry.update("Alice", payee2, "meta2");

        PayeeRegistry.Payee memory payee = registry.getPayee("Alice");
        assertEq(payee.payee, payee2);
    }

    function test_update_reverts_not_payee_or_owner() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(notPayee);
        vm.expectRevert(abi.encodeWithSelector(PayeeRegistry.OnlyPayeeCanAct.selector, payee1));
        registry.update("Alice", payee1, "meta2");
    }

    function test_update_reverts_payee_not_found() public {
        vm.prank(payee1);
        vm.expectRevert(abi.encodeWithSelector(PayeeRegistry.PayeeNotFound.selector, keccak256(abi.encodePacked("Nonexistent"))));
        registry.update("Nonexistent", payee1, "meta");
    }

    function test_update_emits_event() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.expectEmit(true, true, false, true);
        emit PayeeRegistry.PayeeUpdated(keccak256(abi.encodePacked("Alice")), "Alice", payee1, "meta2");

        vm.prank(payee1);
        registry.update("Alice", payee1, "meta2");
    }

    // ---------- revoke ----------

    function test_revoke_success() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(payee1);
        registry.revoke("Alice");

        assertFalse(registry.isPayeeActive("Alice"));
        PayeeRegistry.Payee memory payee = registry.getPayee("Alice");
        assertFalse(payee.active);
    }

    function test_revoke_emits_event() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.expectEmit(true, true, false, true);
        emit PayeeRegistry.PayeeRevoked(keccak256(abi.encodePacked("Alice")), payee1);

        vm.prank(payee1);
        registry.revoke("Alice");
    }

    function test_revoke_reverts_not_payee_or_owner() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(notPayee);
        vm.expectRevert(abi.encodeWithSelector(PayeeRegistry.OnlyPayeeCanAct.selector, payee1));
        registry.revoke("Alice");
    }

    // ---------- owner can update/revoke ----------

    function test_owner_can_update() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(owner);
        registry.update("Alice", payee2, "meta2");

        PayeeRegistry.Payee memory payee = registry.getPayee("Alice");
        assertEq(payee.payee, payee2);
    }

    function test_owner_can_revoke() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        vm.prank(owner);
        registry.revoke("Alice");

        assertFalse(registry.isPayeeActive("Alice"));
    }

    // ---------- view functions ----------

    function test_get_payee_by_address() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        PayeeRegistry.Payee memory payee = registry.getPayeeByAddress(payee1);
        assertEq(payee.name, "Alice");
    }

    function test_get_payee_address() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        assertEq(registry.getPayeeAddress("Alice"), payee1);
    }

    function test_get_payee_name() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        assertEq(registry.getPayeeName(payee1), "Alice");
    }

    function test_is_payee_active() public {
        vm.prank(payee1);
        registry.register("Alice", payee1, "meta1");

        assertTrue(registry.isPayeeActive("Alice"));
        assertTrue(registry.isPayeeActiveByAddress(payee1));

        vm.prank(payee1);
        registry.revoke("Alice");

        assertFalse(registry.isPayeeActive("Alice"));
        assertFalse(registry.isPayeeActiveByAddress(payee1));
    }

    // ---------- fuzz ----------

    function test_fuzz_register_and_revoke(string memory name, address payee) public {
        vm.assume(bytes(name).length > 0);
        vm.assume(payee != address(0));

        vm.prank(payee);
        registry.register(name, payee, "");
        assertTrue(registry.isPayeeActive(name));

        vm.prank(payee);
        registry.revoke(name);
        assertFalse(registry.isPayeeActive(name));
    }
}