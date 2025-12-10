// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/token/ERC20/IERC20.sol";
import "@openzeppelin/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/utils/ReentrancyGuard.sol";
import "../abstract/AbstractCallback.sol";
import "../interfaces/IAavePool.sol";
import "../interfaces/ISwapRouter.sol";

/**
 * @title LoopExecutor
 * @notice Destination contract that executes loop steps via callbacks from Reactive Network
 * @dev Handles supply, borrow, swap operations with comprehensive edge case handling
 */
contract LoopExecutor is AbstractCallback, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============ Events ============

    event LoopStepExecuted(
        address indexed user,
        uint8 stepType,
        uint256 amountIn,
        uint256 amountOut,
        uint256 healthFactor
    );

    event UnwindStepExecuted(
        address indexed user,
        uint8 stepType,
        uint256 amount
    );

    event LoopingComplete(
        address indexed user,
        uint256 totalCollateral,
        uint256 totalDebt,
        uint256 finalLTV
    );

    event EdgeCaseHandled(
        address indexed user,
        string reason,
        uint256 value
    );

    // ============ Errors ============

    error InsufficientLiquidity(uint256 available, uint256 required);
    error BorrowCapExceeded(uint256 cap, uint256 currentDebt, uint256 requested);
    error SlippageExceeded(uint256 expected, uint256 actual, uint256 maxSlippage);
    error HealthFactorTooLow(uint256 healthFactor, uint256 minimum);
    error InvalidCallback();

    // ============ Constants ============

    uint256 public constant MIN_HEALTH_FACTOR = 1.1e18;  // 1.1
    uint256 public constant BASIS_POINTS = 10000;
    uint256 public constant VARIABLE_RATE_MODE = 2;
    uint24 public constant UNISWAP_FEE = 3000;  // 0.3%

    // ============ State ============

    IAavePool public immutable aavePool;
    IPoolDataProvider public immutable dataProvider;
    ISwapRouter public immutable swapRouter;
    address public immutable looperVault;

    struct ExecutionState {
        uint256 suppliedAmount;
        uint256 borrowedAmount;
        uint256 swappedAmount;
        uint256 loopCount;
        bool isComplete;
    }

    mapping(address => ExecutionState) public executionStates;

    // ============ Constructor ============

    constructor(
        address _callbackProxy,
        address _aavePool,
        address _dataProvider,
        address _swapRouter,
        address _looperVault
    ) AbstractCallback(_callbackProxy) {
        aavePool = IAavePool(_aavePool);
        dataProvider = IPoolDataProvider(_dataProvider);
        swapRouter = ISwapRouter(_swapRouter);
        looperVault = _looperVault;
    }

    // ============ Callback Functions ============

    /**
     * @notice Execute initial supply of collateral to Aave
     * @dev Called by Reactive Network callback
     */
    function executeSupply(
        address _rvm_id,
        address user,
        address collateralToken,
        uint256 amount
    ) external rvmIdOnly(_rvm_id) nonReentrant {
        // Transfer from vault
        IERC20(collateralToken).safeTransferFrom(looperVault, address(this), amount);
        
        // Approve Aave pool
        IERC20(collateralToken).forceApprove(address(aavePool), amount);
        
        // Supply to Aave on behalf of this contract (we manage the position)
        aavePool.supply(collateralToken, amount, address(this), 0);

        executionStates[user].suppliedAmount += amount;

        (,,,,, uint256 healthFactor) = aavePool.getUserAccountData(address(this));

        emit LoopStepExecuted(user, 0, amount, amount, healthFactor);
    }

    /**
     * @notice Execute borrow from Aave with edge case handling
     */
    function executeBorrow(
        address _rvm_id,
        address user,
        address borrowToken,
        uint256 amount,
        uint256 maxSlippage
    ) external rvmIdOnly(_rvm_id) nonReentrant {
        // Edge Case 1: Check available liquidity
        uint256 availableLiquidity = _getAvailableLiquidity(borrowToken);
        if (amount > availableLiquidity) {
            // Reduce borrow amount to available liquidity
            uint256 adjustedAmount = (availableLiquidity * 95) / 100; // 95% of available
            emit EdgeCaseHandled(user, "Liquidity adjusted", adjustedAmount);
            amount = adjustedAmount;
            
            if (amount == 0) {
                revert InsufficientLiquidity(availableLiquidity, amount);
            }
        }

        // Edge Case 2: Check borrow cap
        (uint256 borrowCap, ) = dataProvider.getReserveCaps(borrowToken);
        uint256 currentTotalDebt = dataProvider.getTotalDebt(borrowToken);
        
        if (borrowCap > 0 && currentTotalDebt + amount > borrowCap * 1e18) {
            uint256 maxBorrowable = (borrowCap * 1e18) - currentTotalDebt;
            if (maxBorrowable < amount) {
                emit EdgeCaseHandled(user, "Borrow cap adjusted", maxBorrowable);
                amount = (maxBorrowable * 95) / 100;
                
                if (amount == 0) {
                    revert BorrowCapExceeded(borrowCap * 1e18, currentTotalDebt, amount);
                }
            }
        }

        // Edge Case 3: Check health factor after borrow
        (,, uint256 availableBorrows,,,) = aavePool.getUserAccountData(address(this));
        if (amount > availableBorrows) {
            amount = (availableBorrows * 95) / 100;
            emit EdgeCaseHandled(user, "Available borrows adjusted", amount);
        }

        // Execute borrow
        aavePool.borrow(borrowToken, amount, VARIABLE_RATE_MODE, 0, address(this));

        // Verify health factor
        (,,,,, uint256 healthFactor) = aavePool.getUserAccountData(address(this));
        if (healthFactor < MIN_HEALTH_FACTOR) {
            revert HealthFactorTooLow(healthFactor, MIN_HEALTH_FACTOR);
        }

        executionStates[user].borrowedAmount += amount;

        emit LoopStepExecuted(user, 1, amount, amount, healthFactor);
    }

    /**
     * @notice Execute swap and re-supply with slippage protection
     */
    function executeSwapAndSupply(
        address _rvm_id,
        address user,
        address borrowToken,
        address collateralToken,
        uint256 amount,
        uint256 minAmountOut,
        uint256 maxSlippage
    ) external rvmIdOnly(_rvm_id) nonReentrant {
        uint256 borrowTokenBalance = IERC20(borrowToken).balanceOf(address(this));
        if (amount > borrowTokenBalance) {
            amount = borrowTokenBalance;
        }

        // Approve swap router
        IERC20(borrowToken).forceApprove(address(swapRouter), amount);

        // Execute swap with slippage protection
        uint256 amountOut = swapRouter.exactInputSingle(
            ISwapRouter.ExactInputSingleParams({
                tokenIn: borrowToken,
                tokenOut: collateralToken,
                fee: UNISWAP_FEE,
                recipient: address(this),
                deadline: block.timestamp + 300,
                amountIn: amount,
                amountOutMinimum: minAmountOut,
                sqrtPriceLimitX96: 0
            })
        );

        // Edge Case 3: Verify slippage
        if (minAmountOut > 0) {
            uint256 slippage = ((minAmountOut - amountOut) * BASIS_POINTS) / minAmountOut;
            if (amountOut < minAmountOut) {
                revert SlippageExceeded(minAmountOut, amountOut, maxSlippage);
            }
        }

        // Re-supply swapped collateral
        IERC20(collateralToken).forceApprove(address(aavePool), amountOut);
        aavePool.supply(collateralToken, amountOut, address(this), 0);

        executionStates[user].swappedAmount += amountOut;
        executionStates[user].suppliedAmount += amountOut;
        executionStates[user].loopCount++;

        (,,,,, uint256 healthFactor) = aavePool.getUserAccountData(address(this));

        emit LoopStepExecuted(user, 2, amount, amountOut, healthFactor);
    }

    /**
     * @notice Execute unwind step - repay debt and withdraw collateral
     */
    function executeUnwindStep(
        address _rvm_id,
        address user,
        address collateralToken,
        address borrowToken,
        uint256 repayAmount,
        uint256 withdrawAmount
    ) external rvmIdOnly(_rvm_id) nonReentrant {
        // Step 1: Withdraw some collateral
        if (withdrawAmount > 0) {
            aavePool.withdraw(collateralToken, withdrawAmount, address(this));
        }

        // Step 2: Swap to borrow token
        if (withdrawAmount > 0) {
            IERC20(collateralToken).forceApprove(address(swapRouter), withdrawAmount);
            
            swapRouter.exactInputSingle(
                ISwapRouter.ExactInputSingleParams({
                    tokenIn: collateralToken,
                    tokenOut: borrowToken,
                    fee: UNISWAP_FEE,
                    recipient: address(this),
                    deadline: block.timestamp + 300,
                    amountIn: withdrawAmount,
                    amountOutMinimum: 0, // Accept any amount during unwind
                    sqrtPriceLimitX96: 0
                })
            );
        }

        // Step 3: Repay debt
        uint256 borrowTokenBalance = IERC20(borrowToken).balanceOf(address(this));
        if (borrowTokenBalance > 0) {
            IERC20(borrowToken).forceApprove(address(aavePool), borrowTokenBalance);
            aavePool.repay(borrowToken, borrowTokenBalance, VARIABLE_RATE_MODE, address(this));
        }

        emit UnwindStepExecuted(user, 4, repayAmount);
    }

    /**
     * @notice Finalize position and transfer remaining assets to user
     */
    function finalizePosition(
        address _rvm_id,
        address user,
        address collateralToken
    ) external rvmIdOnly(_rvm_id) nonReentrant {
        // Withdraw all remaining collateral
        (uint256 totalCollateral,,,,, ) = aavePool.getUserAccountData(address(this));
        
        if (totalCollateral > 0) {
            aavePool.withdraw(collateralToken, type(uint256).max, user);
        }

        // Transfer any remaining tokens
        uint256 remainingBalance = IERC20(collateralToken).balanceOf(address(this));
        if (remainingBalance > 0) {
            IERC20(collateralToken).safeTransfer(user, remainingBalance);
        }

        // Reset state
        delete executionStates[user];

        emit LoopingComplete(user, totalCollateral, 0, 0);
    }

    // ============ View Functions ============

    function _getAvailableLiquidity(address token) internal view returns (uint256) {
        return IERC20(token).balanceOf(address(aavePool));
    }

    function getExecutionState(address user) external view returns (ExecutionState memory) {
        return executionStates[user];
    }

    function getCurrentHealthFactor() external view returns (uint256) {
        (,,,,, uint256 healthFactor) = aavePool.getUserAccountData(address(this));
        return healthFactor;
    }

    function getCurrentLTV() external view returns (uint256) {
        (uint256 totalCollateral, uint256 totalDebt,,,, ) = aavePool.getUserAccountData(address(this));
        if (totalCollateral == 0) return 0;
        return (totalDebt * BASIS_POINTS) / totalCollateral;
    }
}
