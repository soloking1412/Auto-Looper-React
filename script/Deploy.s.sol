// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "../src/origin/LooperVault.sol";
import "../src/destination/LoopExecutor.sol";
import "../src/reactive/AutoLooperReactive.sol";

contract DeployAll is Script {
    // Sepolia addresses
    address constant CALLBACK_PROXY = 0xc9f36411C9897e7F959D99ffca2a0Ba7ee0D7bDA;
    address constant AAVE_POOL = 0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951;
    address constant POOL_DATA_PROVIDER = 0x3e9708d80f7B3e43118013075F7e95CE3AB31F31;
    address constant SWAP_ROUTER = 0x3bFA4769FB09eefC5a80d6E87c3B9C650f7Ae48E; // Uniswap V3
    
    uint256 constant SEPOLIA_CHAIN_ID = 11155111;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("SEPOLIA_PRIVATE_KEY");
        
        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy LooperVault on Sepolia
        LooperVault vault = new LooperVault();
        console.log("LooperVault deployed at:", address(vault));

        // 2. Deploy LoopExecutor on Sepolia
        LoopExecutor executor = new LoopExecutor(
            CALLBACK_PROXY,
            AAVE_POOL,
            POOL_DATA_PROVIDER,
            SWAP_ROUTER,
            address(vault)
        );
        console.log("LoopExecutor deployed at:", address(executor));

        // 3. Set executor in vault
        vault.setLoopExecutor(address(executor));

        vm.stopBroadcast();

        // Save addresses for reactive deployment
        console.log("\n=== Save these for Reactive deployment ===");
        console.log("LOOPER_VAULT_ADDR=", address(vault));
        console.log("LOOP_EXECUTOR_ADDR=", address(executor));
    }
}

contract DeployReactive is Script {
    uint256 constant SEPOLIA_CHAIN_ID = 11155111;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("REACTIVE_PRIVATE_KEY");
        address looperVault = vm.envAddress("LOOPER_VAULT_ADDR");
        address loopExecutor = vm.envAddress("LOOP_EXECUTOR_ADDR");
        
        vm.startBroadcast(deployerPrivateKey);

        // Deploy AutoLooperReactive on Reactive Lasna
        AutoLooperReactive reactive = new AutoLooperReactive(
            SEPOLIA_CHAIN_ID,
            looperVault,
            loopExecutor
        );
        console.log("AutoLooperReactive deployed at:", address(reactive));

        vm.stopBroadcast();
    }
}
