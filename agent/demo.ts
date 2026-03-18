/**
 * stETH Agent Treasury — Agent Demo
 *
 * Demonstrates the full flow:
 *   1. Owner deposits wstETH into the treasury
 *   2. Query available yield
 *   3. Agent spends yield to a whitelisted recipient
 *
 * Usage:
 *   TREASURY_ADDRESS=0x... \
 *   AGENT_PRIVATE_KEY=0x... \
 *   RPC_URL=https://... \
 *   npx tsx demo.ts
 */

import {
  createPublicClient,
  createWalletClient,
  http,
  parseAbi,
  formatEther,
  type Address,
  type Hex,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { mainnet } from "viem/chains";

// --- Config ---

const RPC_URL = process.env.RPC_URL ?? "http://localhost:8545";
const TREASURY_ADDRESS = process.env.TREASURY_ADDRESS as Address;
const AGENT_PRIVATE_KEY = process.env.AGENT_PRIVATE_KEY as Hex;
const RECIPIENT = (process.env.RECIPIENT ?? "0x0000000000000000000000000000000000000000") as Address;

if (!TREASURY_ADDRESS) {
  console.error("Set TREASURY_ADDRESS env var");
  process.exit(1);
}
if (!AGENT_PRIVATE_KEY) {
  console.error("Set AGENT_PRIVATE_KEY env var");
  process.exit(1);
}

// --- ABIs ---

const treasuryAbi = parseAbi([
  "function availableYield() view returns (uint256)",
  "function principalFloor() view returns (uint256)",
  "function spendCap() view returns (uint256)",
  "function cooldown() view returns (uint256)",
  "function agent() view returns (address)",
  "function owner() view returns (address)",
  "function whitelistedRecipients(address) view returns (bool)",
  "function spendYield(address recipient, uint256 wstethAmount)",
  "function deposit(uint256 wstethAmount)",
  "event YieldSpent(address indexed recipient, uint256 amountWstEth, uint256 spentValueStEth)",
]);

const wstethAbi = parseAbi([
  "function balanceOf(address) view returns (uint256)",
  "function getStETHByWstETH(uint256) view returns (uint256)",
]);

const WSTETH_MAINNET: Address = "0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0";

// --- Clients ---

const publicClient = createPublicClient({
  chain: mainnet,
  transport: http(RPC_URL),
});

const account = privateKeyToAccount(AGENT_PRIVATE_KEY);

const walletClient = createWalletClient({
  account,
  chain: mainnet,
  transport: http(RPC_URL),
});

// --- Demo Flow ---

async function main() {
  console.log("=== stETH Agent Treasury Demo ===\n");
  console.log(`Treasury: ${TREASURY_ADDRESS}`);
  console.log(`Agent:    ${account.address}`);
  console.log(`RPC:      ${RPC_URL}\n`);

  // Step 1: Read treasury state
  console.log("--- Treasury State ---");

  const [owner, agent, principalFloor, availableYield, spendCap, cooldown] =
    await Promise.all([
      publicClient.readContract({
        address: TREASURY_ADDRESS,
        abi: treasuryAbi,
        functionName: "owner",
      }),
      publicClient.readContract({
        address: TREASURY_ADDRESS,
        abi: treasuryAbi,
        functionName: "agent",
      }),
      publicClient.readContract({
        address: TREASURY_ADDRESS,
        abi: treasuryAbi,
        functionName: "principalFloor",
      }),
      publicClient.readContract({
        address: TREASURY_ADDRESS,
        abi: treasuryAbi,
        functionName: "availableYield",
      }),
      publicClient.readContract({
        address: TREASURY_ADDRESS,
        abi: treasuryAbi,
        functionName: "spendCap",
      }),
      publicClient.readContract({
        address: TREASURY_ADDRESS,
        abi: treasuryAbi,
        functionName: "cooldown",
      }),
    ]);

  const vaultBalance = await publicClient.readContract({
    address: WSTETH_MAINNET,
    abi: wstethAbi,
    functionName: "balanceOf",
    args: [TREASURY_ADDRESS],
  });

  const vaultValueStEth = await publicClient.readContract({
    address: WSTETH_MAINNET,
    abi: wstethAbi,
    functionName: "getStETHByWstETH",
    args: [vaultBalance],
  });

  console.log(`  Owner:           ${owner}`);
  console.log(`  Agent:           ${agent}`);
  console.log(`  Vault wstETH:    ${formatEther(vaultBalance)}`);
  console.log(`  Vault stETH val: ${formatEther(vaultValueStEth)}`);
  console.log(`  Principal floor: ${formatEther(principalFloor)} stETH`);
  console.log(`  Available yield: ${formatEther(availableYield)} wstETH`);
  console.log(`  Spend cap:       ${formatEther(spendCap)} wstETH`);
  console.log(`  Cooldown:        ${cooldown}s\n`);

  // Step 2: Check if there's yield to spend
  if (availableYield === 0n) {
    console.log("No yield available to spend. Wait for staking rewards to accrue.");
    return;
  }

  // Step 3: Check recipient whitelist
  const isWhitelisted = await publicClient.readContract({
    address: TREASURY_ADDRESS,
    abi: treasuryAbi,
    functionName: "whitelistedRecipients",
    args: [RECIPIENT],
  });

  if (!isWhitelisted) {
    console.log(`Recipient ${RECIPIENT} is not whitelisted. Ask owner to add it.`);
    return;
  }

  // Step 4: Determine spend amount (use half of available yield, capped by spendCap)
  let spendAmount = availableYield / 2n;
  if (spendCap > 0n && spendAmount > spendCap) {
    spendAmount = spendCap;
  }

  console.log("--- Spending Yield ---");
  console.log(`  Recipient: ${RECIPIENT}`);
  console.log(`  Amount:    ${formatEther(spendAmount)} wstETH\n`);

  // Step 5: Execute spend
  const hash = await walletClient.writeContract({
    address: TREASURY_ADDRESS,
    abi: treasuryAbi,
    functionName: "spendYield",
    args: [RECIPIENT, spendAmount],
  });

  console.log(`  Tx hash: ${hash}`);

  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  console.log(`  Status:  ${receipt.status}`);
  console.log(`  Block:   ${receipt.blockNumber}\n`);

  // Step 6: Read post-spend state
  const [postYield, postBalance] = await Promise.all([
    publicClient.readContract({
      address: TREASURY_ADDRESS,
      abi: treasuryAbi,
      functionName: "availableYield",
    }),
    publicClient.readContract({
      address: WSTETH_MAINNET,
      abi: wstethAbi,
      functionName: "balanceOf",
      args: [TREASURY_ADDRESS],
    }),
  ]);

  const postValueStEth = await publicClient.readContract({
    address: WSTETH_MAINNET,
    abi: wstethAbi,
    functionName: "getStETHByWstETH",
    args: [postBalance],
  });

  console.log("--- Post-Spend State ---");
  console.log(`  Vault wstETH:    ${formatEther(postBalance)}`);
  console.log(`  Vault stETH val: ${formatEther(postValueStEth)}`);
  console.log(`  Principal floor: ${formatEther(principalFloor)} stETH (unchanged)`);
  console.log(`  Available yield: ${formatEther(postYield)} wstETH`);
  console.log(`  Principal safe:  ${postValueStEth >= principalFloor ? "✅ YES" : "❌ NO"}\n`);

  console.log("=== Demo Complete ===");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
