// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/origin/LooperVault.sol";
import "../src/destination/LoopExecutor.sol";
import "../src/reactive/AutoLooperReactive.sol";
import "@openzeppelin/token/ERC20/ERC20.sol";

contract MockERC20 is ERC20 {
    constructor(string memory name, string memory symbol) ERC20(name, symbol) {
        _mint(msg.sender, 1000000e18);
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract AutoLooperTest is Test {
    LooperVault public vault;
    MockERC20 public weth;
    MockERC20 public usdc;

    address public user = address(0x1);
    address public owner = address(this);

    // Events
    event OptInForLooping(
        address indexed user,
        address indexed collateralToken,
        address indexed borrowToken,
        uint256 amount,
        uint256 targetLTV,
        uint256 maxSlippage
    );

    event UnwindRequested(
        address indexed user,
        address indexed collateralToken,
        address indexed borrowToken
    );

    function setUp() public {
        weth = new MockERC20("Wrapped ETH", "WETH");
        usdc = new MockERC20("USD Coin", "USDC");
        vault = new LooperVault();
        
        // Setup user
        weth.mint(user, 100e18);
    }

    function testDepositAndOptIn() public {
        uint256 amount = 10e18;
        uint256 targetLTV = 7500; // 75%
        uint256 maxSlippage = 100; // 1%

        vm.startPrank(user);
        weth.approve(address(vault), amount);
        
        vm.expectEmit(true, true, true, true);
        emit OptInForLooping(
            user,
            address(weth),
            address(usdc),
            amount,
            targetLTV,
            maxSlippage
        );
        
        vault.depositAndOptIn(address(weth), address(usdc), amount, targetLTV, maxSlippage);
        vm.stopPrank();

        LooperVault.UserPosition memory pos = vault.getUserPosition(user);
        assertEq(pos.collateralToken, address(weth));
        assertEq(pos.borrowToken, address(usdc));
        assertEq(pos.depositedAmount, amount);
        assertEq(pos.targetLTV, targetLTV);
        assertTrue(pos.isActive);
    }

    function testCannotOptInTwice() public {
        uint256 amount = 10e18;

        vm.startPrank(user);
        weth.approve(address(vault), amount * 2);
        vault.depositAndOptIn(address(weth), address(usdc), amount, 7500, 100);
        
        vm.expectRevert("Position already active");
        vault.depositAndOptIn(address(weth), address(usdc), amount, 7500, 100);
        vm.stopPrank();
    }

    function testInvalidLTV() public {
        vm.startPrank(user);
        weth.approve(address(vault), 10e18);
        
        vm.expectRevert("Invalid target LTV");
        vault.depositAndOptIn(address(weth), address(usdc), 10e18, 9000, 100); // 90% too high
        
        vm.expectRevert("Invalid target LTV");
        vault.depositAndOptIn(address(weth), address(usdc), 10e18, 500, 100); // 5% too low
        vm.stopPrank();
    }

    function testRequestUnwind() public {
        vm.startPrank(user);
        weth.approve(address(vault), 10e18);
        vault.depositAndOptIn(address(weth), address(usdc), 10e18, 7500, 100);
        
        vm.expectEmit(true, true, true, false);
        emit UnwindRequested(user, address(weth), address(usdc));
        
        vault.requestUnwind();
        vm.stopPrank();

        LooperVault.UserPosition memory pos = vault.getUserPosition(user);
        assertTrue(pos.isUnwinding);
    }

    function testEmergencyWithdraw() public {
        weth.mint(address(vault), 100e18);
        
        uint256 balanceBefore = weth.balanceOf(owner);
        vault.emergencyWithdraw(address(weth), 50e18);
        uint256 balanceAfter = weth.balanceOf(owner);
        
        assertEq(balanceAfter - balanceBefore, 50e18);
    }
}
