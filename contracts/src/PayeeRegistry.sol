// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title PayeeRegistry
/// @notice Register, update, and revoke payees with human-readable names.
///         The name-to-address mapping lives in THIS contract — the ERC-8004 registry is NOT open for this challenge.
contract PayeeRegistry is Ownable {
    struct Payee {
        string name;
        address payee;
        string metadata;
        bool active;
        uint64 registeredAt;
        uint64 updatedAt;
    }

    mapping(bytes32 nameHash => Payee) private _payees;
    mapping(address => bytes32) private _addressToNameHash;

    event PayeeRegistered(bytes32 indexed nameHash, string name, address indexed payee, string metadata);
    event PayeeUpdated(bytes32 indexed nameHash, string name, address indexed payee, string metadata);
    event PayeeRevoked(bytes32 indexed nameHash, address indexed payee);

    error NameAlreadyRegistered(bytes32 nameHash);
    error PayeeNotFound(bytes32 nameHash);
    error AddressAlreadyRegistered(address payee);
    error OnlyPayeeCanAct(address payee);
    error EmptyName();
    error EmptyAddress();

    constructor() Ownable(msg.sender) {}

    function nameHash(string calldata name) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(name));
    }

    function register(string calldata name, address payee, string calldata metadata) external {
        if (bytes(name).length == 0) revert EmptyName();
        if (payee == address(0)) revert EmptyAddress();

        bytes32 nHash = nameHash(name);
        if (_payees[nHash].active) revert NameAlreadyRegistered(nHash);
        if (_addressToNameHash[payee] != bytes32(0)) revert AddressAlreadyRegistered(payee);

        _payees[nHash] = Payee({
            name: name,
            payee: payee,
            metadata: metadata,
            active: true,
            registeredAt: uint64(block.timestamp),
            updatedAt: uint64(block.timestamp)
        });
        _addressToNameHash[payee] = nHash;
        emit PayeeRegistered(nHash, name, payee, metadata);
    }

    function update(string calldata name, address newPayee, string calldata metadata) external {
        if (bytes(name).length == 0) revert EmptyName();
        if (newPayee == address(0)) revert EmptyAddress();

        bytes32 nHash = nameHash(name);
        Payee storage payee = _payees[nHash];
        if (!payee.active) revert PayeeNotFound(nHash);
        if (msg.sender != payee.payee && msg.sender != owner()) revert OnlyPayeeCanAct(payee.payee);

        if (newPayee != payee.payee) {
            if (_addressToNameHash[newPayee] != bytes32(0)) revert AddressAlreadyRegistered(newPayee);
            delete _addressToNameHash[payee.payee];
            _addressToNameHash[newPayee] = nHash;
        }

        payee.payee = newPayee;
        payee.metadata = metadata;
        payee.updatedAt = uint64(block.timestamp);
        emit PayeeUpdated(nHash, name, newPayee, metadata);
    }

    function revoke(string calldata name) external {
        if (bytes(name).length == 0) revert EmptyName();

        bytes32 nHash = nameHash(name);
        Payee storage payee = _payees[nHash];
        if (!payee.active) revert PayeeNotFound(nHash);
        if (msg.sender != payee.payee && msg.sender != owner()) revert OnlyPayeeCanAct(payee.payee);

        payee.active = false;
        delete _addressToNameHash[payee.payee];
        emit PayeeRevoked(nHash, payee.payee);
    }

    function getPayee(string calldata name) external view returns (Payee memory) {
        bytes32 nHash = nameHash(name);
        return _payees[nHash];
    }

    function getPayeeByAddress(address payee) external view returns (Payee memory) {
        bytes32 nHash = _addressToNameHash[payee];
        return _payees[nHash];
    }

    function isPayeeActive(string calldata name) external view returns (bool) {
        return _payees[nameHash(name)].active;
    }

    function isPayeeActiveByAddress(address payee) external view returns (bool) {
        bytes32 nHash = _addressToNameHash[payee];
        return _payees[nHash].active;
    }

    function getPayeeAddress(string calldata name) external view returns (address) {
        return _payees[nameHash(name)].payee;
    }

    function getPayeeName(address payee) external view returns (string memory) {
        bytes32 nHash = _addressToNameHash[payee];
        return _payees[nHash].name;
    }
}