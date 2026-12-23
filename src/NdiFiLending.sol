// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "lib/openzeppelin-contracts/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "lib/openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "lib/openzeppelin-contracts/contracts/utils/Pausable.sol";
import {NdiFiVault} from "./NdiFiVault.sol";
import {IERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from
    "lib/chainlink-brownie-contracts/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";

/// @title NdiFiLending
/// @notice Collateralized lending market backed by liquidity in `NdiFiVault`.
/// @dev Loan terms and collateral parameters are configured by the owner via `initialize` and the setter functions.
contract NdiFiLending is Ownable, ReentrancyGuard, Pausable {
    /// @notice Thrown when a Chainlink feed answer is not positive.
    error PriceError();
    /// @notice Thrown when a Chainlink feed round is incomplete (`answeredInRound < roundId`).
    error IncompleteRound();
    /// @notice Thrown when a Chainlink feed answer is older than its staleness threshold.
    error StalePrice();
    /// @notice Thrown when a close factor outside the allowed range is configured.
    error InvalidCloseFactor();

    /// @notice Loan record for a borrower.
    /// @dev `collateralAmount` is the aggregate token amount locked across all collateral tokens.
    ///      Per-token locked amounts are tracked in `loanCollateralAmounts`.
    struct Loan {
        uint256 principal; // Original borrowed amount
        uint256 originationFee; // One-time origination fee
        uint256 accruedInterest; // Interest accrued since the loan was taken
        uint256 collateralAmount; // Aggregate collateral locked for this loan
        uint256 startTime; // Loan start timestamp
        uint256 lastAccrualTime; // Timestamp of the last interest accrual
        bool isActive; // Loan status
    }

    /// @notice Supported collateral token and the price feed used to value it.
    struct CollateralToken {
        address tokenAddress;
        AggregatorV3Interface priceFeed;
    }

    /// @notice Configuration for a supported collateral token, including its Chainlink price feed.
    mapping(address => CollateralToken) public supportedCollateralTokens;

    /// @notice Maximum age in seconds of a price feed answer before it is considered stale.
    mapping(address => uint256) public feedStalenessThreshold;

    /// @notice Default staleness threshold applied to newly added feeds (1 day).
    uint256 public constant DEFAULT_STALENESS_THRESHOLD = 1 days;

    /// @notice Maximum repayable share of outstanding debt per liquidation, in basis points.
    uint256 public closeFactor = 5000;

    /// @notice Pending owner proposed by the current owner in the two-step transfer flow.
    address public pendingOwner;

    /// @notice List of collateral tokens currently accepted by the market.
    address[] public supportedCollateralTokenAddresses;

    /// @notice ERC-20 token lent to borrowers.
    IERC20 public immutable lendingToken;

    /// @notice Vault that supplies loan liquidity.
    NdiFiVault public immutable vault;
    AggregatorV3Interface internal lendingTokenPriceFeed;

    /// @notice Maximum loan-to-value percentage, e.g. 75 means 75%.
    uint256 public collateralFactor;

    /// @notice Collateral value percentage at which a loan becomes liquidatable, e.g. 85 means 85%.
    uint256 public liquidationThreshold;

    /// @notice One-time origination fee rate in basis points, charged when a loan is taken.
    uint256 public originationFeeRate;

    /// @notice Liquidation penalty in basis points applied to repaid debt value.
    uint256 public liquidationPenalty;

    /// @notice Maximum allowed liquidation penalty in basis points (20%).
    uint256 public constant MAX_LIQUIDATION_PENALTY = 2000;

    /// @notice Maximum allowed staleness for a Chainlink price feed, in seconds.
    uint256 public constant MAX_PRICE_STALENESS = 1 hours;

    /// @notice Borrow rate (basis points per year) at zero utilization.
    uint256 public baseRate;

    /// @notice Borrow rate slope (basis points per year) between zero and optimal utilization.
    uint256 public slope1;

    /// @notice Borrow rate slope (basis points per year) between optimal and full utilization.
    uint256 public slope2;

    /// @notice Utilization (basis points) at which the rate curve kinks.
    uint256 public optimalUtilization;

    /// @notice Maximum borrow rate (basis points per year) at full utilization.
    uint256 public maxRate;

    /// @notice Number of seconds in a year, used by interest and reward calculations.
    uint256 public constant SECONDS_PER_YEAR = 365 * 24 * 60 * 60;

    /// @notice Basis point divisor (10,000).
    uint256 public constant BASIS_POINTS = 10000;

    /// @notice Timestamp of the last global interest accrual.
    uint256 public lastAccrualTimestamp;

    /// @notice Per-loan locked collateral amounts by borrower and collateral token.
    mapping(address => mapping(address => uint256)) public loanCollateralAmounts;

    /// @notice Collateral token addresses locked against each borrower's loan.
    mapping(address => address[]) internal loanCollateralTokens;

    /// @notice Unlocked collateral balances by account and token.
    mapping(address => mapping(address => uint256)) public collateralBalances;

    /// @notice Collateral locked against active loans by account and token.
    mapping(address => mapping(address => uint256)) public lockedCollateral;

    /// @notice Active and historical loan records by borrower.
    mapping(address => Loan) public loans;

    /// @notice Total collateral deposited across all accounts.
    uint256 public totalCollateral;

    /// @notice Total principal currently borrowed across all loans.
    uint256 public totalBorrowed;

    // Initialization tracking
    bool private initialized;

    /// @notice Emitted when a user deposits collateral.
    /// @param user Account that deposited the collateral.
    /// @param amount Amount of collateral deposited.
    event CollateralDeposited(address indexed user, uint256 amount);

    /// @notice Emitted when a user withdraws unlocked collateral.
    /// @param user Account that withdrew the collateral.
    /// @param amount Amount of collateral withdrawn.
    event CollateralWithdrawn(address indexed user, uint256 amount);

    /// @notice Emitted when a borrower takes a new loan.
    /// @param user Borrower receiving the loan.
    /// @param principal Principal amount borrowed.
    /// @param collateralLocked Amount of collateral locked for the loan.
    event LoanTaken(address indexed user, uint256 principal, uint256 collateralLocked);

    /// @notice Emitted when a borrower repays an active loan in full.
    /// @param user Borrower repaying the loan.
    /// @param amount Total amount repaid, including the origination fee.
    /// @param originationFee Origination fee included in the repayment.
    event LoanRepaid(address indexed user, uint256 amount, uint256 originationFee);

    /// @notice Emitted when an undercollateralized loan is liquidated.
    /// @param borrower Borrower whose loan was liquidated.
    /// @param liquidator Account that repaid the debt and seized collateral.
    /// @param collateralSeized Value of collateral seized, price-denominated.
    /// @param debtRepaid Amount of debt repaid by the liquidator.
    event LoanLiquidated(
        address indexed borrower, address indexed liquidator, uint256 collateralSeized, uint256 debtRepaid
    );

    /// @notice Emitted when the origination fee rate is updated.
    /// @param oldRate Previous origination fee rate in basis points.
    /// @param newRate New origination fee rate in basis points.
    event OriginationFeeRateUpdated(uint256 oldRate, uint256 newRate);

    /// @notice Emitted when a two-step ownership transfer is proposed.
    /// @param previousOwner Current owner proposing the transfer.
    /// @param newOwner Proposed new owner.
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);

    /// @notice Emitted when ownership is transferred (including renouncement).
    /// @param previousOwner Previous owner.
    /// @param newOwner New owner.
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    /// @notice Emitted when a feed's staleness threshold is updated.
    /// @param feed Address of the price feed.
    /// @param oldThreshold Previous threshold in seconds.
    /// @param newThreshold New threshold in seconds.
    event FeedStalenessThresholdUpdated(address indexed feed, uint256 oldThreshold, uint256 newThreshold);

    /// @notice Emitted when the liquidation close factor is updated.
    /// @param oldCloseFactor Previous close factor in basis points.
    /// @param newCloseFactor New close factor in basis points.
    event CloseFactorUpdated(uint256 oldCloseFactor, uint256 newCloseFactor);

    /// @notice Emitted once when the market parameters are initialized.
    /// @param collateralFactor Initial loan-to-value percentage.
    /// @param liquidationThreshold Initial liquidation threshold percentage.
    /// @param originationFeeRate Initial origination fee rate in basis points.
    /// @param penalty Initial liquidation penalty in basis points.
    event ContractInitialized(
        uint256 collateralFactor, uint256 liquidationThreshold, uint256 originationFeeRate, uint256 penalty
    );

    modifier onlyLiquidator() {
        require(msg.sender == owner(), "Not authorized liquidator");
        _;
    }

    modifier onlyInitialized() {
        require(initialized, "Contract not initialized");
        _;
    }

    /// @notice Deploys the lending market.
    /// @param _lendingToken ERC-20 token lent to borrowers.
    /// @param _vault Vault that holds the available liquidity.
    /// @param _lendingTokenPriceFeed Chainlink price feed for the lending token.
    constructor(IERC20 _lendingToken, NdiFiVault _vault, AggregatorV3Interface _lendingTokenPriceFeed)
        Ownable(msg.sender)
    {
        require(address(_lendingToken) != address(0), "Invalid lending token");
        require(address(_vault) != address(0), "Invalid vault address");

        lendingToken = _lendingToken;
        vault = _vault;
        lendingTokenPriceFeed = _lendingTokenPriceFeed;
    }

    /// @notice Adds a collateral token and its Chainlink price feed.
    /// @dev Only callable by the owner. The token must not already be supported.
    /// @param _tokenAddress Address of the collateral ERC-20 token.
    /// @param _priceFeedAddress Address of the token's Chainlink price feed.
    function addCollateralToken(address _tokenAddress, address _priceFeedAddress) external onlyOwner {
        require(_tokenAddress != address(0), "Invalid token address");
        require(_priceFeedAddress != address(0), "Invalid price feed address");
        require(supportedCollateralTokens[_tokenAddress].tokenAddress == address(0), "Token already supported");

        supportedCollateralTokens[_tokenAddress] =
            CollateralToken({tokenAddress: _tokenAddress, priceFeed: AggregatorV3Interface(_priceFeedAddress)});
        supportedCollateralTokenAddresses.push(_tokenAddress);

        if (feedStalenessThreshold[_priceFeedAddress] == 0) {
            feedStalenessThreshold[_priceFeedAddress] = DEFAULT_STALENESS_THRESHOLD;
        }
    }

    /// @notice Sets the staleness threshold for a price feed.
    /// @dev Only callable by the owner. A threshold of zero disables the staleness check for that feed.
    /// @param _feed Address of the Chainlink price feed.
    /// @param _threshold Maximum age in seconds of a valid answer.
    function setFeedStalenessThreshold(address _feed, uint256 _threshold) external onlyOwner {
        require(_feed != address(0), "Invalid price feed address");
        uint256 oldThreshold = feedStalenessThreshold[_feed];
        feedStalenessThreshold[_feed] = _threshold;
        emit FeedStalenessThresholdUpdated(_feed, oldThreshold, _threshold);
    }

    /// @notice Sets the maximum share of debt repayable per liquidation.
    /// @dev Only callable by the owner. Must be between 1 and 10,000 basis points.
    /// @param _closeFactor New close factor in basis points.
    function setCloseFactor(uint256 _closeFactor) external onlyOwner {
        if (_closeFactor == 0 || _closeFactor > BASIS_POINTS) revert InvalidCloseFactor();
        uint256 oldCloseFactor = closeFactor;
        closeFactor = _closeFactor;
        emit CloseFactorUpdated(oldCloseFactor, _closeFactor);
    }

    /// @notice Proposes a new owner for the two-step ownership transfer.
    /// @dev Only callable by the current owner. Emits `OwnershipTransferStarted`.
    /// @param _newOwner Address proposed as the new owner.
    function proposeOwner(address _newOwner) external onlyOwner {
        require(_newOwner != address(0), "Invalid new owner");
        pendingOwner = _newOwner;
        emit OwnershipTransferStarted(owner(), _newOwner);
    }

    /// @notice Accepts a pending ownership transfer.
    /// @dev Only callable by the pending owner. Emits `OwnershipTransferred`.
    function acceptOwner() external {
        require(msg.sender == pendingOwner, "Not pending owner");
        address previousOwner = owner();
        pendingOwner = address(0);
        _transferOwnership(msg.sender);
        emit OwnershipTransferred(previousOwner, msg.sender);
    }

    /// @notice Revokes a pending ownership transfer proposal.
    /// @dev Only callable by the current owner.
    function revokePendingOwner() external onlyOwner {
        pendingOwner = address(0);
    }

    /// @notice Renounces ownership and clears any pending ownership proposal.
    /// @dev Only callable by the current owner. Emits `OwnershipTransferred`.
    function renounceOwnership() public override onlyOwner {
        pendingOwner = address(0);
        address previousOwner = owner();
        _transferOwnership(address(0));
        emit OwnershipTransferred(previousOwner, address(0));
    }

    /// @notice Removes a collateral token from the supported set.
    /// @dev Only callable by the owner.
    /// @param _tokenAddress Address of the collateral token to remove.
    function removeCollateralToken(address _tokenAddress) external onlyOwner {
        require(supportedCollateralTokens[_tokenAddress].tokenAddress != address(0), "Token not supported");

        delete supportedCollateralTokens[_tokenAddress];

        for (uint256 i = 0; i < supportedCollateralTokenAddresses.length; i++) {
            if (supportedCollateralTokenAddresses[i] == _tokenAddress) {
                supportedCollateralTokenAddresses[i] =
                    supportedCollateralTokenAddresses[supportedCollateralTokenAddresses.length - 1];
                supportedCollateralTokenAddresses.pop();
                break;
            }
        }
    }

    /// @notice Sets the initial market parameters and marks the contract initialized.
    /// @dev Only callable by the owner and only once. Emits `ContractInitialized`.
    /// @param _collateralFactor Loan-to-value percentage (1-100).
    /// @param _liquidationThreshold Liquidation threshold percentage, greater than `_collateralFactor`.
    /// @param _originationFeeRate One-time origination fee rate in basis points (max 10%).
    /// @param _liquidationPenalty Liquidation penalty in basis points (max 20%).
    function initialize(
        uint256 _collateralFactor,
        uint256 _liquidationThreshold,
        uint256 _originationFeeRate,
        uint256 _liquidationPenalty
    ) external onlyOwner {
        require(!initialized, "Already initialized");
        require(_collateralFactor <= 100 && _collateralFactor > 0, "Invalid collateral factor");
        require(
            _liquidationThreshold <= 100 && _liquidationThreshold > _collateralFactor, "Invalid liquidation threshold"
        );
        require(_originationFeeRate <= 1000, "Origination fee too high"); // Max 10%
        require(_liquidationPenalty <= 2000, "Liquidation penalty too high"); // Max 20%

        collateralFactor = _collateralFactor;
        liquidationThreshold = _liquidationThreshold;
        originationFeeRate = _originationFeeRate;
        liquidationPenalty = _liquidationPenalty;

        // Default interest rate model: 2% base, 10% slope1, 100% slope2, 80% optimal, 112% max
        baseRate = 200;
        slope1 = 1000;
        slope2 = 10000;
        optimalUtilization = 8000;
        maxRate = 11200;

        lastAccrualTimestamp = block.timestamp;
        initialized = true;

        emit ContractInitialized(_collateralFactor, _liquidationThreshold, _originationFeeRate, _liquidationPenalty);
    }

    /// @notice Updates the maximum loan-to-value percentage.
    /// @dev Only callable by the owner after initialization; must remain below the liquidation threshold.
    /// @param _newFactor New loan-to-value percentage (1-100).
    function setCollateralFactor(uint256 _newFactor) external onlyOwner onlyInitialized {
        require(_newFactor <= 100 && _newFactor > 0, "Invalid collateral factor");
        require(_newFactor < liquidationThreshold, "Must be less than liquidation threshold");
        uint256 oldFactor = collateralFactor;
        collateralFactor = _newFactor;
        emit CollateralFactorUpdated(oldFactor, _newFactor);
    }

    /// @notice Updates the collateral value percentage at which loans become liquidatable.
    /// @dev Only callable by the owner after initialization; must be greater than the collateral factor.
    /// @param _newThreshold New liquidation threshold percentage.
    function setLiquidationThreshold(uint256 _newThreshold) external onlyOwner onlyInitialized {
        require(_newThreshold <= 100 && _newThreshold > collateralFactor, "Invalid liquidation threshold");
        uint256 oldThreshold = liquidationThreshold;
        liquidationThreshold = _newThreshold;
        emit LiquidationThresholdUpdated(oldThreshold, _newThreshold);
    }

    /// @notice Updates the one-time origination fee rate.
    /// @dev Only callable by the owner after initialization; emits `OriginationFeeRateUpdated`.
    /// @param _newRate New origination fee rate in basis points (max 1,000).
    function setOriginationFeeRate(uint256 _newRate) external onlyOwner onlyInitialized {
        require(_newRate <= 1000, "Origination fee too high");
        uint256 oldRate = originationFeeRate;
        originationFeeRate = _newRate;
        emit OriginationFeeRateUpdated(oldRate, _newRate);
    }

    /// @notice Updates the penalty applied when a loan is liquidated.
    /// @dev Only callable by the owner after initialization.
    /// @param _newPenalty New liquidation penalty in basis points (max 2,000).
    function setLiquidationPenalty(uint256 _newPenalty) external onlyOwner onlyInitialized {
        require(_newPenalty <= MAX_LIQUIDATION_PENALTY, "Liquidation penalty too high");
        uint256 oldPenalty = liquidationPenalty;
        liquidationPenalty = _newPenalty;
        emit LiquidationPenaltyUpdated(oldPenalty, _newPenalty);
    }

    /// @notice Updates the utilization-based interest rate model parameters.
    /// @dev Only callable by the owner after initialization. All rates are in basis points per year.
    /// @param _baseRate Borrow rate at zero utilization (max 5,000).
    /// @param _slope1 Rate slope up to optimal utilization (max 5,000).
    /// @param _slope2 Rate slope above optimal utilization (max 50,000).
    /// @param _optimalUtilization Utilization kink in basis points (1-9,999).
    /// @param _maxRate Maximum borrow rate at full utilization (max 100,000).
    function setInterestRateModel(
        uint256 _baseRate,
        uint256 _slope1,
        uint256 _slope2,
        uint256 _optimalUtilization,
        uint256 _maxRate
    ) external onlyOwner onlyInitialized {
        require(_baseRate <= 5000, "Base rate too high");
        require(_slope1 <= 5000, "Slope1 too high");
        require(_slope2 <= 50000, "Slope2 too high");
        require(_optimalUtilization > 0 && _optimalUtilization < BASIS_POINTS, "Invalid optimal utilization");
        require(_maxRate <= 100000, "Max rate too high");
        require(_baseRate + _slope1 <= _maxRate, "Max rate below kink rate");

        baseRate = _baseRate;
        slope1 = _slope1;
        slope2 = _slope2;
        optimalUtilization = _optimalUtilization;
        maxRate = _maxRate;

        emit InterestRateModelUpdated(_baseRate, _slope1, _slope2, _optimalUtilization, _maxRate);
    }

    /// @notice Pauses deposits, withdrawals, borrowing, repayments and liquidations.
    /// @dev Only callable by the owner.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes all paused market operations.
    /// @dev Only callable by the owner.
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Deposits a supported collateral token on behalf of the caller.
    /// @dev Requires prior ERC-20 approval to this contract and an initialized, unpaused market.
    /// @param _tokenAddress Address of the supported collateral token.
    /// @param _amount Amount of collateral to deposit.
    function depositCollateral(address _tokenAddress, uint256 _amount)
        external
        whenNotPaused
        nonReentrant
        onlyInitialized
    {
        require(_amount > 0, "Amount must be greater than zero");
        require(supportedCollateralTokens[_tokenAddress].tokenAddress != address(0), "Token not supported");

        collateralBalances[msg.sender][_tokenAddress] += _amount;
        totalCollateral += _amount;

        _safeTransferFrom(IERC20(_tokenAddress), msg.sender, address(this), _amount);

        emit CollateralDeposited(msg.sender, _amount);
    }

    /// @notice Withdraws collateral that is not locked against an active loan.
    /// @dev Reverts if the requested amount exceeds the unlocked balance.
    /// @param _tokenAddress Address of the collateral token.
    /// @param _amount Amount of collateral to withdraw.
    function withdrawCollateral(address _tokenAddress, uint256 _amount)
        external
        whenNotPaused
        nonReentrant
        onlyInitialized
    {
        require(_amount > 0, "Amount must be greater than zero");
        require(collateralBalances[msg.sender][_tokenAddress] >= _amount, "Insufficient collateral");

        uint256 lockedCollateralTokens = _getLockedCollateral(msg.sender, _tokenAddress);
        uint256 availableCollateral = collateralBalances[msg.sender][_tokenAddress] - lockedCollateralTokens;
        require(_amount <= availableCollateral, "Cannot withdraw collateral locked for loan");

        collateralBalances[msg.sender][_tokenAddress] -= _amount;
        totalCollateral -= _amount;

        _safeTransfer(IERC20(_tokenAddress), msg.sender, _amount);

        emit CollateralWithdrawn(msg.sender, _amount);
    }

    /// @notice Calculates the price-denominated value of all collateral deposited by an account.
    /// @param _user Account whose collateral is valued.
    /// @return Total collateral value across every supported token.
    function getCollateralValue(address _user) public view returns (uint256) {
        uint256 totalCollateralValue = 0;
        for (uint256 i = 0; i < supportedCollateralTokenAddresses.length; i++) {
            address tokenAddress = supportedCollateralTokenAddresses[i];
            uint256 collateralAmount = collateralBalances[_user][tokenAddress];
            if (collateralAmount > 0) {
                uint256 tokenPrice = _getLatestPrice(supportedCollateralTokens[tokenAddress].priceFeed);
                uint256 collateralDecimals = ERC20(tokenAddress).decimals();
                totalCollateralValue += (collateralAmount * tokenPrice) / (10 ** collateralDecimals);
            }
        }
        return totalCollateralValue;
    }

    /// @notice Returns the aggregate price-denominated value of collateral locked against a borrower's loan.
    /// @param _user Borrower to query.
    /// @return Total locked collateral value across all collateral tokens.
    function getLockedCollateralValue(address _user) public view returns (uint256) {
        uint256 totalLockedValue = 0;
        address[] storage tokens = loanCollateralTokens[_user];
        for (uint256 i = 0; i < tokens.length; i++) {
            address tokenAddress = tokens[i];
            uint256 amount = loanCollateralAmounts[_user][tokenAddress];
            if (amount > 0) {
                uint256 tokenPrice = _getLatestPrice(supportedCollateralTokens[tokenAddress].priceFeed);
                uint256 collateralDecimals = ERC20(tokenAddress).decimals();
                totalLockedValue += (amount * tokenPrice) / (10 ** collateralDecimals);
            }
        }
        return totalLockedValue;
    }

    /// @notice Borrows lending tokens against the caller's collateral.
    /// @dev The caller may have at most one active loan; the net proceeds are sent from the vault.
    /// @param _amount Principal amount to borrow, including the origination fee.
    function takeLoan(uint256 _amount) external whenNotPaused nonReentrant onlyInitialized {
        require(getCollateralValue(msg.sender) > 0, "No collateral deposited");
        require(_amount > 0, "Amount must be greater than zero");
        require(!loans[msg.sender].isActive, "Existing loan must be repaid first");

        _accrueGlobalInterest();

        // Calculate one-time origination fee
        uint256 originationFee = (_amount * originationFeeRate) / BASIS_POINTS;
        uint256 netLoanAmount = _amount - originationFee;

        // Check vault has sufficient liquidity
        require(vault.getAvailableLiquidity() >= netLoanAmount, "Insufficient vault liquidity");

        uint256 collateralValue = getCollateralValue(msg.sender);
        uint256 maxLoanValue = (collateralValue * collateralFactor) / 100;

        uint256 lendingTokenPrice = _getLatestPrice(address(lendingTokenPriceFeed));
        uint256 lendingDecimals = ERC20(address(lendingToken)).decimals();
        uint256 requestedLoanValue = (_amount * lendingTokenPrice) / (10 ** lendingDecimals);

        require(requestedLoanValue <= maxLoanValue, "Loan exceeds collateral limit");

        uint256 requiredCollateralValue = (requestedLoanValue * 100) / collateralFactor;
        require(collateralValue >= requiredCollateralValue, "Insufficient collateral for this loan");

        uint256 lockedCollateralValue = 0;
        uint256 totalLockedCollateral = 0;

        // Clear any stale per-loan collateral tracking
        _clearLoanCollateral(msg.sender);

        for (uint256 i = 0; i < supportedCollateralTokenAddresses.length; i++) {
            address tokenAddress = supportedCollateralTokenAddresses[i];
            uint256 availableAmount =
                collateralBalances[msg.sender][tokenAddress] - lockedCollateral[msg.sender][tokenAddress];

            if (availableAmount > 0) {
                uint256 tokenPrice = _getLatestPrice(supportedCollateralTokens[tokenAddress].priceFeed);
                uint256 collateralDecimals = ERC20(tokenAddress).decimals();
                uint256 availableValue = (availableAmount * tokenPrice) / (10 ** collateralDecimals);

                if (availableValue > 0) {
                    uint256 amountToLock;
                    if (lockedCollateralValue + availableValue >= requiredCollateralValue) {
                        amountToLock = ((requiredCollateralValue - lockedCollateralValue) * (10 ** collateralDecimals))
                            / tokenPrice;
                    } else {
                        amountToLock = availableAmount;
                    }

                    if (amountToLock > availableAmount) {
                        amountToLock = availableAmount;
                    }

                    lockedCollateral[msg.sender][tokenAddress] += amountToLock;
                    loanCollateralAmounts[msg.sender][tokenAddress] = amountToLock;
                    loanCollateralTokens[msg.sender].push(tokenAddress);
                    totalLockedCollateral += amountToLock;
                    lockedCollateralValue += (amountToLock * tokenPrice) / (10 ** collateralDecimals);

                    if (lockedCollateralValue >= requiredCollateralValue) {
                        break;
                    }
                }
            }
        }

        loans[msg.sender] = Loan({
            principal: _amount,
            originationFee: originationFee,
            accruedInterest: 0,
            collateralAmount: totalLockedCollateral,
            startTime: block.timestamp,
            lastAccrualTime: block.timestamp,
            isActive: true
        });

        totalBorrowed += _amount;

        // Get lending tokens from vault and send net amount to borrower
        vault.withdrawForLoan(msg.sender, netLoanAmount);

        emit LoanTaken(msg.sender, _amount, totalLockedCollateral);
    }

    /// @notice Repays an active loan in full and unlocks the borrower's collateral.
    /// @dev Requires ERC-20 approval for the total debt (principal plus origination fee).
    /// @param _amount Full debt amount to repay.
    function repayLoan(uint256 _amount) external whenNotPaused nonReentrant onlyInitialized {
        _accrueGlobalInterest();

        Loan storage userLoan = loans[msg.sender];
        require(userLoan.isActive, "No active loan");
        require(_amount > 0, "Amount must be greater than zero");

        uint256 totalDebt = _getTotalDebt(msg.sender);
        require(_amount == totalDebt, "Must repay full debt amount");

        uint256 originationFee = userLoan.originationFee;

        // Clear the loan state before external interaction (CEI ordering)
        userLoan.isActive = false;
        totalBorrowed -= userLoan.principal;

        _clearLoanCollateral(msg.sender);

        emit LoanRepaid(msg.sender, _amount, originationFee);

        // Reset loan data
        userLoan.principal = 0;
        userLoan.originationFee = 0;
        userLoan.accruedInterest = 0;
        userLoan.collateralAmount = 0;

        _safeTransferFrom(lendingToken, msg.sender, address(this), _amount);
    }

    /// @notice Liquidates an undercollateralized loan, repaying up to the close factor of the debt.
    /// @dev Only callable by the owner; the liquidator repays the capped debt and receives proportional
    /// collateral plus the liquidation penalty bonus. The loan stays active unless fully repaid.
    /// @param _borrower Address of the borrower whose loan is liquidated.
    function liquidateLoan(address _borrower) external onlyLiquidator nonReentrant onlyInitialized {
        _accrueGlobalInterest();

        Loan storage loan = loans[_borrower];
        require(loan.isActive, "No active loan");

        uint256 healthFactor = calculateHealthFactor(_borrower);
        require(healthFactor < 100, "Loan is not liquidatable");

        uint256 totalDebt = loan.principal + loan.originationFee;
        uint256 maxRepay = (totalDebt * closeFactor) / BASIS_POINTS;
        uint256 repayAmount = maxRepay > totalDebt ? totalDebt : maxRepay;
        require(repayAmount > 0, "Repay amount too small");

        uint256 lendingDecimals = ERC20(address(lendingToken)).decimals();
        uint256 repayValue = (repayAmount * _getLatestPrice(address(lendingTokenPriceFeed))) / (10 ** lendingDecimals);

        uint256 penaltyValue = (repayValue * liquidationPenalty) / BASIS_POINTS;
        uint256 collateralToSeizeValue = repayValue + penaltyValue;

        // Get collateral addresses sorted by value
        address[] memory sortedCollateral = _sortCollateral(_borrower);

        // Update global accounting & loan state before external interactions (CEI ordering)
        uint256 principalRepaid = (repayAmount * loan.principal) / totalDebt;
        if (principalRepaid > loan.principal) {
            principalRepaid = loan.principal;
        }
        totalBorrowed -= principalRepaid;

        uint256 feeRepaid = repayAmount - principalRepaid;
        loan.principal -= principalRepaid;
        loan.originationFee = loan.originationFee > feeRepaid ? loan.originationFee - feeRepaid : 0;

        bool fullyRepaid = loan.principal == 0 && loan.originationFee == 0;
        if (fullyRepaid) {
            loan.isActive = false;
        }

        // Repay debt (transfer lending token from liquidator to this contract)
        _safeTransferFrom(lendingToken, msg.sender, address(this), repayAmount);

        uint256 seizedValue = 0;

        // Loop tokens; call compact helper to seize from each token
        for (uint256 i = 0; i < sortedCollateral.length && seizedValue < collateralToSeizeValue; i++) {
            (uint256 addedValue,) =
                _seizeFromToken(_borrower, sortedCollateral[i], collateralToSeizeValue - seizedValue);
            // addedValue is the USD (or price-denominated) value we added to seizedValue
            if (addedValue > 0) {
                seizedValue += addedValue;
            }
        }

        emit LoanLiquidated(_borrower, msg.sender, seizedValue, repayAmount);
    }

    /// @notice Partially liquidates an undercollateralized loan.
    /// @dev Only callable by the owner. The liquidator repays `_debtToRepay` (plus a proportional penalty)
    ///      and receives collateral of equivalent value plus penalty.
    /// @param _borrower Address of the borrower whose loan is partially liquidated.
    /// @param _debtToRepay Amount of debt the liquidator repays.
    function partialLiquidateLoan(address _borrower, uint256 _debtToRepay)
        external
        onlyLiquidator
        nonReentrant
        onlyInitialized
    {
        _accrueGlobalInterest();

        Loan storage loan = loans[_borrower];
        require(loan.isActive, "No active loan");
        require(_debtToRepay > 0, "Amount must be greater than zero");

        uint256 healthFactor = calculateHealthFactor(_borrower);
        require(healthFactor < 100, "Loan is not liquidatable");

        uint256 totalDebt = _getTotalDebt(_borrower);
        require(_debtToRepay < totalDebt, "Use full liquidation for full debt");

        uint256 lendingDecimals = ERC20(address(lendingToken)).decimals();
        uint256 lendingPrice = _getLatestPrice(lendingTokenPriceFeed);

        uint256 debtValue = (_debtToRepay * lendingPrice) / (10 ** lendingDecimals);
        uint256 penaltyValue = (debtValue * liquidationPenalty) / BASIS_POINTS;
        uint256 collateralToSeizeValue = debtValue + penaltyValue;

        // Reduce debt proportionally: interest first, then origination fee, then principal
        uint256 remaining = _debtToRepay;
        if (remaining > 0 && loan.accruedInterest > 0) {
            uint256 payInterest = remaining < loan.accruedInterest ? remaining : loan.accruedInterest;
            loan.accruedInterest -= payInterest;
            remaining -= payInterest;
        }
        if (remaining > 0 && loan.originationFee > 0) {
            uint256 payFee = remaining < loan.originationFee ? remaining : loan.originationFee;
            loan.originationFee -= payFee;
            remaining -= payFee;
        }
        if (remaining > 0) {
            loan.principal -= remaining;
            totalBorrowed -= remaining;
        }

        // Repay debt (transfer lending token from liquidator to this contract)
        _safeTransferFrom(lendingToken, msg.sender, address(this), _debtToRepay);

        address[] memory sortedCollateral = _sortCollateral(_borrower);
        uint256 seizedValue = 0;

        for (uint256 i = 0; i < sortedCollateral.length && seizedValue < collateralToSeizeValue; i++) {
            (uint256 addedValue,) =
                _seizeFromToken(_borrower, sortedCollateral[i], collateralToSeizeValue - seizedValue);
            if (addedValue > 0) {
                seizedValue += addedValue;
            }
        }

        emit LoanLiquidated(_borrower, msg.sender, seizedValue, _debtToRepay);
    }

    function _sortCollateral(address _user) internal view returns (address[] memory) {
        address[] memory collateral = new address[](supportedCollateralTokenAddresses.length);
        uint256[] memory values = new uint256[](supportedCollateralTokenAddresses.length);

        for (uint256 i = 0; i < supportedCollateralTokenAddresses.length; i++) {
            address tokenAddress = supportedCollateralTokenAddresses[i];
            uint256 collateralAmount = collateralBalances[_user][tokenAddress];
            if (collateralAmount > 0) {
                uint256 tokenPrice = _getLatestPrice(supportedCollateralTokens[tokenAddress].priceFeed);
                uint256 collateralDecimals = ERC20(tokenAddress).decimals();
                values[i] = (collateralAmount * tokenPrice) / (10 ** collateralDecimals);
                collateral[i] = tokenAddress;
            }
        }

        for (uint256 i = 1; i < collateral.length; i++) {
            address tempAddress = collateral[i];
            uint256 tempValue = values[i];
            uint256 j = i;
            while (j > 0 && values[j - 1] < tempValue) {
                collateral[j] = collateral[j - 1];
                values[j] = values[j - 1];
                j--;
            }
            collateral[j] = tempAddress;
            values[j] = tempValue;
        }

        return collateral;
    }

    function _getLockedCollateral(address _user, address _tokenAddress) internal view returns (uint256) {
        return lockedCollateral[_user][_tokenAddress];
    }

    /// @dev Reads a Chainlink feed, validating round completeness, staleness and positivity,
    /// then normalizes the answer to 18 decimals.
    function _getLatestPrice(AggregatorV3Interface priceFeed) internal view returns (uint256) {
        (uint80 roundId, int256 answer, , uint256 updatedAt, uint80 answeredInRound) = priceFeed.latestRoundData();

        if (answeredInRound < roundId) revert IncompleteRound();
        if (answer <= 0) revert PriceError();

        uint256 threshold = feedStalenessThreshold[address(priceFeed)];
        if (threshold == 0) {
            threshold = DEFAULT_STALENESS_THRESHOLD;
        }
        if (updatedAt == 0 || block.timestamp - updatedAt > threshold) revert StalePrice();

        uint8 feedDecimals = priceFeed.decimals();
        uint256 normalized = uint256(answer);
        if (feedDecimals < 18) {
            normalized = normalized * (10 ** (18 - feedDecimals));
        } else if (feedDecimals > 18) {
            normalized = normalized / (10 ** (feedDecimals - 18));
        }
        return normalized;
    }

    /// @dev Overload accepting a feed address, used for the immutable lending token feed.
    function _getLatestPrice(address priceFeedAddress) internal view returns (uint256) {
        return _getLatestPrice(AggregatorV3Interface(priceFeedAddress));
    }

    /// @notice Returns the current utilization of the vault in basis points.
    /// @dev Utilization is `totalBorrowed / (totalBorrowed + availableLiquidity)`. Returns 0 when no assets exist.
    /// @return Utilization in basis points (0 - 10,000).
    function getUtilizationRate() public view returns (uint256) {
        uint256 availableLiquidity = vault.getAvailableLiquidity();
        uint256 totalAssets = totalBorrowed + availableLiquidity;
        if (totalAssets == 0) {
            return 0;
        }
        return (totalBorrowed * BASIS_POINTS) / totalAssets;
    }

    /// @notice Returns the current borrow rate in basis points per year for the given utilization.
    /// @dev Piecewise-linear interpolation: baseRate at 0, baseRate + slope1 at optimalUtilization,
    ///      and baseRate + slope1 + slope2 at 100% utilization (capped at maxRate).
    /// @param _utilization Utilization in basis points (0 - 10,000).
    /// @return Borrow rate in basis points per year.
    function getBorrowRate(uint256 _utilization) public view returns (uint256) {
        if (_utilization > BASIS_POINTS) {
            _utilization = BASIS_POINTS;
        }

        uint256 rate;
        if (_utilization <= optimalUtilization) {
            rate = baseRate + (slope1 * _utilization) / optimalUtilization;
        } else {
            uint256 excess = _utilization - optimalUtilization;
            rate = baseRate + slope1 + (slope2 * excess) / (BASIS_POINTS - optimalUtilization);
        }

        if (rate > maxRate) {
            rate = maxRate;
        }
        return rate;
    }

    /// @notice Returns the current borrow rate in basis points per year at the current utilization.
    /// @return Borrow rate in basis points per year.
    function getCurrentBorrowRate() external view returns (uint256) {
        return getBorrowRate(getUtilizationRate());
    }

    /// @notice Returns the total debt (principal + origination fee + accrued interest) of a borrower.
    /// @param _user Borrower to query.
    /// @return Total debt including interest accrued up to the current timestamp.
    function getTotalDebt(address _user) public view returns (uint256) {
        return _getTotalDebt(_user);
    }

    /// @dev Computes total debt including pending (unaccrued) interest for a borrower.
    function _getTotalDebt(address _user) internal view returns (uint256) {
        Loan memory loan = loans[_user];
        if (!loan.isActive) {
            return 0;
        }
        uint256 pending = _pendingInterest(loan);
        return loan.principal + loan.originationFee + loan.accruedInterest + pending;
    }

    /// @dev Computes interest accrued on a loan since its last accrual timestamp.
    function _pendingInterest(Loan memory loan) internal view returns (uint256) {
        if (!loan.isActive) {
            return 0;
        }
        uint256 elapsed = block.timestamp - loan.lastAccrualTime;
        if (elapsed == 0) {
            return 0;
        }
        uint256 rate = getBorrowRate(getUtilizationRate());
        uint256 debt = loan.principal + loan.originationFee + loan.accruedInterest;
        return (debt * rate * elapsed) / (BASIS_POINTS * SECONDS_PER_YEAR);
    }

    /// @dev Accrues interest for a single borrower and updates the global accrual timestamp.
    function _accrueInterest(address _borrower) internal {
        Loan storage loan = loans[_borrower];
        if (!loan.isActive) {
            return;
        }
        uint256 interest = _pendingInterest(loan);
        loan.lastAccrualTime = block.timestamp;
        if (interest > 0) {
            loan.accruedInterest += interest;
            emit InterestAccrued(_borrower, interest, loan.principal + loan.originationFee + loan.accruedInterest);
        }
    }

    /// @dev Accrues interest globally by updating the accrual timestamp.
    ///      Per-loan interest is computed lazily from each loan's `lastAccrualTime`.
    function _accrueGlobalInterest() internal {
        lastAccrualTimestamp = block.timestamp;
    }

    /// @dev Clears per-loan collateral tracking for a borrower.
    function _clearLoanCollateral(address _borrower) internal {
        address[] storage tokens = loanCollateralTokens[_borrower];
        for (uint256 i = 0; i < tokens.length; i++) {
            address tokenAddress = tokens[i];
            lockedCollateral[_borrower][tokenAddress] = 0;
            loanCollateralAmounts[_borrower][tokenAddress] = 0;
        }
        delete loanCollateralTokens[_borrower];
    }

    /// @dev Performs an ERC-20 transfer and reverts if it returns false.
    function _safeTransfer(IERC20 token, address to, uint256 amount) internal {
        require(token.transfer(to, amount), "Transfer failed");
    }

    /// @dev Performs an ERC-20 transferFrom and reverts if it returns false.
    function _safeTransferFrom(IERC20 token, address from, address to, uint256 amount) internal {
        require(token.transferFrom(from, to, amount), "Transfer failed");
    }
    /// @dev Seizes collateral of a single token up to `remainingValueToSeize`.
    /// @param borrower Borrower whose collateral is seized.
    /// @param tokenAddress Address of the collateral token.
    /// @param remainingValueToSeize Remaining debt value to cover.
    /// @return seizedValueAdded Value (price-denominated) that was seized.
    /// @return amountSeized Token units that were removed or transferred.
    function _seizeFromToken(address borrower, address tokenAddress, uint256 remainingValueToSeize)
        internal
        returns (uint256 seizedValueAdded, uint256 amountSeized)
    {
        uint256 collateralAmount = collateralBalances[borrower][tokenAddress];
        if (collateralAmount == 0 || remainingValueToSeize == 0) {
            return (0, 0);
        }

        uint256 tokenPrice = _getLatestPrice(supportedCollateralTokens[tokenAddress].priceFeed);
        uint256 collateralDecimals = ERC20(tokenAddress).decimals();
        uint256 value = (collateralAmount * tokenPrice) / (10 ** collateralDecimals);
        if (value == 0) {
            return (0, 0);
        }

        if (value >= remainingValueToSeize) {
            // calculate token amount that equals remainingValueToSeize
            amountSeized = (remainingValueToSeize * (10 ** collateralDecimals)) / tokenPrice;
            // rounding; ensure not to exceed collateralAmount because of rounding
            if (amountSeized > collateralAmount) {
                amountSeized = collateralAmount;
            }
        } else {
            amountSeized = collateralAmount;
        }

        // Update storage and transfer to msg.sender (liquidator)
        collateralBalances[borrower][tokenAddress] -= amountSeized;
        if (lockedCollateral[borrower][tokenAddress] >= amountSeized) {
            lockedCollateral[borrower][tokenAddress] -= amountSeized;
        } else {
            lockedCollateral[borrower][tokenAddress] = 0;
        }
        if (loanCollateralAmounts[borrower][tokenAddress] >= amountSeized) {
            loanCollateralAmounts[borrower][tokenAddress] -= amountSeized;
        } else {
            loanCollateralAmounts[borrower][tokenAddress] = 0;
        }
        totalCollateral -= amountSeized;

        seizedValueAdded = (amountSeized * tokenPrice) / (10 ** collateralDecimals);

        _safeTransfer(IERC20(tokenAddress), msg.sender, amountSeized);
    }

    /// @notice Returns the price-denominated value of a borrower's active principal.
    /// @param _user Borrower to query.
    /// @return Value of the outstanding principal, or zero when no loan is active.
    function getLoanValue(address _user) public view returns (uint256) {
        Loan memory loan = loans[_user];
        if (!loan.isActive) {
            return 0;
        }
        uint256 loanAmount = loan.principal;
        uint256 tokenPrice = _getLatestPrice(address(lendingTokenPriceFeed));
        uint256 lendingDecimals = ERC20(address(lendingToken)).decimals();
        return (loanAmount * tokenPrice) / (10 ** lendingDecimals);
    }

    /// @notice Calculates the health factor of a borrower's loan.
    /// @dev A value below 100 means the loan is liquidatable; accounts without a loan return the maximum value.
    /// @param _borrower Borrower to query.
    /// @return Health factor scaled by 100.
    function calculateHealthFactor(address _borrower) public view returns (uint256) {
        if (!initialized) return type(uint256).max;

        Loan memory loan = loans[_borrower];
        if (!loan.isActive) return type(uint256).max;

        uint256 totalDebtValue = getLoanValue(_borrower);
        if (totalDebtValue == 0) return type(uint256).max;

        // Aggregate value of collateral locked against the loan, across all collateral tokens
        uint256 collateralValue = getLockedCollateralValue(_borrower);
        uint256 liquidationValue = (collateralValue * liquidationThreshold) / 100;

        return (liquidationValue * 100) / totalDebtValue;
    }

    /// @notice Returns the full loan record and health information for an account.
    /// @param _user Borrower to query.
    /// @return principal Outstanding principal.
    /// @return originationFee Origination fee charged when the loan was taken.
    /// @return totalDebt Principal plus origination fee.
    /// @return collateralAmount Collateral locked for the loan.
    /// @return healthFactor Health factor scaled by 100, or the maximum value when no loan is active.
    /// @return isActive Whether the account currently has an active loan.
    function getLoanDetails(address _user)
        external
        view
        returns (
            uint256 principal,
            uint256 originationFee,
            uint256 totalDebt,
            uint256 collateralAmount,
            uint256 healthFactor,
            bool isActive
        )
    {
        if (!initialized) {
            return (0, 0, 0, 0, type(uint256).max, false);
        }

        Loan memory userLoan = loans[_user];
        uint256 totalDebtAmount = userLoan.isActive ? _getTotalDebt(_user) : 0;
        uint256 healthFactorValue = userLoan.isActive ? calculateHealthFactor(_user) : type(uint256).max;

        return (
            userLoan.principal,
            userLoan.originationFee,
            totalDebtAmount,
            userLoan.collateralAmount,
            healthFactorValue,
            userLoan.isActive
        );
    }

    /// @notice Returns aggregate market statistics.
    /// @return totalCollateralAmount Total collateral deposited across all accounts.
    /// @return totalBorrowedAmount Total principal currently borrowed.
    /// @return availableLiquidity Lending token balance available in the vault.
    /// @return utilizationRate Percentage of liquidity currently borrowed, scaled by 100.
    function getContractStats()
        external
        view
        returns (
            uint256 totalCollateralAmount,
            uint256 totalBorrowedAmount,
            uint256 availableLiquidity,
            uint256 utilizationRate
        )
    {
        uint256 liquidity = vault.getAvailableLiquidity();
        uint256 utilization = totalBorrowed == 0 ? 0 : (totalBorrowed * 100) / (totalBorrowed + liquidity);

        return (totalCollateral, totalBorrowed, liquidity, utilization);
    }

    /// @notice Reports whether the market parameters have been initialized.
    /// @return True once `initialize` has been called.
    function isInitialized() external view returns (bool) {
        return initialized;
    }

    /// @notice Transfers tokens accidentally sent to this contract to the owner.
    /// @dev Only callable by the owner.
    /// @param _token Address of the ERC-20 token to recover.
    /// @param _amount Amount of tokens to transfer.
    function emergencyWithdraw(IERC20 _token, uint256 _amount) external onlyOwner {
        _safeTransfer(_token, owner(), _amount);
    }
}
