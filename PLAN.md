# stETH Agent Treasury Implementation Plan

## 0. Project Thesis

Build a treasury primitive where a human deposits `wstETH` as operating capital for an AI agent, but only the staking yield becomes spendable. The contract keeps the original principal structurally inaccessible to the agent by enforcing a permanent principal floor in `stETH` units, while allowing the agent to transfer only the value that accrued above that floor.

This directly matches the judging requirements:

- Yield-bearing asset is `wstETH`
- Principal is structurally inaccessible to the agent
- Spendable yield balance is queryable on-chain
- Spending permissions are enforced in the contract
- Demo can show a real spend from accrued yield

## 1. Smart Contract Architecture

### 1.1 Core design

Use a single vault contract, `StEthAgentTreasury`, that holds all treasury `wstETH`.

Key idea:

- The contract never tracks principal in `wstETH`
- It tracks principal in `stETH` units at deposit time
- Current vault value is continuously derived from current `wstETH -> stETH` conversion
- Spendable yield is `currentStEthValue - principalFloorStEth`

That works because `wstETH` is non-rebasing, but its value in `stETH` increases over time. Lido exposes this through `getStETHByWstETH()` and `stEthPerToken()`.

### 1.2 Why principal must be stored in `stETH` units

If principal were stored as deposited `wstETH`, the agent could spend principal accidentally because `wstETH` quantity does not increase as yield accrues. The yield only appears as a higher `stETH` redemption value per `wstETH`.

So the contract should snapshot principal as:

```solidity
principalFloorStEth += wstETH.getStETHByWstETH(depositAmountWstEth);
```

At any later moment:

```solidity
currentStEthValue = wstETH.getStETHByWstETH(wstETH.balanceOf(address(this)));
availableYieldStEth = max(0, currentStEthValue - principalFloorStEth);
```

The agent may spend only if the requested transfer, converted to `stETH` value, is less than or equal to `availableYieldStEth`.

### 1.3 Contract roles

- `owner`: the human treasury owner
- `agent`: the AI agent wallet or delegated executor

Only `owner` can:

- deposit principal
- withdraw principal
- change agent address
- configure permissions
- pause spending in an emergency

Only `agent` can:

- spend yield, subject to permission checks

### 1.4 Storage layout

Recommended state:

```solidity
IWstETH public immutable WSTETH;
address public owner;
address public agent;

uint256 public principalFloorStEth;
uint256 public maxSpendWstEthPerTx;
uint64 public spendWindowStart;
uint64 public spendWindowEnd;
bool public spendingPaused;

mapping(address => bool) public recipientWhitelist;
```

Optional but useful:

```solidity
uint256 public constant BPS_DENOMINATOR = 10_000;
uint256 public minYieldBufferStEth;
```

`minYieldBufferStEth` is a safety margin to avoid edge-case rounding causing the agent to spend the last wei of principal-equivalent value.

### 1.5 Hard invariants

The critical invariant is:

```text
wstETH.getStETHByWstETH(vaultBalance) >= principalFloorStEth
```

after every agent action.

The agent-facing spend path must revert unless that invariant still holds after the transfer.

### 1.6 Spend enforcement model

The simplest safe primitive is:

```solidity
function spendYield(address recipient, uint256 amountWstEth) external onlyAgent
```

Checks:

- `recipientWhitelist[recipient] == true`
- `block.timestamp` is within the configured window
- `amountWstEth <= maxSpendWstEthPerTx`
- not paused
- `wstETH.getStETHByWstETH(amountWstEth) <= availableYieldStEth() - minYieldBufferStEth`

If all pass, transfer `wstETH` to the recipient.

This design is intentionally narrow. Do not give the agent arbitrary `call()` power in the MVP. Narrow ERC-20 transfers make the principal protection argument much easier for judges to verify.

### 1.7 Principal withdrawal path

The owner should be able to recover principal or unwind the vault.

Recommended function:

```solidity
function withdrawPrincipal(address to, uint256 amountWstEth) external onlyOwner
```

Flow:

1. Convert `amountWstEth` to `withdrawnStEth = WSTETH.getStETHByWstETH(amountWstEth)`
2. Require `withdrawnStEth <= principalFloorStEth`
3. Reduce `principalFloorStEth -= withdrawnStEth`
4. Transfer `amountWstEth` to `to`

This preserves the meaning of the principal floor after partial withdrawals.

### 1.8 Why this is structurally safe

The agent never gets:

- `owner` permissions
- arbitrary vault withdrawal rights
- direct access to unwrap
- any function that can reduce `principalFloorStEth`

The only agent path is yield spend, and that path is bounded by a live on-chain conversion against the current `wstETH -> stETH` rate.

## 2. `wstETH` Yield Mechanics

### 2.1 Relevant Lido behavior

`stETH` rebases. `wstETH` does not rebase. Instead, each unit of `wstETH` becomes redeemable for more `stETH` over time.

Useful Lido methods:

- `getStETHByWstETH(uint256 wstETHAmount)`
- `getWstETHByStETH(uint256 stETHAmount)`
- `stEthPerToken()`
- `tokensPerStEth()`

### 2.2 Formula for accrued yield

Let:

- `B = WSTETH.balanceOf(address(this))`
- `P = principalFloorStEth`
- `V = WSTETH.getStETHByWstETH(B)`

Then:

```text
accruedYieldStEth = max(0, V - P)
```

That is the exact spendable value basis for the contract.

### 2.3 Optional derived view for UX

For frontends and the agent client, expose:

```solidity
function currentVaultValueStEth() public view returns (uint256)
function availableYieldStEth() public view returns (uint256)
function canSpend(address recipient, uint256 amountWstEth) public view returns (bool)
```

Avoid exposing a strong guarantee like `availableYieldWstEth()` unless it is implemented conservatively. Because of integer rounding in conversion helpers, the safest spend check remains:

```solidity
WSTETH.getStETHByWstETH(amountWstEth) <= availableYieldStEth()
```

### 2.4 Edge cases

- Fresh deposit: yield may be zero immediately after deposit
- Negative rebase or slashing event: `currentVaultValueStEth` can fall below `principalFloorStEth`; agent spend should become zero automatically
- Rounding dust: keep a small `minYieldBufferStEth`
- Additional owner deposits: each deposit increases `principalFloorStEth` by the then-current `stETH` value of the deposited `wstETH`

## 3. Permission System Design

Implement three configurable permission dimensions in the contract.

### 3.1 Recipient whitelist

Use:

```solidity
mapping(address => bool) public recipientWhitelist;
```

Owner functions:

```solidity
function setRecipientAllowed(address recipient, bool allowed) external onlyOwner
```

Purpose:

- Restricts who can receive yield
- Makes the demo easy to explain
- Lets judges verify that agent permissions are not only social, but enforced by code

### 3.2 Per-transaction cap

Use:

```solidity
uint256 public maxSpendWstEthPerTx;
```

Owner function:

```solidity
function setMaxSpendWstEthPerTx(uint256 newCap) external onlyOwner
```

Purpose:

- Limits blast radius if agent logic is wrong
- Easy for judges to inspect

### 3.3 Time window

Use:

```solidity
uint64 public spendWindowStart;
uint64 public spendWindowEnd;
```

Owner function:

```solidity
function setSpendWindow(uint64 start, uint64 end) external onlyOwner
```

Enforcement:

```solidity
require(block.timestamp >= spendWindowStart && block.timestamp <= spendWindowEnd);
```

Purpose:

- Prevents spending outside approved operating hours
- Gives a clean demo of policy-based treasury control

### 3.4 Emergency pause

Use:

```solidity
function setSpendingPaused(bool paused) external onlyOwner
```

Purpose:

- Practical safeguard for a live demo
- Not required by judges, but high value and low complexity

## 4. Contract Interfaces and Functions

### 4.1 Minimal external interface

```solidity
interface IStEthAgentTreasury {
    function deposit(uint256 amountWstEth) external;
    function withdrawPrincipal(address to, uint256 amountWstEth) external;
    function spendYield(address recipient, uint256 amountWstEth) external;

    function currentVaultValueStEth() external view returns (uint256);
    function availableYieldStEth() external view returns (uint256);
    function canSpend(address recipient, uint256 amountWstEth) external view returns (bool);

    function setAgent(address newAgent) external;
    function setRecipientAllowed(address recipient, bool allowed) external;
    function setMaxSpendWstEthPerTx(uint256 newCap) external;
    function setSpendWindow(uint64 start, uint64 end) external;
    function setSpendingPaused(bool paused) external;
}
```

### 4.2 Recommended events

```solidity
event Deposited(address indexed caller, uint256 amountWstEth, uint256 principalAddedStEth);
event PrincipalWithdrawn(address indexed to, uint256 amountWstEth, uint256 principalReducedStEth);
event YieldSpent(address indexed recipient, uint256 amountWstEth, uint256 spentValueStEth);
event AgentUpdated(address indexed oldAgent, address indexed newAgent);
event RecipientAllowed(address indexed recipient, bool allowed);
event MaxSpendUpdated(uint256 oldCap, uint256 newCap);
event SpendWindowUpdated(uint64 start, uint64 end);
event SpendingPaused(bool paused);
```

### 4.3 Recommended custom errors

```solidity
error NotOwner();
error NotAgent();
error RecipientNotAllowed();
error SpendingPausedError();
error OutsideSpendWindow();
error SpendAbovePerTxCap();
error InsufficientYield();
error InvalidAddress();
error InvalidWindow();
error PrincipalUnderflow();
```

### 4.4 Optional extension after MVP

If time remains, add a second contract:

- `TreasurySpender` or `InvoiceMerchant`

This receiver contract can accept `wstETH` payments and emit invoice-specific events. That gives the demo a concrete service purchase flow without broadening treasury permissions.

## 5. Agent Integration

### 5.1 Client responsibilities

Build a TypeScript client that:

- reads treasury state
- computes whether yield is currently spendable
- checks permissions before proposing a payment
- submits the `spendYield()` transaction from the agent wallet

### 5.2 Suggested stack

- `viem` for chain reads and writes
- `dotenv` for keys and config
- optional Lido SDK for utility reads, but direct contract reads are enough for the MVP

### 5.3 Read flow

The client should query:

- `availableYieldStEth()`
- `maxSpendWstEthPerTx()`
- `spendWindowStart()`
- `spendWindowEnd()`
- `recipientWhitelist(recipient)`
- `WSTETH.getStETHByWstETH(amountCandidate)`

Decision logic:

1. Decide desired payment recipient
2. Decide requested `amountWstEth`
3. Verify whitelist and time window
4. Convert payment amount to `stETH` value
5. Submit only if value is within `availableYieldStEth`

### 5.4 Write flow

Agent execution path:

```text
read treasury -> confirm permissions -> simulate spendYield -> submit spendYield
```

The client should treat the contract as the source of truth. It should not rely on off-chain accounting for yield.

### 5.5 Example TypeScript modules

- `src/config.ts`
- `src/abi/stEthAgentTreasury.ts`
- `src/clients/publicClient.ts`
- `src/clients/walletClient.ts`
- `src/actions/readTreasuryState.ts`
- `src/actions/spendYield.ts`
- `src/demo/payInvoice.ts`

## 6. Demo Scenario

## 6.1 Best demo for judging

Use a real `wstETH` payment to a live merchant-style contract on-chain.

Recommended demo:

- Deploy `InvoiceMerchant` on the chosen network
- Owner whitelists `InvoiceMerchant` in the treasury
- Owner deposits `wstETH`
- Wait until there is positive spendable yield
- Agent checks `availableYieldStEth()`
- Agent pays `InvoiceMerchant` from yield using `spendYield()`
- `InvoiceMerchant` marks an invoice as paid and emits `InvoicePaid`

Why this works:

- No mocked asset
- No mocked yield
- The payment itself is on-chain and verifiable
- The permission system is visible: only the whitelisted merchant can receive funds

### 6.2 What the agent is paying for

Keep the story concrete:

- “AI research credits”
- “automation upkeep”
- “API access”
- “operator invoice”

The contract can represent a real service agreement for the hackathon demo. The important part is that the spend is real and happens from accrued yield, not from principal.

### 6.3 Stretch demo

If the team wants a stronger product story, add a swap step after the MVP:

- treasury releases yield in `wstETH`
- agent sends it to a whitelisted execution contract
- execution contract swaps via a real router into `USDC`
- `USDC` is used to pay an x402 or other service flow

That is stronger, but it is not the shortest path to a reliable demo.

## 7. Deployment Strategy

### 7.1 Network choice

Recommendation:

- Build and test on `Hoodi`
- If time allows, deploy final demo on `Ethereum mainnet`

Reasoning:

- As of `2026-03-18`, Lido docs mark `Holešky` as fully deprecated and direct builders to `Hoodi`
- `Hoodi` is the active Lido testnet
- Mainnet is the strongest submission because the asset and yield are economically real

### 7.2 Suggested approach

Phase 1:

- deploy everything on `Hoodi`
- use Hoodi `wstETH`
- prove end-to-end functionality cheaply

Phase 2:

- redeploy unchanged contracts on Ethereum mainnet
- fund with a small amount of real mainnet `wstETH`
- demonstrate a small real payment from real accrued yield

### 7.3 Useful canonical addresses

Verified from current Lido docs on `2026-03-18`:

- Ethereum mainnet `wstETH`: `0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0`
- Ethereum mainnet `stETH`: `0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84`
- Hoodi `wstETH`: `0x7E99eE3C66636DE415D2d7C880938F2f40f94De4`
- Hoodi `stETH`: `0x3508A952176b3c15387C97BE809eaffB1982176a`

Historical but deprecated:

- Holešky `wstETH`: `0x8d09a4502Cc8Cf1547aD300E066060D043f6982D`
- Holešky page now states the deployment is fully deprecated

## 8. File Structure

Keep the repo compact.

```text
steth-agent-treasury/
  foundry.toml
  remappings.txt
  .env.example
  script/
    DeployTreasury.s.sol
    ConfigureTreasury.s.sol
  src/
    interfaces/
      IWstETH.sol
      IStEthAgentTreasury.sol
    treasury/
      StEthAgentTreasury.sol
    demo/
      InvoiceMerchant.sol
  test/
    treasury/
      StEthAgentTreasury.t.sol
    demo/
      InvoiceMerchant.t.sol
  ts/
    package.json
    tsconfig.json
    src/
      abi/
        stEthAgentTreasury.ts
      config.ts
      clients/
        publicClient.ts
        walletClient.ts
      actions/
        readTreasuryState.ts
        spendYield.ts
      demo/
        payInvoice.ts
```

## 9. Build Order

### Phase 1: Solidity core

1. Define `IWstETH`
2. Implement `StEthAgentTreasury`
3. Add events, custom errors, permission setters
4. Add owner principal withdrawal

### Phase 2: Demo receiver

5. Implement `InvoiceMerchant`
6. Add owner setup script for whitelist, cap, and window

### Phase 3: Tests

7. Write Foundry tests for principal protection and yield spending
8. Add invariants and failure-path tests

### Phase 4: Client

9. Build TypeScript read client
10. Build `spendYield()` action
11. Build scripted demo flow

### Phase 5: Deployment

12. Deploy on Hoodi
13. Run live end-to-end demo
14. If budget permits, deploy on mainnet and repeat with a smaller real payment

## 10. Testing Approach

Use Foundry for all contract tests.

### 10.1 Unit tests for treasury accounting

Test cases:

- deposit increases `principalFloorStEth`
- immediate post-deposit available yield is zero or near-zero
- if the exchange rate increases, available yield becomes positive
- `spendYield()` reduces vault balance but does not break principal invariant
- attempting to spend more than accrued yield reverts

### 10.2 Permission tests

Test cases:

- non-agent cannot call `spendYield()`
- non-owner cannot configure permissions
- non-whitelisted recipient reverts
- amount above per-tx cap reverts
- spend outside time window reverts
- paused spending reverts

### 10.3 Principal safety tests

Most important proofs for judges:

- agent cannot reduce `principalFloorStEth`
- agent cannot call any owner-only withdrawal path
- after any successful `spendYield()`, `currentVaultValueStEth() >= principalFloorStEth`
- owner withdrawal reduces principal floor correctly

### 10.4 Mocking strategy inside tests

Use a dedicated test-only fake `IWstETH` implementation in Foundry tests to control the conversion rate deterministically. This is acceptable for unit tests because the judging “no mocks” requirement applies to the live demo and deployed system, not to local test isolation.

For live staging:

- run scripts against real Hoodi `wstETH`
- do not use mock token deployments in the demo environment

### 10.5 Fork tests

Add at least one fork test:

- mainnet fork using canonical `wstETH`
- verify view calculations against the real contract interface

This is valuable because the entire design depends on Lido conversion behavior.

## 11. Demo Script Walkthrough

Recommended live demo sequence:

1. Show treasury config: owner, agent, whitelist, cap, time window
2. Show deposited `wstETH`
3. Show `principalFloorStEth`
4. Show `currentVaultValueStEth`
5. Show `availableYieldStEth > 0`
6. Agent calls `spendYield(merchant, amount)`
7. Show merchant invoice marked paid
8. Show post-spend invariant still holds

The key slide for judges is:

```text
before spend: current value > principal floor
after spend: current value still >= principal floor
```

## 12. Recommended MVP Scope

Ship this first:

- one treasury contract
- one whitelisted merchant contract
- recipient whitelist
- per-tx cap
- time window
- Hoodi deployment
- TypeScript agent script that spends only after reading real available yield

Do not expand to arbitrary call execution, swaps, or multi-agent support until this path is working.

## 13. Primary Sources

- Lido tokens integration guide: https://docs.lido.fi/guides/lido-tokens-integration-guide/
- `wstETH` contract docs: https://docs.lido.fi/contracts/wsteth/
- Lido deployed contracts: https://docs.lido.fi/deployed-contracts/
- Hoodi deployed contracts: https://docs.lido.fi/deployed-contracts/hoodi/
- Holešky deployed contracts: https://docs.lido.fi/deployed-contracts/holesky/
- Lido Ethereum SDK repository: https://github.com/lidofinance/lido-ethereum-sdk

## 14. Final Recommendation

For the hackathon, the cleanest high-scoring design is:

- store principal as an `stETH` floor
- keep custody entirely in `wstETH`
- let the agent only transfer whitelisted `wstETH` amounts whose current `stETH` value is within accrued yield
- demo the agent paying a real on-chain merchant contract from real accrued yield

That gives you the strongest combination of correctness, explainability, and demo reliability.
