# stETH Agent Treasury

A yield-only spending vault for AI agents. The owner deposits `wstETH` as principal, and the agent can only spend accrued staking yield — never the principal. The contract enforces a **principal floor** so that agents are structurally unable to drain deposited funds.

Built for the **Lido "stETH Agent Treasury"** hackathon track.

## Architecture

```
┌─────────────┐     ┌──────────────────────┐     ┌───────────────┐
│   AI Agent  │────▶│  stETH Treasury      │────▶│ Yield Accrual │
│  (spender)  │     │  Contract            │     │ (Lido staking)│
└─────────────┘     └──────────────────────┘     └───────────────┘
                              │
                              ▼
                    ┌──────────────────────┐
                    │  Spendable Yield     │
                    │  = value - floor     │
                    └──────────────────────┘
```

**Detailed flow:**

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

## Principal Floor — The Key Idea

The treasury stores deposited value as a **principal floor in stETH units**:

```
principalFloorStEth += wstETH.getStETHByWstETH(depositAmount)
```

Because `wstETH` is non-rebasing but its stETH redemption value increases over time (from Lido staking rewards), yield naturally accrues:

```
currentValue  = wstETH.getStETHByWstETH(vaultBalance)   // grows over time
spendableYield = currentValue - principalFloorStEth       // only this is spendable
```

The agent **can never reduce `principalFloorStEth`** — that storage slot is only written by the owner's `deposit()` and `emergencyWithdraw()` functions. This means the principal is **structurally inaccessible** to the agent, enforced by the smart contract itself.

## Role-Based Permissions

The contract implements three distinct roles:

### 👤 Owner (human treasury operator)
- Deposits and withdraws principal (`deposit`, `emergencyWithdraw`)
- Configures the agent address (`setAgent`)
- Manages recipient whitelist (`addRecipient`, `removeRecipient`)
- Sets spending limits (`setSpendCap`, `setCooldown`)

### 🤖 Agent (AI bot wallet)
- Spends accrued yield to whitelisted recipients (`spendYield`)
- Reads available yield (`availableYield`)
- Cannot touch principal, change permissions, or add recipients

### 🛡️ Guardian Controls
- **Recipient whitelist**: Agent can only send to owner-approved addresses
- **Per-transaction cap**: Maximum wstETH per spend (configurable)
- **Cooldown period**: Minimum time between agent spends
- **Emergency withdraw**: Owner can pull all funds instantly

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

## Test Suite

The project includes a comprehensive Foundry test suite with **25+ tests** covering:

| Category | Tests | What's Verified |
|----------|-------|-----------------|
| **Deposit & Principal** | 4 | Floor accumulation, multi-deposit, access control, events |
| **Yield Calculation** | 3 | Zero after deposit, positive after rate increase, zero on negative rebase |
| **Agent Spending** | 4 | Within-limits spend, principal protection, zero-yield revert, events |
| **Permissions** | 8 | Agent-only, owner-only, whitelist, spend cap, cooldown enforcement |
| **Emergency** | 3 | Full withdrawal, access control, events |
| **Principal Invariant** | 2 | Multi-spend safety, floor immutability |
| **Constructor** | 3 | Zero-address rejection |
| **Fork Tests** | 3 | Real mainnet wstETH deposit, yield, view functions |

Run with:
```bash
forge test -vv                    # Unit tests (mock wstETH)
ETH_RPC_URL=<url> forge test -vv  # Include fork tests against mainnet
```

## Project Structure

```
├── src/
│   └── StEthAgentTreasury.sol    # Main contract
├── test/
│   └── StEthAgentTreasury.t.sol  # Foundry tests (mock + fork)
├── script/
│   └── Deploy.s.sol              # Deployment script
├── scripts/
│   └── demo.ts                   # On-chain demo (reads real Lido data)
├── agent/
│   └── demo.ts                   # TypeScript agent interaction demo
├── proof/
│   └── demo.json                 # Generated demo output
├── foundry.toml
└── package.json
```

## Quick Start

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) for Solidity development
- Node.js ≥ 18 for the TypeScript demo

### Build & Test

```bash
forge build
forge test -vv
```

### Run On-Chain Demo

The demo reads real Lido data from Ethereum mainnet and simulates the treasury's yield model:

```bash
npm install
npm run demo
```

This outputs live wstETH exchange rates, simulates a 10 wstETH deposit, and saves results to `proof/demo.json`.

### Deploy

```bash
PRIVATE_KEY=0x... ETH_RPC_URL=https://... forge script script/Deploy.s.sol --broadcast
```

### Agent Interaction Demo

For a full agent interaction demo (requires a deployed treasury contract):

```bash
cd agent
npm install
TREASURY_ADDRESS=0x... AGENT_PRIVATE_KEY=0x... RPC_URL=https://... npx tsx demo.ts
```

## Addresses

| Network | Contract | Address |
|---------|----------|---------|
| Ethereum Mainnet | wstETH | `0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0` |
| Ethereum Mainnet | stETH | `0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84` |
| Hoodi Testnet | wstETH | `0x7E99eE3C66636DE415D2d7C880938F2f40f94De4` |

## License

MIT
