# stETH Agent Treasury — Research Summary

## 1. wstETH Yield Mechanics

- **wstETH** is non-rebasing (balance doesn't change), but its value in stETH increases over time
- Conversion: `wstETH.getStETHByWstETH(amount)` returns current stETH value
- Current stETH APY: ~3-4% (varies with validator rewards)
- Key contracts (Ethereum mainnet):
  - stETH/Lido: `0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84`
  - wstETH: `0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0`
- Docs: https://docs.lido.fi/guides/steth-integration-guide

## 2. Yield-Bearing Vault Patterns

- **ERC-4626**: Standard vault interface with `totalAssets()`, `convertToAssets()`, `deposit()`, `withdraw()`
- Our design is simpler than ERC-4626 — single depositor (owner), single spender (agent)
- Key pattern: track principal in stETH units at deposit time, yield = current value - principal floor
- OpenZeppelin: `AccessControl` for role management, `ReentrancyGuard` for safety

## 3. Principal Floor Design

```solidity
// At deposit:
principalFloorStEth += IWstETH(wsteth).getStETHByWstETH(depositAmount);

// At any time:
currentValue = IWstETH(wsteth).getStETHByWstETH(IERC20(wsteth).balanceOf(address(this)));
availableYield = currentValue > principalFloorStEth ? currentValue - principalFloorStEth : 0;
```

## 4. Permission System Patterns

- **Recipient whitelist**: mapping(address => bool) for approved spend targets
- **Per-transaction cap**: max amount per single spend
- **Time window**: cooldown between spends (e.g., 1 spend per hour)
- **Total budget cap**: optional max total spend over a period

## 5. Similar Projects

- No direct competitor found for "yield-only agent spending" contracts
- Related: Yearn vaults (yield strategies), Enzyme vaults (delegated trading), Safe modules (spending policies)
- Our unique angle: structural principal protection + agent-specific spending controls

## 6. Foundry Testing Strategy

- Fork mainnet with `forge test --fork-url $ETH_RPC_URL`
- Impersonate a whale to get wstETH: `vm.prank(whale); wstETH.transfer(treasury, amount);`
- Simulate yield accrual by manipulating the stETH share rate via `vm.store()` or waiting for time to pass
- Test: deposit → verify principal floor → simulate yield → agent spends yield → verify principal untouched
