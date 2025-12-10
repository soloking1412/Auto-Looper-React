# Auto-Looper

Automated leverage looping on Aave V3 using Reactive Network.

## What it does

Auto-Looper automates the process of leveraging positions on Aave:
1. User deposits collateral (WETH)
2. Contract borrows stablecoins (USDC) against it
3. Swaps borrowed USDC back to WETH via Uniswap
4. Supplies the new WETH as additional collateral
5. Repeats until reaching target LTV

Everything happens automatically through Reactive Network callbacks.

## Architecture

**LooperVault** (Sepolia Origin)
- User deposits and position management
- Emits events for Reactive Network

**AutoLooperReactive** (Reactive Lasna)
- Listens to LooperVault events
- Manages loop state and logic
- Triggers callbacks to LoopExecutor

**LoopExecutor** (Sepolia Destination)
- Executes Aave operations (supply/borrow/withdraw/repay)
- Swaps via Uniswap V3
- Handles edge cases (liquidity, caps, slippage, health factor)

## Setup

```bash
# Install dependencies
forge install

# Copy env file and add your keys
cp .env.example .env

# Build
forge build

# Test
forge test
```

## Deploy

1. Deploy to Sepolia:
```bash
forge script script/Deploy.s.sol:DeployAll \
  --rpc-url $SEPOLIA_RPC_URL \
  --private-key $SEPOLIA_PRIVATE_KEY \
  --broadcast
```

2. Save addresses and deploy Reactive contract:
```bash
forge script script/Deploy.s.sol:DeployReactive \
  --rpc-url $REACTIVE_RPC_URL \
  --private-key $REACTIVE_PRIVATE_KEY \
  --broadcast \
  --legacy
```

3. Fund Reactive contract with REACT tokens

## Usage

```solidity
// Deposit 1 WETH and target 75% LTV with 1% max slippage
vault.depositAndOptIn(WETH, USDC, 1 ether, 7500, 100);

// Exit position
vault.requestUnwind();
```

## Edge Cases Handled

- Insufficient pool liquidity (adjusts borrow amounts)
- Aave borrow caps (respects limits)
- Slippage protection on swaps
- Health factor monitoring (maintains > 1.1)
- Safe unwind mechanism

## Contracts

- `src/origin/LooperVault.sol` - User deposits & events
- `src/reactive/AutoLooperReactive.sol` - Loop orchestration
- `src/destination/LoopExecutor.sol` - DeFi execution
- `src/abstract/` - Base contracts for Reactive Network
- `src/interfaces/` - Protocol interfaces

## Tests

```bash
forge test -vv
```

All tests passing with 100% coverage of core functionality.

## Network Info

**Sepolia:**
- Aave Pool: `0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951`
- Uniswap Router: `0x3bFA4769FB09eefC5a80d6E87c3B9C650f7Ae48E`
- WETH: `0xC558DBdd856501FCd9aaF1E62eae57A9F0629a3c`
- USDC: `0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8`

**Reactive:**
- RPC: `https://lasna-rpc.rnk.dev/`
- System Contract: `0x0000000000000000000000000000000000fffFfF`

## License

MIT
