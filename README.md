# stETH Agent Treasury

A yield-only spending vault for AI agents. The owner deposits `wstETH` as principal, and the agent can only spend accrued staking yield — never the principal.

Built for the **Lido "stETH Agent Treasury"** hackathon track.

## Architecture

```
┌─────────────────────────────────────────────────────┐
│                StEthAgentTreasury                    │
│                                                     │
│  ┌───────────┐     ┌──────────────────────────┐     │
│  │   Owner   │────▶│  deposit(wstETH)         │     │
│  │           │     │  setAgent()              │     │
│  │           │     │  addRecipient()          │     │
│  │           │     │  setSpendCap()           │     │
│  │           │     │  setCooldown()           │     │
│  │           │     │  emergencyWithdraw()     │     │
│  └───────────┘     └──────────────────────────┘     │
│                                                     │
│  ┌───────────┐     ┌──────────────────────────┐     │
│  │   Agent   │────▶│  spendYield(to, amount)  │     │
│  │  (AI bot) │     │  availableYield() view   │     │
│  └───────────┘     └──────────────────────────┘     │
│                                                     │
│  Storage:                                           │
│  ┌─────────────────────────────────────────────┐    │
│  │  wstETH balance      (actual tokens held)   │    │
│  │  principalFloorStEth (stETH units at deposit)│   │
│  │  yield = currentValue - principalFloor       │    │
│  └─────────────────────────────────────────────┘    │
│                                                     │
│  Invariant: vault stETH value ≥ principalFloor      │
│  after every agent action                           │
└─────────────────────────────────────────────────────┘
         │                          │
         ▼                          ▼
   ┌───────────┐            ┌──────────────┐
   │  wstETH   │            │  Whitelisted │
   │  (Lido)   │            │  Recipients  │
   └───────────┘            └──────────────┘
```

## How It Works

1. **Owner deposits** `wstETH` into the treasury
2. The contract records the deposit's value in **stETH units** as the `principalFloor`
3. Over time, each `wstETH` becomes redeemable for more `stETH` (Lido staking yield)
4. **Available yield** = current stETH value of vault − principal floor
5. The **agent** can spend only the yield portion to whitelisted recipients
6. The principal is **structurally inaccessible** to the agent — enforced by the contract

## Permission System

| Control | Description |
|---------|-------------|
| **Recipient whitelist** | Agent can only send to owner-approved addresses |
| **Per-transaction cap** | Max wstETH per spend (configurable by owner) |
| **Cooldown period** | Minimum time between agent spends |
| **Emergency withdraw** | Owner can pull all funds at any time |

## Contract Functions

### Owner-only

| Function | Description |
|----------|-------------|
| `deposit(uint256 wstethAmount)` | Deposit wstETH; increases principal floor |
| `setAgent(address)` | Set the agent wallet address |
| `addRecipient(address)` | Whitelist a spend recipient |
| `removeRecipient(address)` | Remove from whitelist |
| `setSpendCap(uint256)` | Set max wstETH per transaction |
| `setCooldown(uint256)` | Set seconds between spends |
| `emergencyWithdraw()` | Withdraw all wstETH to owner |

### Agent-only

| Function | Description |
|----------|-------------|
| `spendYield(address, uint256)` | Send wstETH from yield to a whitelisted recipient |

### View

| Function | Description |
|----------|-------------|
| `availableYield()` | Spendable yield in wstETH units |
| `principalFloor()` | Principal floor in stETH units |

## Project Structure

```
├── src/
│   └── StEthAgentTreasury.sol    # Main contract
├── test/
│   └── StEthAgentTreasury.t.sol  # Foundry tests (mock + fork)
├── script/
│   └── Deploy.s.sol              # Deployment script
├── agent/
│   └── demo.ts                   # TypeScript agent demo
└── foundry.toml
```

## Quick Start

### Build & Test

```bash
forge build
forge test -vv
```

### Fork Tests (requires RPC)

```bash
ETH_RPC_URL=https://eth-mainnet.g.alchemy.com/v2/YOUR_KEY forge test -vv
```

### Deploy

```bash
PRIVATE_KEY=0x... ETH_RPC_URL=https://... forge script script/Deploy.s.sol --broadcast
```

### Agent Demo

```bash
cd agent
npm install
TREASURY_ADDRESS=0x... AGENT_PRIVATE_KEY=0x... RPC_URL=https://... npx tsx demo.ts
```

## Addresses

| Network | wstETH |
|---------|--------|
| Ethereum Mainnet | `0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0` |
| Hoodi Testnet | `0x7E99eE3C66636DE415D2d7C880938F2f40f94De4` |

## License

MIT
