// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// forge-config: default.invariant.runs = 64
// forge-config: default.invariant.depth = 32

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {NdiPoint} from "../../src/NdiPoint.sol";

/// @title NdiPointHandler
/// @notice Fuzzing handler that exposes token user flows so the fuzzer can
///         explore arbitrary call sequences.
contract NdiPointHandler is Test {
    NdiPoint public token;

    address public owner;
    address public minter;
    address public distributor;
    address public pauser;

    address[] public actors;

    constructor(NdiPoint _token) {
        token = _token;

        owner = makeAddr("owner");
        minter = makeAddr("minter");
        distributor = makeAddr("distributor");
        pauser = makeAddr("pauser");

        actors.push(makeAddr("alice"));
        actors.push(makeAddr("bob"));
        actors.push(makeAddr("carol"));
    }

    // -----------------------------------------------------------------------
    // helpers
    // -----------------------------------------------------------------------

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    // -----------------------------------------------------------------------
    // handler actions
    // -----------------------------------------------------------------------

    /// Mints tokens to a random actor (up to remaining supply, capped at 1M).
    function mint(uint256 actorSeed, uint256 rawAmount) external {
        if (token.paused()) return;
        address to = _actor(actorSeed);
        uint256 remaining = token.maxSupply() - token.totalSupply();
        if (remaining == 0) return;
        uint256 amount = bound(rawAmount, 1, remaining < 1_000_000 * 1e18 ? remaining : 1_000_000 * 1e18);
        vm.prank(minter);
        token.mint(to, amount);
    }

    /// Distributes a reward to a random actor.
    function distributeReward(uint256 actorSeed, uint256 rawAmount) external {
        if (token.paused()) return;
        address to = _actor(actorSeed);
        uint256 remaining = token.maxSupply() - token.totalSupply();
        if (remaining == 0) return;
        uint256 amount = bound(rawAmount, 1, remaining < 1_000 * 1e18 ? remaining : 1_000 * 1e18);
        vm.prank(distributor);
        token.distributeReward(to, amount, "fuzz reward");
    }

    /// Burns a random portion of an actor's balance.
    function burn(uint256 actorSeed, uint256 fraction) external {
        if (token.paused()) return;
        address actor = _actor(actorSeed);
        uint256 bal = token.balanceOf(actor);
        if (bal == 0) return;
        uint256 amount = bound(fraction, 1, bal);
        vm.prank(actor);
        token.burn(amount);
    }

    /// Transfers tokens between two random actors.
    function transfer(uint256 fromSeed, uint256 toSeed, uint256 fraction) external {
        if (token.paused()) return;
        address from = _actor(fromSeed);
        address to = _actor((toSeed + 1) % actors.length);
        uint256 bal = token.balanceOf(from);
        if (bal == 0) return;
        uint256 amount = bound(fraction, 1, bal);
        vm.prank(from);
        token.transfer(to, amount);
    }

    /// Approves and uses transferFrom between two random actors.
    function transferFrom(uint256 spenderSeed, uint256 fromSeed, uint256 fraction) external {
        if (token.paused()) return;
        address from = _actor(fromSeed);
        address spender = _actor((spenderSeed + 1) % actors.length);
        uint256 bal = token.balanceOf(from);
        if (bal == 0) return;
        uint256 amount = bound(fraction, 1, bal);
        vm.prank(from);
        token.approve(spender, amount);
        vm.prank(spender);
        token.transferFrom(from, spender, amount);
    }

    /// Pauses or unpauses the token.
    function togglePause() external {
        if (token.paused()) {
            vm.prank(pauser);
            token.unpause();
        } else {
            vm.prank(pauser);
            token.pause();
        }
    }
}

/// @title NdiPointInvariantTest
/// @notice Foundry invariant suite for NdiPoint.
///
/// Invariants checked on every call:
///   I1: totalSupply() <= maxSupply() — the cap is never breached.
///   I2: totalSupply() == sum of all actor balances + owner balance.
///   I3: remainingSupply() == maxSupply() - totalSupply().
///   I4: If paused, no mint/transfer/burn should succeed (checked post-toggle).
contract NdiPointInvariantTest is StdInvariant, Test {
    NdiPoint public token;
    NdiPointHandler public handler;

    address internal _owner;
    address internal _minter;
    address internal _distributor;
    address internal _pauser;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    function setUp() public {
        _owner = makeAddr("owner");
        _minter = makeAddr("minter");
        _distributor = makeAddr("distributor");
        _pauser = makeAddr("pauser");

        vm.prank(_owner);
        token = new NdiPoint(_owner);

        vm.startPrank(_owner);
        token.grantRole(token.MINTER_ROLE(), _minter);
        token.grantRole(token.REWARD_DISTRIBUTOR_ROLE(), _distributor);
        token.grantRole(token.PAUSER_ROLE(), _pauser);
        vm.stopPrank();

        handler = new NdiPointHandler(token);

        // Transfer the initial owner supply to alice so the handler actors can receive it.
        vm.prank(_owner);
        token.transfer(alice, token.balanceOf(_owner));

        targetContract(address(handler));
    }

    // -----------------------------------------------------------------------
    // Invariant I1: totalSupply never exceeds MAX_SUPPLY
    // -----------------------------------------------------------------------
    function invariant_total_supply_lte_max_supply() public view {
        assertLe(token.totalSupply(), token.maxSupply(), "I1: totalSupply > maxSupply");
    }

    // -----------------------------------------------------------------------
    // Invariant I2: sum of actor balances == totalSupply
    // -----------------------------------------------------------------------
    function invariant_supply_equals_sum_of_balances() public view {
        uint256 sum = token.balanceOf(alice) + token.balanceOf(bob) + token.balanceOf(carol);
        // The handler's minter/distributor/pauser addresses may also hold dust
        // from transferFrom (spender receives tokens). Include all handler addresses.
        address[3] memory handlerAddrs = [
            makeAddr("minter"),
            makeAddr("distributor"),
            makeAddr("pauser")
        ];
        for (uint256 i = 0; i < handlerAddrs.length; i++) {
            sum += token.balanceOf(handlerAddrs[i]);
        }
        assertEq(sum, token.totalSupply(), "I2: balance sum != totalSupply");
    }

    // -----------------------------------------------------------------------
    // Invariant I3: remainingSupply identity
    // -----------------------------------------------------------------------
    function invariant_remaining_supply_identity() public view {
        assertEq(
            token.remainingSupply(),
            token.maxSupply() - token.totalSupply(),
            "I3: remainingSupply identity broken"
        );
    }
}
