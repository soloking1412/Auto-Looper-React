// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../abstract/AbstractReactive.sol";

/**
 * @title AutoLooperReactive
 * @notice Reactive Smart Contract that orchestrates the auto-looping strategy
 * @dev Monitors events from LooperVault and emits callbacks to LoopExecutor
 */
contract AutoLooperReactive is AbstractReactive {

    // ============ Events ============

    event PositionInitialized(address indexed user, uint256 targetLTV, uint256 maxSlippage);
    event LoopTriggered(address indexed user, uint256 loopNumber, uint256 currentLTV);
    event UnwindTriggered(address indexed user);
    event PositionCompleted(address indexed user, uint256 finalLTV);

    // ============ Constants ============

    uint64 public constant CALLBACK_GAS_LIMIT = 1000000;
    uint256 public constant MAX_LOOPS = 10;
    uint256 public constant BASIS_POINTS = 10000;

    // Event signatures (topic_0)
    uint256 public constant OPT_IN_TOPIC = 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef; // Replace with actual
    uint256 public constant UNWIND_TOPIC = 0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890;  // Replace with actual
    uint256 public constant LOOP_STEP_TOPIC = 0xfedcba0987654321fedcba0987654321fedcba0987654321fedcba0987654321; // Replace with actual

    // ============ State ============

    struct UserLoopState {
        address collateralToken;
        address borrowToken;
        uint256 initialAmount;
        uint256 targetLTV;
        uint256 maxSlippage;
        uint256 currentLoopCount;
        uint256 currentLTV;
        bool isActive;
        bool isUnwinding;
    }

    mapping(address => UserLoopState) public userStates;
    
    uint256 public originChainId;
    address public looperVault;
    address public loopExecutor;

    // ============ Constructor ============

    constructor(
        uint256 _originChainId,
        address _looperVault,
        address _loopExecutor
    ) {
        originChainId = _originChainId;
        looperVault = _looperVault;
        loopExecutor = _loopExecutor;

        // Subscribe to OptInForLooping event
        if (!vm) {
            service.subscribe(
                _originChainId,
                _looperVault,
                OPT_IN_TOPIC,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );

            // Subscribe to UnwindRequested event
            service.subscribe(
                _originChainId,
                _looperVault,
                UNWIND_TOPIC,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );

            // Subscribe to LoopStepCompleted event
            service.subscribe(
                _originChainId,
                _loopExecutor,
                LOOP_STEP_TOPIC,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );
        }
    }

    // ============ React Function ============

    function react(LogRecord calldata log) external vmOnly {
        if (log.topic_0 == OPT_IN_TOPIC) {
            _handleOptIn(log);
        } else if (log.topic_0 == UNWIND_TOPIC) {
            _handleUnwind(log);
        } else if (log.topic_0 == LOOP_STEP_TOPIC) {
            _handleLoopStepComplete(log);
        }
    }

    // ============ Internal Handlers ============

    function _handleOptIn(LogRecord calldata log) internal {
        // Decode event data
        // OptInForLooping(user, collateralToken, borrowToken, amount, targetLTV, maxSlippage)
        address user = address(uint160(log.topic_1));
        address collateralToken = address(uint160(log.topic_2));
        address borrowToken = address(uint160(log.topic_3));
        
        (uint256 amount, uint256 targetLTV, uint256 maxSlippage) = abi.decode(
            log.data, 
            (uint256, uint256, uint256)
        );

        // Initialize user state
        userStates[user] = UserLoopState({
            collateralToken: collateralToken,
            borrowToken: borrowToken,
            initialAmount: amount,
            targetLTV: targetLTV,
            maxSlippage: maxSlippage,
            currentLoopCount: 0,
            currentLTV: 0,
            isActive: true,
            isUnwinding: false
        });

        emit PositionInitialized(user, targetLTV, maxSlippage);

        // Trigger initial supply
        _emitSupplyCallback(user, collateralToken, amount);
    }

    function _handleLoopStepComplete(LogRecord calldata log) internal {
        address user = address(uint160(log.topic_1));
        uint8 stepType = uint8(log.topic_2);
        
        (uint256 amount, uint256 currentLTV) = abi.decode(log.data, (uint256, uint256));

        UserLoopState storage state = userStates[user];
        state.currentLTV = currentLTV;

        if (state.isUnwinding) {
            _continueUnwind(user);
            return;
        }

        // Check if we've reached target LTV or max loops
        if (currentLTV >= state.targetLTV || state.currentLoopCount >= MAX_LOOPS) {
            state.isActive = false;
            emit PositionCompleted(user, currentLTV);
            return;
        }

        // Continue looping based on step type
        if (stepType == 0) { // Supply completed
            // Trigger borrow
            uint256 borrowAmount = _calculateBorrowAmount(state);
            _emitBorrowCallback(user, state.borrowToken, borrowAmount, state.maxSlippage);
        } else if (stepType == 1) { // Borrow completed
            // Trigger swap and re-supply
            uint256 swapAmount = _calculateSwapAmount(state);
            uint256 minOut = _calculateMinOutput(swapAmount, state.maxSlippage);
            _emitSwapAndSupplyCallback(
                user, 
                state.borrowToken, 
                state.collateralToken, 
                swapAmount, 
                minOut,
                state.maxSlippage
            );
        } else if (stepType == 2) { // Swap completed
            state.currentLoopCount++;
            emit LoopTriggered(user, state.currentLoopCount, currentLTV);
            
            // Check if we need more loops
            if (currentLTV < state.targetLTV && state.currentLoopCount < MAX_LOOPS) {
                // Continue with next borrow
                uint256 borrowAmount = _calculateBorrowAmount(state);
                _emitBorrowCallback(user, state.borrowToken, borrowAmount, state.maxSlippage);
            } else {
                state.isActive = false;
                emit PositionCompleted(user, currentLTV);
            }
        }
    }

    function _handleUnwind(LogRecord calldata log) internal {
        address user = address(uint160(log.topic_1));
        
        UserLoopState storage state = userStates[user];
        state.isUnwinding = true;

        emit UnwindTriggered(user);
        _continueUnwind(user);
    }

    function _continueUnwind(address user) internal {
        UserLoopState storage state = userStates[user];

        if (state.currentLTV == 0 || state.currentLoopCount == 0) {
            // Finalize position
            _emitFinalizeCallback(user, state.collateralToken);
            state.isActive = false;
            state.isUnwinding = false;
            return;
        }

        // Calculate unwind amounts
        uint256 repayAmount = _calculateRepayAmount(state);
        uint256 withdrawAmount = _calculateWithdrawAmount(state);

        _emitUnwindCallback(
            user,
            state.collateralToken,
            state.borrowToken,
            repayAmount,
            withdrawAmount
        );

        state.currentLoopCount--;
    }

    // ============ Callback Emitters ============

    function _emitSupplyCallback(
        address user,
        address collateralToken,
        uint256 amount
    ) internal {
        bytes memory payload = abi.encodeWithSignature(
            "executeSupply(address,address,address,uint256)",
            address(0), // Will be replaced with RVM ID
            user,
            collateralToken,
            amount
        );
        emit Callback(originChainId, loopExecutor, CALLBACK_GAS_LIMIT, payload);
    }

    function _emitBorrowCallback(
        address user,
        address borrowToken,
        uint256 amount,
        uint256 maxSlippage
    ) internal {
        bytes memory payload = abi.encodeWithSignature(
            "executeBorrow(address,address,address,uint256,uint256)",
            address(0),
            user,
            borrowToken,
            amount,
            maxSlippage
        );
        emit Callback(originChainId, loopExecutor, CALLBACK_GAS_LIMIT, payload);
    }

    function _emitSwapAndSupplyCallback(
        address user,
        address borrowToken,
        address collateralToken,
        uint256 amount,
        uint256 minAmountOut,
        uint256 maxSlippage
    ) internal {
        bytes memory payload = abi.encodeWithSignature(
            "executeSwapAndSupply(address,address,address,address,uint256,uint256,uint256)",
            address(0),
            user,
            borrowToken,
            collateralToken,
            amount,
            minAmountOut,
            maxSlippage
        );
        emit Callback(originChainId, loopExecutor, CALLBACK_GAS_LIMIT, payload);
    }

    function _emitUnwindCallback(
        address user,
        address collateralToken,
        address borrowToken,
        uint256 repayAmount,
        uint256 withdrawAmount
    ) internal {
        bytes memory payload = abi.encodeWithSignature(
            "executeUnwindStep(address,address,address,address,uint256,uint256)",
            address(0),
            user,
            collateralToken,
            borrowToken,
            repayAmount,
            withdrawAmount
        );
        emit Callback(originChainId, loopExecutor, CALLBACK_GAS_LIMIT, payload);
    }

    function _emitFinalizeCallback(address user, address collateralToken) internal {
        bytes memory payload = abi.encodeWithSignature(
            "finalizePosition(address,address,address)",
            address(0),
            user,
            collateralToken
        );
        emit Callback(originChainId, loopExecutor, CALLBACK_GAS_LIMIT, payload);
    }

    // ============ Calculation Functions ============

    function _calculateBorrowAmount(UserLoopState memory state) internal pure returns (uint256) {
        // Calculate how much to borrow based on target LTV
        // This is simplified - in production, query actual collateral value
        uint256 targetBorrow = (state.initialAmount * state.targetLTV) / BASIS_POINTS;
        uint256 currentBorrow = (state.initialAmount * state.currentLTV) / BASIS_POINTS;
        
        uint256 remaining = targetBorrow > currentBorrow ? targetBorrow - currentBorrow : 0;
        
        // Borrow in smaller chunks to avoid hitting limits
        return remaining / (MAX_LOOPS - state.currentLoopCount + 1);
    }

    function _calculateSwapAmount(UserLoopState memory state) internal pure returns (uint256) {
        // Swap all borrowed amount
        return (state.initialAmount * state.targetLTV) / (BASIS_POINTS * (MAX_LOOPS - state.currentLoopCount + 1));
    }

    function _calculateMinOutput(uint256 amount, uint256 maxSlippage) internal pure returns (uint256) {
        return (amount * (BASIS_POINTS - maxSlippage)) / BASIS_POINTS;
    }

    function _calculateRepayAmount(UserLoopState memory state) internal pure returns (uint256) {
        return state.initialAmount / (state.currentLoopCount + 1);
    }

    function _calculateWithdrawAmount(UserLoopState memory state) internal pure returns (uint256) {
        return state.initialAmount / (state.currentLoopCount + 1);
    }

    // ============ View Functions ============

    function getUserState(address user) external view returns (UserLoopState memory) {
        return userStates[user];
    }
}
