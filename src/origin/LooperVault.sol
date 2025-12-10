// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/token/ERC20/IERC20.sol";
import "@openzeppelin/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/utils/ReentrancyGuard.sol";

/**
 * @title LooperVault
 * @notice Origin contract where users deposit and opt-in for automated looping
 * @dev Emits events that the Reactive Smart Contract monitors
 */
contract LooperVault is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============ Events ============
    
    /// @notice Emitted when user opts in for looping strategy
    event OptInForLooping(
        address indexed user,
        address indexed collateralToken,
        address indexed borrowToken,
        uint256 amount,
        uint256 targetLTV,      // Target LTV in basis points (e.g., 7500 = 75%)
        uint256 maxSlippage     // Max slippage in basis points (e.g., 100 = 1%)
    );

    /// @notice Emitted when user requests to unwind their position
    event UnwindRequested(
        address indexed user,
        address indexed collateralToken,
        address indexed borrowToken
    );

    /// @notice Emitted when a loop step is completed (for tracking)
    event LoopStepCompleted(
        address indexed user,
        uint8 stepType,         // 0=supply, 1=borrow, 2=swap, 3=complete
        uint256 amount,
        uint256 currentLTV
    );

    /// @notice Emitted for emergency withdrawals
    event EmergencyWithdraw(
        address indexed user,
        address indexed token,
        uint256 amount
    );

    // ============ State ============

    struct UserPosition {
        address collateralToken;
        address borrowToken;
        uint256 depositedAmount;
        uint256 targetLTV;
        uint256 maxSlippage;
        uint256 currentLoopCount;
        bool isActive;
        bool isUnwinding;
    }

    mapping(address => UserPosition) public userPositions;
    
    address public owner;
    address public loopExecutor;
    
    uint256 public constant MAX_LTV = 8000;           // 80% max
    uint256 public constant MIN_LTV = 1000;           // 10% min
    uint256 public constant MAX_SLIPPAGE = 500;       // 5% max
    uint256 public constant BASIS_POINTS = 10000;

    // ============ Modifiers ============

    modifier onlyOwner() {
        require(msg.sender == owner, "Only owner");
        _;
    }

    modifier onlyExecutor() {
        require(msg.sender == loopExecutor, "Only executor");
        _;
    }

    // ============ Constructor ============

    constructor() {
        owner = msg.sender;
    }

    // ============ User Functions ============

    /**
     * @notice Deposit collateral and opt-in for automated looping
     * @param collateralToken Token to use as collateral (e.g., WETH)
     * @param borrowToken Token to borrow (e.g., USDC)
     * @param amount Amount of collateral to deposit
     * @param targetLTV Target LTV in basis points
     * @param maxSlippage Maximum slippage tolerance in basis points
     */
    function depositAndOptIn(
        address collateralToken,
        address borrowToken,
        uint256 amount,
        uint256 targetLTV,
        uint256 maxSlippage
    ) external nonReentrant {
        require(amount > 0, "Amount must be > 0");
        require(targetLTV >= MIN_LTV && targetLTV <= MAX_LTV, "Invalid target LTV");
        require(maxSlippage <= MAX_SLIPPAGE, "Slippage too high");
        require(!userPositions[msg.sender].isActive, "Position already active");
        require(collateralToken != borrowToken, "Tokens must differ");

        // Transfer collateral from user
        IERC20(collateralToken).safeTransferFrom(msg.sender, address(this), amount);

        // Store position
        userPositions[msg.sender] = UserPosition({
            collateralToken: collateralToken,
            borrowToken: borrowToken,
            depositedAmount: amount,
            targetLTV: targetLTV,
            maxSlippage: maxSlippage,
            currentLoopCount: 0,
            isActive: true,
            isUnwinding: false
        });

        // Emit event for Reactive Network to pick up
        emit OptInForLooping(
            msg.sender,
            collateralToken,
            borrowToken,
            amount,
            targetLTV,
            maxSlippage
        );
    }

    /**
     * @notice Request to unwind (deleverage) position
     */
    function requestUnwind() external nonReentrant {
        UserPosition storage position = userPositions[msg.sender];
        require(position.isActive, "No active position");
        require(!position.isUnwinding, "Already unwinding");

        position.isUnwinding = true;

        emit UnwindRequested(
            msg.sender,
            position.collateralToken,
            position.borrowToken
        );
    }

    /**
     * @notice Called by executor to report loop step completion
     */
    function reportLoopStep(
        address user,
        uint8 stepType,
        uint256 amount,
        uint256 currentLTV
    ) external onlyExecutor {
        UserPosition storage position = userPositions[user];
        
        if (stepType == 3) { // Complete
            position.currentLoopCount++;
        }

        emit LoopStepCompleted(user, stepType, amount, currentLTV);
    }

    /**
     * @notice Mark position as complete (called by executor)
     */
    function markPositionComplete(address user) external onlyExecutor {
        userPositions[user].isActive = false;
        userPositions[user].isUnwinding = false;
    }

    // ============ Admin Functions ============

    function setLoopExecutor(address _executor) external onlyOwner {
        loopExecutor = _executor;
    }

    /**
     * @notice Emergency withdraw stuck funds
     */
    function emergencyWithdraw(address token, uint256 amount) external onlyOwner {
        IERC20(token).safeTransfer(owner, amount);
        emit EmergencyWithdraw(msg.sender, token, amount);
    }

    // ============ View Functions ============

    function getUserPosition(address user) external view returns (UserPosition memory) {
        return userPositions[user];
    }
}
