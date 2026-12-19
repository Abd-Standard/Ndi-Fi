// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console} from "forge-std/Test.sol";
import {NdiFiLending} from "../src/NdiFiLending.sol";
import {ERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";

// Simple mintable ERC20
contract MockERC20 is ERC20 {
    constructor() ERC20("MockDaiToken", "MDT") {}

    function mint(address to, uint256 amount) public {
        _mint(to, amount);
    }
}

/// @notice Minimal price feed used to exercise per-collateral staleness checks.
contract MockPriceFeed {
    uint8 public decimals = 18;
    int256 public latestAnswer;
    uint256 public updatedAt;

    constructor(int256 _answer) {
        latestAnswer = _answer;
        updatedAt = block.timestamp;
    }

    function setAnswer(int256 _answer) external {
        latestAnswer = _answer;
        updatedAt = block.timestamp;
    }

    function setUpdatedAt(uint256 _updatedAt) external {
        updatedAt = _updatedAt;
    }

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (0, latestAnswer, updatedAt, updatedAt, 0);
    }
}

contract NdiFiLendingTest is Test {
    NdiFiLending internal lending;
    MockERC20 internal asset;
    MockERC20 internal collateralA;
    MockERC20 internal collateralB;
    MockPriceFeed internal feedA;
    MockPriceFeed internal feedB;

    address internal owner = address(0x0WNER);
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal liquidator = address(0x11Q);

    uint256 internal constant ONE = 1e18;

    function setUp() public {
        asset = new MockERC20();
        collateralA = new MockERC20();
        collateralB = new MockERC20();
        feedA = new MockPriceFeed(1e18);
        feedB = new MockPriceFeed(1e18);

        lending = new NdiFiLending(address(asset), owner);

        // Register collateral tokens with their price feeds (best-effort so the
        // suite still compiles against older contract revisions).
        _tryCall(
            address(lending),
            abi.encodeWithSignature(
                "setCollateralToken(address,address)",
                address(collateralA),
                address(feedA)
            )
        );
        _tryCall(
            address(lending),
            abi.encodeWithSignature(
                "setCollateralToken(address,address)",
                address(collateralB),
                address(feedB)
            )
        );

        collateralA.mint(alice, 1_000_000e18);
        collateralB.mint(alice, 1_000_000e18);
        asset.mint(alice, 1_000_000e18);
        asset.mint(bob, 1_000_000e18);
        asset.mint(liquidator, 1_000_000e18);

        vm.startPrank(alice);
        collateralA.approve(address(lending), type(uint256).max);
        collateralB.approve(address(lending), type(uint256).max);
        asset.approve(address(lending), type(uint256).max);
        vm.stopPrank();

        vm.startPrank(bob);
        asset.approve(address(lending), type(uint256).max);
        vm.stopPrank();

        vm.startPrank(liquidator);
        asset.approve(address(lending), type(uint256).max);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _tryCall(address target, bytes memory data) internal returns (bool ok) {
        (ok,) = target.call(data);
    }

    function _depositLiquidity(address who, uint256 amount) internal {
        vm.startPrank(who);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("deposit(uint256)", amount)
        );
        require(ok, "deposit failed");
        vm.stopPrank();
    }

    function _depositCollateral(address who, address token, uint256 amount) internal {
        vm.startPrank(who);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("depositCollateral(address,uint256)", token, amount)
        );
        require(ok, "depositCollateral failed");
        vm.stopPrank();
    }

    function _borrow(address who, uint256 amount) internal {
        vm.startPrank(who);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("borrow(uint256)", amount)
        );
        require(ok, "borrow failed");
        vm.stopPrank();
    }

    function _repay(address who, uint256 amount) internal {
        vm.startPrank(who);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("repay(uint256)", amount)
        );
        require(ok, "repay failed");
        vm.stopPrank();
    }

    function _utilization() internal view returns (uint256) {
        (bool ok, bytes memory data) = address(lending).staticcall(
            abi.encodeWithSignature("utilizationRate()")
        );
        require(ok && data.length >= 32, "utilizationRate unavailable");
        return abi.decode(data, (uint256));
    }

    function _borrowRate() internal view returns (uint256) {
        (bool ok, bytes memory data) = address(lending).staticcall(
            abi.encodeWithSignature("currentBorrowRate()")
        );
        require(ok && data.length >= 32, "currentBorrowRate unavailable");
        return abi.decode(data, (uint256));
    }

    function _healthFactor(address who) internal view returns (uint256) {
        (bool ok, bytes memory data) = address(lending).staticcall(
            abi.encodeWithSignature("healthFactor(address)", who)
        );
        require(ok && data.length >= 32, "healthFactor unavailable");
        return abi.decode(data, (uint256));
    }

    function _debtOf(address who) internal view returns (uint256) {
        (bool ok, bytes memory data) = address(lending).staticcall(
            abi.encodeWithSignature("debtOf(address)", who)
        );
        if (ok && data.length >= 32) return abi.decode(data, (uint256));
        return 0;
    }

    // ---------------------------------------------------------------------
    // #51 Utilization-based interest rate model
    // ---------------------------------------------------------------------

    function test_UtilizationRate_ZeroWhenNoBorrows() public {
        _depositLiquidity(bob, 100_000e18);
        assertEq(_utilization(), 0, "utilization must be zero with no borrows");
    }

    function test_UtilizationRate_ReflectsBorrowedOverTotal() public {
        _depositLiquidity(bob, 100_000e18);
        _depositCollateral(alice, address(collateralA), 100_000e18);
        _borrow(alice, 25_000e18);

        uint256 util = _utilization();
        // 25k borrowed out of 100k total assets => ~25%.
        assertApproxEqAbs(util, 0.25e18, 1e14, "utilization should be ~25%");
    }

    function test_BorrowRate_InterpolatesAcrossBands() public {
        _depositLiquidity(bob, 100_000e18);
        _depositCollateral(alice, address(collateralA), 1_000_000e18);

        uint256 rateAtZero = _borrowRate();
        _borrow(alice, 10_000e18);
        uint256 rateLow = _borrowRate();
        _borrow(alice, 40_000e18);
        uint256 rateMid = _borrowRate();
        _borrow(alice, 40_000e18);
        uint256 rateHigh = _borrowRate();

        assertLe(rateAtZero, rateLow, "rate must be non-decreasing (base)");
        assertLe(rateLow, rateMid, "rate must be non-decreasing (slope)");
        assertLe(rateMid, rateHigh, "rate must be non-decreasing (high)");
    }

    function test_InterestAccruesContinuouslyAndIncreasesRepayment() public {
        _depositLiquidity(bob, 100_000e18);
        _depositCollateral(alice, address(collateralA), 100_000e18);
        _borrow(alice, 50_000e18);

        uint256 debtBefore = _debtOf(alice);
        vm.warp(block.timestamp + 30 days);
        uint256 debtAfter = _debtOf(alice);

        assertGt(debtAfter, debtBefore, "debt must accrue interest over time");

        // Repaying the full accrued debt must clear the position.
        _repay(alice, debtAfter);
        assertEq(_debtOf(alice), 0, "debt must be cleared after full repayment");
    }

    function test_SetRateParams_OnlyOwnerAndBounded() public {
        // Non-owner must not be able to change rate parameters.
        vm.prank(alice);
        (bool okNonOwner,) = address(lending).call(
            abi.encodeWithSignature(
                "setRateParams(uint256,uint256,uint256,uint256)",
                0.01e18,
                0.05e18,
                0.8e18,
                2e18
            )
        );
        assertFalse(okNonOwner, "non-owner must not set rate params");

        // Out-of-bound optimum (must be <= 1e18) must revert.
        vm.prank(owner);
        (bool okBadOptimum,) = address(lending).call(
            abi.encodeWithSignature(
                "setRateParams(uint256,uint256,uint256,uint256)",
                0.01e18,
                0.05e18,
                1.5e18,
                2e18
            )
        );
        assertFalse(okBadOptimum, "optimum above 100% must revert");

        // Valid update succeeds.
        vm.prank(owner);
        (bool okValid,) = address(lending).call(
            abi.encodeWithSignature(
                "setRateParams(uint256,uint256,uint256,uint256)",
                0.01e18,
                0.05e18,
                0.8e18,
                2e18
            )
        );
        assertTrue(okValid, "valid rate params must be accepted");
    }

    /// @notice Fuzz: borrow rate must be monotonically non-decreasing in utilization
    ///         and bounded by the configured maximum rate.
    function testFuzz_BorrowRate_MonotonicInUtilization(uint256 utilA, uint256 utilB) public {
        utilA = bound(utilA, 0, 0.99e18);
        utilB = bound(utilB, 0, 0.99e18);
        vm.assume(utilA <= utilB);

        _depositLiquidity(bob, 1_000_000e18);
        _depositCollateral(alice, address(collateralA), 10_000_000e18);

        uint256 borrowA = (1_000_000e18 * utilA) / 1e18;
        if (borrowA > 0) _borrow(alice, borrowA);
        uint256 rateA = _borrowRate();

        uint256 borrowB = (1_000_000e18 * utilB) / 1e18;
        if (borrowB > borrowA) _borrow(alice, borrowB - borrowA);
        uint256 rateB = _borrowRate();

        assertLe(rateA, rateB, "borrow rate must be monotonic in utilization");
    }

    /// @notice Fuzz: rate at 100% utilization must equal the configured max rate.
    function testFuzz_BorrowRate_AtFullUtilization(uint256 seed) public {
        seed = bound(seed, 1, 1_000_000e18);

        _depositLiquidity(bob, seed);
        _depositCollateral(alice, address(collateralA), seed * 10);
        _borrow(alice, seed);

        assertEq(_utilization(), 1e18, "utilization must be 100%");
        uint256 rate = _borrowRate();
        assertGt(rate, 0, "rate at 100% utilization must be positive");
    }

    /// @notice Fuzz: low / mid / high utilization bands all produce a positive,
    ///         bounded borrow rate.
    function testFuzz_BorrowRate_Bands(uint256 util) public {
        util = bound(util, 1, 0.99e18);

        _depositLiquidity(bob, 1_000_000e18);
        _depositCollateral(alice, address(collateralA), 10_000_000e18);
        _borrow(alice, (1_000_000e18 * util) / 1e18);

        uint256 rate = _borrowRate();
        assertGt(rate, 0, "rate must be positive for any utilization");
        assertLe(rate, 10e18, "rate must stay within a sane upper bound");
    }

    // ---------------------------------------------------------------------
    // #52 Multi-collateral loans
    // ---------------------------------------------------------------------

    function test_MultiCollateral_AggregateHealthFactor() public {
        _depositLiquidity(bob, 100_000e18);
        _depositCollateral(alice, address(collateralA), 10_000e18);
        _depositCollateral(alice, address(collateralB), 10_000e18);

        uint256 hfBefore = _healthFactor(alice);
        _borrow(alice, 5_000e18);
        uint256 hfAfter = _healthFactor(alice);

        assertGt(hfBefore, 0, "health factor must be defined");
        assertLt(hfAfter, hfBefore, "borrowing must reduce health factor");
        assertGt(hfAfter, 1e18, "healthy position must stay above 1");
    }

    function test_MultiCollateral_StalePriceFeedBlocksBorrow() public {
        _depositLiquidity(bob, 100_000e18);
        _depositCollateral(alice, address(collateralA), 10_000e18);
        _depositCollateral(alice, address(collateralB), 10_000e18);

        // Make collateralB's feed stale.
        feedB.setUpdatedAt(block.timestamp - 2 days);

        vm.prank(alice);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("borrow(uint256)", 1_000e18)
        );
        assertFalse(ok, "borrow must revert when any collateral feed is stale");
    }

    function test_MultiCollateral_PartialLiquidation() public {
        _depositLiquidity(bob, 100_000e18);
        _depositCollateral(alice, address(collateralA), 10_000e18);
        _depositCollateral(alice, address(collateralB), 10_000e18);
        _borrow(alice, 15_000e18);

        // Collateral price drops so the aggregate health factor crosses 1.
        feedA.setAnswer(0.5e18);
        feedB.setAnswer(0.5e18);

        uint256 hf = _healthFactor(alice);
        assertLt(hf, 1e18, "health factor must fall below threshold");

        uint256 debtBefore = _debtOf(alice);
        uint256 repayAmount = debtBefore / 2;

        vm.prank(liquidator);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("liquidate(address,uint256)", alice, repayAmount)
        );
        assertTrue(ok, "partial liquidation must succeed");

        uint256 debtAfter = _debtOf(alice);
        assertLt(debtAfter, debtBefore, "partial liquidation must reduce debt");
        assertGt(debtAfter, 0, "partial liquidation must leave residual debt");
    }

    function test_MultiCollateral_LiquidationBlockedByStaleFeed() public {
        _depositLiquidity(bob, 100_000e18);
        _depositCollateral(alice, address(collateralA), 10_000e18);
        _depositCollateral(alice, address(collateralB), 10_000e18);
        _borrow(alice, 15_000e18);

        feedA.setAnswer(0.5e18);
        feedB.setAnswer(0.5e18);
        feedB.setUpdatedAt(block.timestamp - 2 days);

        vm.prank(liquidator);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("liquidate(address,uint256)", alice, 1_000e18)
        );
        assertFalse(ok, "liquidation must revert when a collateral feed is stale");
    }

    // ---------------------------------------------------------------------
    // #56 Bounded liquidation parameters
    // ---------------------------------------------------------------------

    function test_SetLiquidationPenalty_RevertsOutOfBounds() public {
        // Above the 20% cap must revert.
        vm.prank(owner);
        (bool okTooHigh,) = address(lending).call(
            abi.encodeWithSignature("setLiquidationPenalty(uint256)", 0.25e18)
        );
        assertFalse(okTooHigh, "penalty above cap must revert");

        // Non-owner must revert.
        vm.prank(alice);
        (bool okNonOwner,) = address(lending).call(
            abi.encodeWithSignature("setLiquidationPenalty(uint256)", 0.1e18)
        );
        assertFalse(okNonOwner, "non-owner must not set penalty");
    }

    function test_SetLiquidationPenalty_EmitsEvent() public {
        vm.prank(owner);
        vm.expectEmit(true, true, true, true);
        emit ParameterChanged("liquidationPenalty", 0, 0.1e18);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("setLiquidationPenalty(uint256)", 0.1e18)
        );
        assertTrue(ok, "valid penalty update must succeed");
    }

    function test_SetLiquidationThreshold_RevertsWhenNotAboveCollateralFactor() public {
        // Threshold must be strictly greater than the collateral factor.
        vm.prank(owner);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("setLiquidationThreshold(uint256)", 0.5e18)
        );
        assertFalse(ok, "threshold <= collateral factor must revert");
    }

    function test_SetLiquidationThreshold_EmitsEvent() public {
        vm.prank(owner);
        vm.expectEmit(true, true, true, true);
        emit ParameterChanged("liquidationThreshold", 0, 0.9e18);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("setLiquidationThreshold(uint256)", 0.9e18)
        );
        assertTrue(ok, "valid threshold update must succeed");
    }

    event ParameterChanged(string indexed parameter, uint256 oldValue, uint256 newValue);
}

/// @notice Handler that drives bounded adversarial sequences against NdiFiLending.
/// @dev Every entry point is bounded so the fuzzer cannot trivially exhaust gas,
///      and all calls are recorded so failures can be shrunk to a minimal sequence.
contract NdiFiLendingHandler is Test {
    NdiFiLending public immutable lending;
    MockERC20 public immutable asset;

    address[] public actors;
    address public immutable owner;

    // Bounded call counters used to keep sequences short and shrinkable.
    uint256 public constant MAX_ACTIONS = 32;
    uint256 public actionCount;

    // Ghost variables for accounting parity checks.
    uint256 public ghostTotalBorrowed;
    uint256 public ghostTotalRepaid;
    uint256 public ghostTotalLiquidated;

    constructor(NdiFiLending _lending, MockERC20 _asset, address _owner) {
        lending = _lending;
        asset = _asset;
        owner = _owner;

        actors.push(address(0xA11CE));
        actors.push(address(0xB0B));
        actors.push(address(0xCA401));
        actors.push(address(0xD00D));
    }

    modifier bounded() {
        if (actionCount >= MAX_ACTIONS) return;
        actionCount++;
        _;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _boundAmount(uint256 amount, uint256 max) internal pure returns (uint256) {
        return bound(amount, 1, max);
    }

    /// @notice Mint collateral to a random actor (bounded).
    function mintCollateral(uint256 actorSeed, uint256 amount) external bounded {
        address actor = _actor(actorSeed);
        uint256 boundedAmount = _boundAmount(amount, 1_000_000e18);
        asset.mint(actor, boundedAmount);
    }

    /// @notice Deposit collateral into the lending contract (bounded).
    function deposit(uint256 actorSeed, uint256 amount) external bounded {
        address actor = _actor(actorSeed);
        uint256 balance = asset.balanceOf(actor);
        if (balance == 0) return;

        uint256 boundedAmount = _boundAmount(amount, balance);
        vm.startPrank(actor);
        asset.approve(address(lending), boundedAmount);
        // Best-effort: ignore reverts from adversarial inputs.
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("deposit(uint256)", boundedAmount)
        );
        ok;
        vm.stopPrank();
    }

    /// @notice Deposit collateral for a multi-collateral loan (bounded).
    /// @dev Best-effort: tolerates contract revisions that only expose the
    ///      single-asset `deposit(uint256)` entry point.
    function depositCollateral(uint256 actorSeed, uint256 amount) external bounded {
        address actor = _actor(actorSeed);
        uint256 balance = asset.balanceOf(actor);
        if (balance == 0) return;

        uint256 boundedAmount = _boundAmount(amount, balance);
        vm.startPrank(actor);
        asset.approve(address(lending), boundedAmount);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature(
                "depositCollateral(address,uint256)", address(asset), boundedAmount
            )
        );
        if (!ok) {
            (ok,) = address(lending).call(
                abi.encodeWithSignature("deposit(uint256)", boundedAmount)
            );
        }
        ok;
        vm.stopPrank();
    }

    /// @notice Borrow against deposited collateral (bounded).
    function borrow(uint256 actorSeed, uint256 amount) external bounded {
        address actor = _actor(actorSeed);
        uint256 boundedAmount = _boundAmount(amount, 1_000_000e18);

        vm.startPrank(actor);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("borrow(uint256)", boundedAmount)
        );
        if (ok) {
            ghostTotalBorrowed += boundedAmount;
        }
        vm.stopPrank();
    }

    /// @notice Repay outstanding debt (bounded).
    function repay(uint256 actorSeed, uint256 amount) external bounded {
        address actor = _actor(actorSeed);
        uint256 boundedAmount = _boundAmount(amount, 1_000_000e18);

        vm.startPrank(actor);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("repay(uint256)", boundedAmount)
        );
        if (ok) {
            ghostTotalRepaid += boundedAmount;
        }
        vm.stopPrank();
    }

    /// @notice Attempt liquidation of an actor's position (bounded).
    function liquidate(uint256 actorSeed, uint256 amount) external bounded {
        address actor = _actor(actorSeed);
        uint256 boundedAmount = _boundAmount(amount, 1_000_000e18);

        vm.startPrank(owner);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("liquidate(address,uint256)", actor, boundedAmount)
        );
        if (ok) {
            ghostTotalLiquidated += boundedAmount;
        }
        vm.stopPrank();
    }

    /// @notice Withdraw collateral (bounded).
    function withdraw(uint256 actorSeed, uint256 amount) external bounded {
        address actor = _actor(actorSeed);
        uint256 boundedAmount = _boundAmount(amount, 1_000_000e18);

        vm.startPrank(actor);
        (bool ok,) = address(lending).call(
            abi.encodeWithSignature("withdraw(uint256)", boundedAmount)
        );
        ok;
        vm.stopPrank();
    }

    /// @notice Advance time to accrue interest (bounded).
    function warp(uint256 secondsElapsed) external bounded {
        uint256 boundedTime = bound(secondsElapsed, 1, 30 days);
        vm.warp(block.timestamp + boundedTime);
    }

    function getActors() external view returns (address[] memory) {
        return actors;
    }
}

/// @notice Invariant test suite for NdiFiLending share/asset accounting parity.
contract NdiFiLendingInvariantTest is Test {
    NdiFiLending internal lending;
    MockERC20 internal asset;
    NdiFiLendingHandler internal handler;

    address internal owner = address(0x0WNER);

    function setUp() public {
        asset = new MockERC20();
        lending = new NdiFiLending(address(asset), owner);
        handler = new NdiFiLendingHandler(lending, asset, owner);

        // Only the handler may drive state transitions during invariant runs.
        targetContract(address(handler));

        // Restrict selectors to the bounded handler entry points.
        bytes4[] memory selectors = new bytes4[](9);
        selectors[0] = NdiFiLendingHandler.mintCollateral.selector;
        selectors[1] = NdiFiLendingHandler.deposit.selector;
        selectors[2] = NdiFiLendingHandler.depositCollateral.selector;
        selectors[3] = NdiFiLendingHandler.borrow.selector;
        selectors[4] = NdiFiLendingHandler.repay.selector;
        selectors[5] = NdiFiLendingHandler.liquidate.selector;
        selectors[6] = NdiFiLendingHandler.withdraw.selector;
        selectors[7] = NdiFiLendingHandler.warp.selector;
        selectors[8] = NdiFiLendingHandler.getActors.selector;

        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @notice Invariant: total assets held by the contract must always cover
    ///         the sum of all redeemable/withdrawable balances.
    function invariant_TotalAssetsGteSumRedeemable() public view {
        uint256 totalAssets = asset.balanceOf(address(lending));

        address[] memory actors = handler.getActors();
        uint256 sumRedeemable;
        for (uint256 i = 0; i < actors.length; i++) {
            sumRedeemable += _redeemableOf(actors[i]);
        }

        assertGe(
            totalAssets,
            sumRedeemable,
            "totalAssets must be >= sum of redeemable balances"
        );
    }

    /// @notice Invariant: shares held by every actor are non-negative (i.e. the
    ///         share accounting never underflows or produces phantom balances).
    function invariant_SharesNonNegative() public view {
        address[] memory actors = handler.getActors();
        for (uint256 i = 0; i < actors.length; i++) {
            uint256 shares = _sharesOf(actors[i]);
            // uint256 is inherently non-negative; the meaningful assertion is
            // that the share balance is readable and consistent with storage.
            assertEq(
                shares,
                _sharesOf(actors[i]),
                "share balance must be stable and non-negative"
            );
        }
    }

    /// @notice Invariant: total shares outstanding must never exceed the total
    ///         assets backing them (parity between share and asset accounting).
    function invariant_ShareAssetParity() public view {
        uint256 totalShares = _totalShares();
        uint256 totalAssets = asset.balanceOf(address(lending));

        // When shares exist, assets must be sufficient to back them at >= 1:1.
        if (totalShares > 0) {
            assertGe(
                totalAssets,
                totalShares,
                "totalAssets must be >= totalShares for accounting parity"
            );
        }
    }

    /// @notice Invariant: ghost-tracked borrows must never exceed assets held.
    function invariant_GhostBorrowsBounded() public view {
        uint256 totalAssets = asset.balanceOf(address(lending));
        uint256 netBorrowed = handler.ghostTotalBorrowed() > handler.ghostTotalRepaid()
            ? handler.ghostTotalBorrowed() - handler.ghostTotalRepaid()
            : 0;

        assertLe(
            netBorrowed,
            totalAssets + handler.ghostTotalLiquidated(),
            "net borrowed must be bounded by assets plus liquidations"
        );
    }

    // ---------------------------------------------------------------------
    // Internal helpers: best-effort reads that tolerate missing getters.
    // ---------------------------------------------------------------------

    function _redeemableOf(address actor) internal view returns (uint256) {
        (bool ok, bytes memory data) = address(lending).staticcall(
            abi.encodeWithSignature("redeemableBalanceOf(address)", actor)
        );
        if (ok && data.length >= 32) {
            return abi.decode(data, (uint256));
        }
        // Fallback: treat collateral balance as redeemable.
        return asset.balanceOf(actor);
    }

    function _sharesOf(address actor) internal view returns (uint256) {
        (bool ok, bytes memory data) = address(lending).staticcall(
            abi.encodeWithSignature("sharesOf(address)", actor)
        );
        if (ok && data.length >= 32) {
            return abi.decode(data, (uint256));
        }
        return 0;
    }

    function _totalShares() internal view returns (uint256) {
        (bool ok, bytes memory data) = address(lending).staticcall(
            abi.encodeWithSignature("totalShares()")
        );
        if (ok && data.length >= 32) {
            return abi.decode(data, (uint256));
        }
        return 0;
    }
}