/**
 * stETH Agent Treasury — On-Chain Demo
 *
 * Reads real Lido data from Ethereum mainnet to demonstrate
 * how the treasury's yield-only spending model works.
 *
 * Usage: npm run demo
 */

import {
  createPublicClient,
  http,
  parseAbi,
  formatEther,
  type Address,
} from "viem";
import { mainnet } from "viem/chains";
import { writeFileSync, mkdirSync } from "fs";
import { dirname } from "path";

// --- Constants ---

const RPC_URL = process.env.ETH_RPC_URL ?? "https://ethereum-rpc.publicnode.com";
const WSTETH: Address = "0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0";
const STETH: Address = "0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84";

const wstethAbi = parseAbi([
  "function getStETHByWstETH(uint256) view returns (uint256)",
  "function getWstETHByStETH(uint256) view returns (uint256)",
  "function stEthPerToken() view returns (uint256)",
  "function totalSupply() view returns (uint256)",
]);

const stethAbi = parseAbi([
  "function getTotalPooledEther() view returns (uint256)",
  "function totalSupply() view returns (uint256)",
  "function getSharesByPooledEth(uint256) view returns (uint256)",
]);

// --- Client ---

const client = createPublicClient({
  chain: mainnet,
  transport: http(RPC_URL),
});

// --- Demo ---

async function main() {
  console.log("╔══════════════════════════════════════════════════╗");
  console.log("║       stETH Agent Treasury — On-Chain Demo      ║");
  console.log("╚══════════════════════════════════════════════════╝\n");

  const blockNumber = await client.getBlockNumber();
  const block = await client.getBlock({ blockNumber });
  const timestamp = new Date(Number(block.timestamp) * 1000).toISOString();

  console.log(`Block:     ${blockNumber}`);
  console.log(`Timestamp: ${timestamp}`);
  console.log(`RPC:       ${RPC_URL}\n`);

  // --- Step 1: Read Lido protocol data ---
  console.log("── Lido Protocol State ──\n");

  const [stEthPerToken, wstethSupply, totalPooledEther, stethTotalSupply] =
    await Promise.all([
      client.readContract({
        address: WSTETH,
        abi: wstethAbi,
        functionName: "stEthPerToken",
      }),
      client.readContract({
        address: WSTETH,
        abi: wstethAbi,
        functionName: "totalSupply",
      }),
      client.readContract({
        address: STETH,
        abi: stethAbi,
        functionName: "getTotalPooledEther",
      }),
      client.readContract({
        address: STETH,
        abi: stethAbi,
        functionName: "totalSupply",
      }),
    ]);

  console.log(`  wstETH exchange rate:  1 wstETH = ${formatEther(stEthPerToken)} stETH`);
  console.log(`  wstETH total supply:   ${formatEther(wstethSupply)} wstETH`);
  console.log(`  Total pooled ETH:      ${formatEther(totalPooledEther)} ETH`);
  console.log(`  stETH total supply:    ${formatEther(stethTotalSupply)} stETH\n`);

  // --- Step 2: Simulate treasury deposit ---
  console.log("── Treasury Simulation: 10 wstETH Deposit ──\n");

  const depositWstEth = 10n * 10n ** 18n; // 10 wstETH

  // At deposit time, principal floor is recorded in stETH units
  const principalFloorStEth = await client.readContract({
    address: WSTETH,
    abi: wstethAbi,
    functionName: "getStETHByWstETH",
    args: [depositWstEth],
  });

  console.log(`  Deposit:            10 wstETH`);
  console.log(`  Principal floor:    ${formatEther(principalFloorStEth)} stETH`);
  console.log(`  (Agents can NEVER spend below this floor)\n`);

  // --- Step 3: Show how yield accrues ---
  // The exchange rate has been increasing since Lido launch.
  // We simulate that the deposit was made when rate was 1.0 stETH/wstETH
  // and now the rate is the current real rate.
  console.log("── Yield Accrual Example ──\n");

  const historicalRate = 10n ** 18n; // 1.0 stETH per wstETH at launch
  const historicalPrincipalStEth = (depositWstEth * historicalRate) / (10n ** 18n);

  // Current value of those 10 wstETH at today's rate
  const currentValueStEth = await client.readContract({
    address: WSTETH,
    abi: wstethAbi,
    functionName: "getStETHByWstETH",
    args: [depositWstEth],
  });

  const accruedYieldStEth = currentValueStEth - historicalPrincipalStEth;
  const accruedYieldWstEth = await client.readContract({
    address: WSTETH,
    abi: wstethAbi,
    functionName: "getWstETHByStETH",
    args: [accruedYieldStEth],
  });

  const yieldPercentage =
    Number((accruedYieldStEth * 10000n) / historicalPrincipalStEth) / 100;

  console.log(`  If deposited at launch (rate = 1.0):`);
  console.log(`    Original principal:  10 stETH (floor)`);
  console.log(`    Current value:       ${formatEther(currentValueStEth)} stETH`);
  console.log(`    Accrued yield:       ${formatEther(accruedYieldStEth)} stETH (${yieldPercentage}%)`);
  console.log(`    Spendable yield:     ${formatEther(accruedYieldWstEth)} wstETH`);
  console.log(`    Principal safe:      ✅ Agent cannot touch the 10 stETH floor\n`);

  // --- Step 4: Show current deposit scenario ---
  console.log("── Current Deposit Scenario ──\n");

  // If deposited right now, yield starts at 0
  console.log(`  Deposit now:           10 wstETH`);
  console.log(`  Principal floor:       ${formatEther(principalFloorStEth)} stETH`);
  console.log(`  Current vault value:   ${formatEther(currentValueStEth)} stETH`);
  console.log(`  Spendable yield:       0 stETH (just deposited)`);
  console.log(`  As stETH accrues ~3-4% APY, yield becomes spendable\n`);

  // --- Step 5: Project annual yield ---
  const annualYieldBps = 350n; // ~3.5% APY estimate
  const projectedAnnualYieldStEth =
    (principalFloorStEth * annualYieldBps) / 10000n;
  const projectedAnnualYieldWstEth = await client.readContract({
    address: WSTETH,
    abi: wstethAbi,
    functionName: "getWstETHByStETH",
    args: [projectedAnnualYieldStEth],
  });

  console.log("── Projected Annual Yield ──\n");
  console.log(`  At ~3.5% APY on ${formatEther(principalFloorStEth)} stETH:`);
  console.log(`    Annual yield:  ~${formatEther(projectedAnnualYieldStEth)} stETH`);
  console.log(`    In wstETH:     ~${formatEther(projectedAnnualYieldWstEth)} wstETH`);
  console.log(`    Monthly:       ~${formatEther(projectedAnnualYieldStEth / 12n)} stETH\n`);

  // --- Save proof ---
  const proof = {
    demo: "stETH Agent Treasury — On-Chain Demo",
    timestamp,
    blockNumber: blockNumber.toString(),
    rpc: RPC_URL,
    contracts: {
      wstETH: WSTETH,
      stETH: STETH,
    },
    lidoState: {
      stEthPerWstEth: formatEther(stEthPerToken),
      wstethTotalSupply: formatEther(wstethSupply),
      totalPooledEther: formatEther(totalPooledEther),
      stethTotalSupply: formatEther(stethTotalSupply),
    },
    treasurySimulation: {
      depositAmount: "10 wstETH",
      principalFloorStEth: formatEther(principalFloorStEth),
      currentValueStEth: formatEther(currentValueStEth),
      historicalExample: {
        description: "If deposited at wstETH launch (rate=1.0)",
        originalPrincipal: "10 stETH",
        currentValue: formatEther(currentValueStEth) + " stETH",
        accruedYield: formatEther(accruedYieldStEth) + " stETH",
        accruedYieldWstEth: formatEther(accruedYieldWstEth) + " wstETH",
        yieldPercentage: yieldPercentage + "%",
      },
      projectedAnnualYield: {
        apyEstimate: "3.5%",
        annualYieldStEth: formatEther(projectedAnnualYieldStEth) + " stETH",
        annualYieldWstEth: formatEther(projectedAnnualYieldWstEth) + " wstETH",
      },
    },
    principalProtection: {
      mechanism: "Principal floor stored in stETH units at deposit time",
      invariant: "vault stETH value >= principalFloorStEth after every agent action",
      agentCanSpend: "Only yield above the floor, never the principal",
    },
  };

  const proofPath = "proof/demo.json";
  mkdirSync(dirname(proofPath), { recursive: true });
  writeFileSync(proofPath, JSON.stringify(proof, null, 2) + "\n");

  console.log(`✅ Proof saved to ${proofPath}`);
  console.log("\n╔══════════════════════════════════════════════════╗");
  console.log("║              Demo Complete                       ║");
  console.log("╚══════════════════════════════════════════════════╝");
}

main().catch((err) => {
  console.error("Demo failed:", err.message ?? err);
  process.exit(1);
});
