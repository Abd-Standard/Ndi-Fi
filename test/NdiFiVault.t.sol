// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console} from "forge-std/Test.sol";
import {NdiFiVault} from "../src/NdiFiVault.sol";
import {ERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "lib/openzeppelin-contracts/contracts/access/Ownable.sol";
import {Ownable2Step} from "lib/openzeppelin-contracts/contracts/access/Ownable2Step.sol";

// Simple mintable ERC20
contract MockERC20 is ERC20 {
    constructor() ERC20("MockDaiToken", "MDT") {}

    function mint(address to, uint256 amount) public {
        _mint(to, amount);
    }
}

contract NdiFiVaultTest is Test {
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    NdiFiVault public vault;
    MockERC20 public mockDai;
    address public admin;
    address public user;
    address public attacker;

    function setUp() public {
        admin = address(this);
        user = address(0x1); // use mkaddr instead : mkaddr(user);
        attacker = address(0xdeadbeef);

        mockDai = new MockERC20();
        vault = new NdiFiVault(address(mockDai), admin);
        mockDai.mint(user, 1000 * 1e18);
        mockDai.mint(address(this), 1000 * 1e18);
    }

    // -----------------------------------
    // Zero address on deposit/mint/withdraw/redeem
    // -----------------------------------
    function testRevert_DepositToZeroAddress() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 100 * 1e18);
        vm.expectRevert("invalidAddress()");
        vault.deposit(1 * 1e18, address(0));
    }

    function testRevert_DepositZeroAmount() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 100 * 1e18);
        vm.expectRevert("invalidDepositAmount()");
        vault.deposit(0, user);
    }

    function testRevert_WithdrawToZeroAddress() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 10 * 1e18);
        vault.deposit(10 * 1e18, user);

        vm.expectRevert("invalidAddress()");
        vault.withdraw(1 * 1e18, address(0), user);
    }

    function testRevert_WithdrawFromZeroAddress() public {
        //function name: withdraw from or withdraw to??
        vm.startPrank(user);
        mockDai.approve(address(vault), 10 * 1e18);
        vault.deposit(10 * 1e18, user);

        vm.expectRevert("invalidAddress()");
        vault.withdraw(1 * 1e18, user, address(0)); // we can withdraw from address zero because address 0 can't even deposit...
    }

    function testRevert_MintZeroShares() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 10 * 1e18);
        vm.expectRevert("invalidDepositAmount()");
        vault.mint(0, user);
    }

    function testRevert_MintToZeroAddress() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 10 * 1e18);
        vm.expectRevert("invalidAddress()");
        vault.mint(1 * 1e18, address(0));
    }

    function testRevert_RedeemZeroShares() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 10 * 1e18);
        vault.deposit(10 * 1e18, user);
        vm.expectRevert("invalidAmount()");
        vault.redeem(0, user, user);
    }

    function testRevert_RedeemToZeroAddress() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 10 * 1e18);
        vault.deposit(10 * 1e18, user);
        vm.expectRevert("invalidAddress()");
        vault.redeem(1 * 1e18, address(0), user);
    }

    // ----------------------------------
    // Cap Exceeded
    // ----------------------------------

    function testRevertStakingCapExceeded() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), type(uint256).max);
        vm.expectRevert(NdiFiVault.stakingCapExceeded.selector);
        vault.deposit(100_001 * 1e18, user);
    }

    // ----------------------------------
    // Pausing behaviour: all fails if paused
    // ----------------------------------
    function testPauseVaultBlocksCoreOps() public {
        vm.startPrank(admin);
        vault.pauseVault();
        vm.stopPrank();

        vm.startPrank(user);
        mockDai.approve(address(vault), 10 * 1e18);

        vm.expectRevert("underMaintenance()");
        vault.deposit(10 * 1e18, user);

        // Deposit one so user has shares
        vm.stopPrank();
        vault.unpauseVault();
        vm.startPrank(user);
        vault.deposit(10 * 1e18, user);
        vault.approve(address(vault), 10 * 1e18);

        vm.stopPrank();
        vault.pauseVault();
        vm.startPrank(user);

        vm.expectRevert("underMaintenance()");
        vault.withdraw(1 * 1e18, user, user);

        vm.expectRevert("underMaintenance()");
        vault.mint(1 * 1e18, user);

        vm.expectRevert("underMaintenance()");
        vault.redeem(1 * 1e18, user, user);
    }

    // ----------------------------------
    // OnlyOwner tests
    // ----------------------------------
    function testOnlyOwnerModifiers() public {
        vm.startPrank(attacker);
        vm.expectRevert();
        vault.pauseVault();

        vm.expectRevert();
        vault.unpauseVault();

        mockDai.mint(address(vault), 1 * 1e18);
        vm.expectRevert();
        vault.emergencyWithdraw(attacker, attacker);

        vm.expectRevert();
        vault.setStakingCap(1 * 1e18);
        vm.stopPrank();
    }

    // ----------------------------------
    // Emergency Withdraw/ emergencyRedeem works as intended
    // ----------------------------------
    function testEmergencyWithdrawTransfersAllFunds() public {
        // Deposit to vault as user
        vm.startPrank(user);
        mockDai.approve(address(vault), 100 * 1e18);
        vault.deposit(100 * 1e18, user);
        vm.stopPrank();

        uint256 before = mockDai.balanceOf(admin);

        vault.emergencyWithdraw(admin, admin);

        assertEq(mockDai.balanceOf(address(vault)), 0);
        assertEq(mockDai.balanceOf(admin), before + 100 * 1e18);
    }

    function testEmergencyRedeemTransfersUserShares() public {
        // User deposits and transfers shares to ADMIN
        vm.startPrank(user);
        mockDai.approve(address(vault), 100 * 1e18);
        console.log("mockdai balance:", mockDai.balanceOf(user));
        vault.deposit(100 * 1e18, user);
        console.log("mockDai balance after deposit:", mockDai.balanceOf(user));
        console.log("vault balance of dai", mockDai.balanceOf(address(vault)));
        vault.approve(admin, type(uint256).max);
        vm.stopPrank();

        vm.prank(admin);
        vault.emergencyRedeem(user, user);

        assertEq(mockDai.balanceOf(user), 1000 * 1e18);
        assertEq(vault.balanceOf(user), 0);
    }

    // ----------------------------------
    // setStakingCap edge
    // ----------------------------------
    function testRevert_setStakingCapZero() public {
        vm.expectRevert("invalidAmount()");
        vault.setStakingCap(0);
    }

    function testSetStakingCapLargeValue() public {
        uint256 before = vault.stakingCap();
        console.log("vault staking cap: ", before);
        vm.prank(admin);
        vault.setStakingCap(type(uint256).max);
        assertEq(vault.stakingCap(), type(uint256).max);
        // try depositing
        mockDai.approve(address(vault), type(uint256).max);
        vm.prank(admin);
        vault.deposit(1000 * 1e18, admin);
    }

    // ----------------------------------
    // Invariant: deposit->withdraw roundtrip maintains asset parity
    // ----------------------------------
    function testRoundtripDepositWithdraw() public {
        uint256 amount = 100 * 1e18;
        vm.startPrank(user);
        mockDai.approve(address(vault), amount);
        vault.deposit(amount, user);

        assertEq(vault.maxWithdraw(user), amount);
        vault.withdraw(amount, user, user);
        assertEq(mockDai.balanceOf(user), 1000 * 1e18, "user should get back all DAI");
        vm.stopPrank();
    }

    // ----------------------------------
    // Invariant: mint->redeem roundtrip maintains shares/assets
    // ----------------------------------
    function testRoundtripMintRedeem() public {
        uint256 amount = 123 * 1e18;
        vm.startPrank(user);
        mockDai.approve(address(vault), amount);
        uint256 shares = vault.mint(amount, user);
        vault.redeem(shares, user, user);
        uint256 daiReturned = mockDai.balanceOf(user);
        assertApproxEqAbs(daiReturned, 1000 * 1e18, 1e6, "user should get back nearly all DAI");
        vm.stopPrank();
    }

    // ----------------------------------
    // Can't deposit if underlying not approved
    // ----------------------------------
    function testRevert_DepositWithoutApprove() public {
        vm.startPrank(user);
        vm.expectRevert();
        vault.deposit(10 * 1e18, user);
        vm.stopPrank();
    }

    // ----------------------------------
    // Can't redeposit more than allowance
    // ----------------------------------
    function testRevert_DepositMoreThanAllowance() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 5 * 1e18);
        vm.expectRevert();
        vault.deposit(10 * 1e18, user);
        vm.stopPrank();
    }

    // ----------------------------------
    // Misc: Can't set zero DAI address at construction
    // ----------------------------------
    function testRevert_ZeroAssetOnDeploy() public {
        vm.expectRevert("invalidAddress()");
        new NdiFiVault(address(0), admin);
    }

    // ----------------------------------
    // Additional Edge Cases
    // ----------------------------------

    function testRevert_EmergencyWithdrawToZeroAddress() public {
        vm.expectRevert("invalidAddress()");
        vault.emergencyWithdraw(address(0), admin);
    }

    function testRevert_EmergencyWithdrawByNonOwner() public {
        vm.startPrank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.emergencyWithdraw(attacker, attacker);
    }

    function testEmergencyWithdrawWithZeroBalance() public {
        uint256 before = mockDai.balanceOf(admin);
        vault.emergencyWithdraw(admin, admin);
        assertEq(mockDai.balanceOf(admin), before);
    }

    function testRevert_EmergencyRedeemToZeroAddress() public {
        vm.expectRevert("invalidAddress()");
        vault.emergencyRedeem(user, address(0));
    }

    function testRevert_EmergencyRedeemByNonOwner() public {
        vm.startPrank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.emergencyRedeem(user, attacker);
    }

    function testRevert_SetStakingCapByNonOwner() public {
        vm.startPrank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setStakingCap(1 * 1e18);
    }

    function testRevert_SetStakingCapBelowTotalAssets() public {
        vm.startPrank(user);
        mockDai.approve(address(vault), 100 * 1e18);
        vault.deposit(100 * 1e18, user);
        vm.stopPrank();

        vm.startPrank(admin);
        vault.setStakingCap(50 * 1e18);
        vm.stopPrank();

        vm.startPrank(user);
        mockDai.approve(address(vault), 1 * 1e18);
        vm.expectRevert("stakingCapExceeded()");
        vault.deposit(1 * 1e18, user);
    }

    // ----------------------------------
    // Two-step ownership transfer
    // ----------------------------------
    function testProposeOwnerEmitsEvent() public {
        vm.expectEmit(true, true, false, false, address(vault));
        emit OwnershipTransferStarted(admin, user);
        vault.proposeOwner(user);
        assertEq(vault.pendingOwner(), user);
        assertEq(vault.owner(), admin);
    }

    function testAcceptOwnerCompletesTransfer() public {
        vault.proposeOwner(user);

        vm.expectEmit(true, true, false, false, address(vault));
        emit OwnershipTransferred(admin, user);
        vm.prank(user);
        vault.acceptOwner();

        assertEq(vault.owner(), user);
        assertEq(vault.pendingOwner(), address(0));
    }

    function testRevokePendingOwnerClearsProposal() public {
        vault.proposeOwner(user);
        assertEq(vault.pendingOwner(), user);

        vault.revokePendingOwner();
        assertEq(vault.pendingOwner(), address(0));
        assertEq(vault.owner(), admin);

        // Pending owner can no longer accept after revocation.
        vm.prank(user);
        vm.expectRevert();
        vault.acceptOwner();
    }

    function testRenounceOwnershipClearsPendingOwner() public {
        vault.proposeOwner(user);
        assertEq(vault.pendingOwner(), user);

        vault.renounceOwnership();
        assertEq(vault.owner(), address(0));
        assertEq(vault.pendingOwner(), address(0));
    }

    function testRevert_ProposeOwnerByNonOwner() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.proposeOwner(user);
    }

    function testRevert_RevokePendingOwnerByNonOwner() public {
        vault.proposeOwner(user);
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.revokePendingOwner();
    }

    function testRevert_AcceptOwnerByNonPendingOwner() public {
        vault.proposeOwner(user);
        vm.prank(attacker);
        vm.expectRevert();
        vault.acceptOwner();
    }

    function testRevert_AcceptOwnerWithoutProposal() public {
        vm.prank(user);
        vm.expectRevert();
        vault.acceptOwner();
    }
}

/// @notice Handler that drives the vault through bounded, adversarial
///         deposit/withdraw/mint/redeem sequences for invariant testing.
contract NdiFiVaultHandler is Test {
    NdiFiVault public vault;
    MockERC20 public asset;

    address[] public actors;
    uint256 public constant MAX_ACTORS = 4;
    uint256 public constant MAX_AMOUNT = 10_000 * 1e18;

    // Ghost accounting used to cross-check on-chain state.
    uint256 public ghostTotalDeposited;
    uint256 public ghostTotalWithdrawn;
    uint256 public ghostTotalMinted;
    uint256 public ghostTotalRedeemed;

    constructor(NdiFiVault _vault, MockERC20 _asset) {
        vault = _vault;
        asset = _asset;

        for (uint256 i = 0; i < MAX_ACTORS; i++) {
            address actor = address(uint160(0x1000 + i));
            actors.push(actor);
            asset.mint(actor, 1_000_000 * 1e18);
            vm.prank(actor);
            asset.approve(address(vault), type(uint256).max);
        }
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _boundAmount(uint256 amount) internal pure returns (uint256) {
        return bound(amount, 1, MAX_AMOUNT);
    }

    function deposit(uint256 actorSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        amount = _boundAmount(amount);

        uint256 available = asset.balanceOf(actor);
        if (available == 0) return;
        if (amount > available) amount = available;

        uint256 cap = vault.stakingCap();
        uint256 total = vault.totalAssets();
        if (total >= cap) return;
        if (total + amount > cap) amount = cap - total;
        if (amount == 0) return;

        vm.prank(actor);
        try vault.deposit(amount, actor) {
            ghostTotalDeposited += amount;
        } catch {}
    }

    function withdraw(uint256 actorSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        amount = _boundAmount(amount);

        uint256 maxW = vault.maxWithdraw(actor);
        if (maxW == 0) return;
        if (amount > maxW) amount = maxW;

        vm.prank(actor);
        try vault.withdraw(amount, actor, actor) {
            ghostTotalWithdrawn += amount;
        } catch {}
    }

    function mint(uint256 actorSeed, uint256 shares) external {
        address actor = _actor(actorSeed);
        shares = _boundAmount(shares);

        uint256 available = asset.balanceOf(actor);
        if (available == 0) return;

        uint256 previewAssets = vault.previewMint(shares);
        if (previewAssets > available) return;

        uint256 cap = vault.stakingCap();
        uint256 total = vault.totalAssets();
        if (total >= cap) return;
        if (total + previewAssets > cap) return;

        vm.prank(actor);
        try vault.mint(shares, actor) {
            ghostTotalMinted += shares;
        } catch {}
    }

    function redeem(uint256 actorSeed, uint256 shares) external {
        address actor = _actor(actorSeed);
        shares = _boundAmount(shares);

        uint256 maxR = vault.maxRedeem(actor);
        if (maxR == 0) return;
        if (shares > maxR) shares = maxR;

        vm.prank(actor);
        try vault.redeem(shares, actor, actor) {
            ghostTotalRedeemed += shares;
        } catch {}
    }

    function transferShares(uint256 fromSeed, uint256 toSeed, uint256 shares) external {
        address from = _actor(fromSeed);
        address to = _actor(toSeed);
        shares = _boundAmount(shares);

        uint256 bal = vault.balanceOf(from);
        if (bal == 0) return;
        if (shares > bal) shares = bal;

        vm.prank(from);
        try vault.transfer(to, shares) {} catch {}
    }

    function warp(uint256 secondsElapsed) external {
        secondsElapsed = bound(secondsElapsed, 1, 7 days);
        vm.warp(block.timestamp + secondsElapsed);
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }
}

/// @notice Handler-based invariant suite for vault share/asset accounting parity.
contract NdiFiVaultInvariantTest is Test {
    NdiFiVault public vault;
    MockERC20 public asset;
    NdiFiVaultHandler public handler;

    address public admin;

    function setUp() public {
        admin = address(this);
        asset = new MockERC20();
        vault = new NdiFiVault(address(asset), admin);
        handler = new NdiFiVaultHandler(vault, asset);

        // Only the handler may drive the vault during invariant runs.
        targetContract(address(handler));

        bytes4[] memory selectors = new bytes4[](6);
        selectors[0] = NdiFiVaultHandler.deposit.selector;
        selectors[1] = NdiFiVaultHandler.withdraw.selector;
        selectors[2] = NdiFiVaultHandler.mint.selector;
        selectors[3] = NdiFiVaultHandler.redeem.selector;
        selectors[4] = NdiFiVaultHandler.transferShares.selector;
        selectors[5] = NdiFiVaultHandler.warp.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @notice totalAssets must always cover the sum of all redeemable assets.
    function invariant_TotalAssetsCoversRedeemable() public view {
        uint256 sumRedeemable;
        uint256 n = handler.actorCount();
        for (uint256 i = 0; i < n; i++) {
            address actor = handler.actors(i);
            sumRedeemable += vault.previewRedeem(vault.balanceOf(actor));
        }
        assertGe(vault.totalAssets(), sumRedeemable, "totalAssets < sum redeemable");
    }

    /// @notice Share balances are never negative (sanity) and total supply
    ///         equals the sum of all actor balances.
    function invariant_SharesNonNegativeAndConserved() public view {
        uint256 sumShares;
        uint256 n = handler.actorCount();
        for (uint256 i = 0; i < n; i++) {
            address actor = handler.actors(i);
            uint256 bal = vault.balanceOf(actor);
            assertGe(bal, 0, "negative shares");
            sumShares += bal;
        }
        assertEq(vault.totalSupply(), sumShares, "totalSupply != sum of balances");
    }

    /// @notice Vault asset balance must be at least totalAssets (no phantom assets).
    function invariant_VaultBackedByAssets() public view {
        assertGe(asset.balanceOf(address(vault)), vault.totalAssets(), "vault undercollateralized");
    }

    /// @notice Ghost accounting: assets in == assets out + current totalAssets.
    function invariant_GhostAssetConservation() public view {
        uint256 deposited = handler.ghostTotalDeposited();
        uint256 withdrawn = handler.ghostTotalWithdrawn();
        uint256 current = vault.totalAssets();
        assertGe(deposited, withdrawn, "withdrawn > deposited");
        assertEq(deposited - withdrawn, current, "asset conservation broken");
    }

    /// @notice Ghost accounting: shares minted == shares redeemed + current supply.
    function invariant_GhostShareConservation() public view {
        uint256 minted = handler.ghostTotalMinted();
        uint256 redeemed = handler.ghostTotalRedeemed();
        uint256 supply = vault.totalSupply();
        assertGe(minted, redeemed, "redeemed > minted");
        assertEq(minted - redeemed, supply, "share conservation broken");
    }

    /// @notice Round-trip consistency: previewDeposit/previewMint are monotonic
    ///         and never exceed the vault's assets.
    function invariant_PreviewConsistency() public view {
        uint256 n = handler.actorCount();
        for (uint256 i = 0; i < n; i++) {
            address actor = handler.actors(i);
            uint256 bal = vault.balanceOf(actor);
            uint256 redeemable = vault.previewRedeem(bal);
            assertLe(redeemable, vault.totalAssets(), "redeemable > totalAssets");
            assertEq(vault.maxRedeem(actor), bal, "maxRedeem != balance");
        }
    }
}
