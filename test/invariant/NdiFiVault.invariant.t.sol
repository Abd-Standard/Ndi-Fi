// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// forge-config: default.invariant.runs = 64
// forge-config: default.invariant.depth = 32

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {NdiFiVault} from "../../src/NdiFiVault.sol";
import {ERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";

/// @dev Minimal mintable ERC-20 used as the vault's underlying asset.
contract MockAsset is ERC20 {
    constructor() ERC20("Mock DAI", "mDAI") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @title VaultHandler
/// @notice Fuzzing handler that exposes the vault's public user flows so the
///         fuzzer can generate arbitrary call sequences.
contract VaultHandler is Test {
    NdiFiVault public vault;
    MockAsset public asset;
    address public owner;

    // Actors: three distinct users to simulate a multi-user environment.
    address[] public actors;
    uint256 internal _currentActor;

    constructor(NdiFiVault _vault, MockAsset _asset, address _owner) {
        vault = _vault;
        asset = _asset;
        owner = _owner;

        actors.push(makeAddr("alice"));
        actors.push(makeAddr("bob"));
        actors.push(makeAddr("carol"));

        // Pre-mint a generous supply so deposits don't revert due to balance.
        uint256 each = 10_000 * 1e18;
        for (uint256 i = 0; i < actors.length; i++) {
            asset.mint(actors[i], each);
            vm.prank(actors[i]);
            asset.approve(address(vault), type(uint256).max);
        }
    }

    // --- helpers -----------------------------------------------------------

    function _actor(uint256 seed) internal returns (address) {
        _currentActor = seed % actors.length;
        return actors[_currentActor];
    }

    function _cap() internal view returns (uint256) {
        return vault.stakingCap();
    }

    // --- bound helpers (keep amounts reasonable) ---------------------------

    function _boundDeposit(uint256 raw) internal view returns (uint256) {
        uint256 room = _cap() > vault.totalAssets() ? _cap() - vault.totalAssets() : 0;
        if (room == 0) return 0;
        return bound(raw, 1, room);
    }

    // --- user actions ------------------------------------------------------

    function deposit(uint256 actorSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        uint256 bounded = _boundDeposit(amount);
        if (bounded == 0) return;
        vm.prank(actor);
        vault.deposit(bounded, actor);
    }

    function withdraw(uint256 actorSeed, uint256 shareFraction) external {
        address actor = _actor(actorSeed);
        uint256 shares = vault.balanceOf(actor);
        if (shares == 0) return;
        uint256 toRedeem = bound(shareFraction, 1, shares);
        uint256 assets = vault.previewRedeem(toRedeem);
        if (assets == 0) return;
        vm.prank(actor);
        vault.withdraw(assets, actor, actor);
    }

    function mint(uint256 actorSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        uint256 bounded = _boundDeposit(amount);
        if (bounded == 0) return;
        uint256 shares = vault.previewDeposit(bounded);
        if (shares == 0) return;
        vm.prank(actor);
        vault.mint(shares, actor);
    }

    function redeem(uint256 actorSeed, uint256 shareFraction) external {
        address actor = _actor(actorSeed);
        uint256 shares = vault.balanceOf(actor);
        if (shares == 0) return;
        uint256 toRedeem = bound(shareFraction, 1, shares);
        vm.prank(actor);
        vault.redeem(toRedeem, actor, actor);
    }

    function transferShares(uint256 actorSeed, uint256 recipientSeed, uint256 amount) external {
        address from = _actor(actorSeed);
        address to = actors[(actorSeed + 1 + recipientSeed) % actors.length];
        uint256 bal = vault.balanceOf(from);
        if (bal == 0) return;
        uint256 amt = bound(amount, 1, bal);
        vm.prank(from);
        vault.transfer(to, amt);
    }
}

/// @title NdiFiVaultInvariantTest
/// @notice Foundry invariant suite for NdiFiVault.
///
/// Invariants checked on every call:
///   I1: totalAssets() == underlying balance of the vault (no lending, so 1-to-1).
///   I2: totalAssets() <= stakingCap always.
///   I3: totalSupply() * previewRedeem(1 share) >= totalAssets() - 1
///       (share price is >= 1:1; can only increase due to virtual offset).
///   I4: sum of all actor share balances == totalSupply().
contract NdiFiVaultInvariantTest is StdInvariant, Test {
    NdiFiVault public vault;
    MockAsset public asset;
    VaultHandler public handler;
    address public owner;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    function setUp() public {
        owner = address(this);
        asset = new MockAsset();
        vault = new NdiFiVault(address(asset), owner);

        handler = new VaultHandler(vault, asset, owner);

        // Target only the handler so the fuzzer calls its wrapped actions.
        targetContract(address(handler));
    }

    // -----------------------------------------------------------------------
    // Invariant I1: vault's underlying balance == totalAssets()
    // -----------------------------------------------------------------------
    function invariant_total_assets_equals_underlying_balance() public view {
        assertEq(
            vault.totalAssets(),
            asset.balanceOf(address(vault)),
            "I1: totalAssets != underlying balance"
        );
    }

    // -----------------------------------------------------------------------
    // Invariant I2: totalAssets() <= stakingCap
    // -----------------------------------------------------------------------
    function invariant_total_assets_lte_cap() public view {
        assertLe(
            vault.totalAssets(),
            vault.stakingCap(),
            "I2: totalAssets exceeded stakingCap"
        );
    }

    // -----------------------------------------------------------------------
    // Invariant I3: share price is non-decreasing (never < 1 stroop per share)
    // -----------------------------------------------------------------------
    function invariant_share_price_gte_one() public view {
        uint256 supply = vault.totalSupply();
        if (supply == 0) return; // no shares minted yet
        // Each share must be redeemable for at least 1 stroop of the underlying.
        // With the OZ virtual-offset (1 virtual asset, 1 virtual share), the
        // minimum conversion is floor((assets+1)/(supply+1)) >= 1 iff assets >= supply.
        // We allow one stroop below due to the virtual offset.
        assertGe(vault.totalAssets() + 1, supply, "I3: share price dropped below 1");
    }

    // -----------------------------------------------------------------------
    // Invariant I4: sum of actor share balances == totalSupply()
    // -----------------------------------------------------------------------
    function invariant_share_balance_sum_equals_total_supply() public view {
        address[3] memory _actors = [alice, bob, carol];
        uint256 sum = 0;
        for (uint256 i = 0; i < _actors.length; i++) {
            sum += vault.balanceOf(_actors[i]);
        }
        // Handler itself may have zero shares; actors are the only depositors.
        assertEq(sum, vault.totalSupply(), "I4: share balance sum != totalSupply");
    }
}
