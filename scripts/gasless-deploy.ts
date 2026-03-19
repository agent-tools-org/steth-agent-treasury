/**
 * Deploy StEthAgentTreasury to Status Network Sepolia (gasless chain, gasPrice=0).
 *
 * Usage: npm run gasless-deploy
 */

import {
  createWalletClient,
  createPublicClient,
  http,
  defineChain,
  type Hex,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { readFileSync, writeFileSync, mkdirSync } from "fs";
import { dirname } from "path";
import dotenv from "dotenv";

dotenv.config();

// --- Chain Definition ---

const statusSepolia = defineChain({
  id: 1660990954,
  name: "Status Network Sepolia",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: {
    default: { http: ["https://public.sepolia.rpc.status.network"] },
  },
  blockExplorers: {
    default: {
      name: "Blockscout",
      url: "https://sepoliascan.status.network",
    },
  },
});

// --- Load artifact ---

const artifact = JSON.parse(
  readFileSync("out/StEthAgentTreasury.sol/StEthAgentTreasury.json", "utf-8"),
);
const abi = artifact.abi;
const bytecode: Hex = artifact.bytecode.object;

// --- Main ---

async function main() {
  const privateKey = process.env.PRIVATE_KEY;
  if (!privateKey) {
    throw new Error("PRIVATE_KEY not set in .env");
  }

  const account = privateKeyToAccount(privateKey as Hex);
  console.log(`Deployer: ${account.address}`);

  const walletClient = createWalletClient({
    account,
    chain: statusSepolia,
    transport: http(),
  });

  const publicClient = createPublicClient({
    chain: statusSepolia,
    transport: http(),
  });

  // Constructor args: (address _wsteth, address _owner)
  // For demo on gasless testnet, use deployer address for both
  const constructorArgs = [account.address, account.address] as const;

  console.log("Deploying StEthAgentTreasury...");
  console.log(`  _wsteth: ${account.address} (demo placeholder)`);
  console.log(`  _owner:  ${account.address}`);

  const txHash = await walletClient.deployContract({
    abi,
    bytecode,
    args: constructorArgs,
    gasPrice: 0n,
  });

  console.log(`TX hash:  ${txHash}`);
  console.log("Waiting for receipt...");

  const receipt = await publicClient.waitForTransactionReceipt({
    hash: txHash,
  });

  console.log(`Contract: ${receipt.contractAddress}`);
  console.log(`Block:    ${receipt.blockNumber}`);
  console.log(`Status:   ${receipt.status}`);

  if (receipt.status !== "success") {
    throw new Error(`Deployment failed with status: ${receipt.status}`);
  }

  // --- Save proof ---
  const proof = {
    deployment: "StEthAgentTreasury — Status Network Sepolia (gasless)",
    chain: {
      name: statusSepolia.name,
      id: statusSepolia.id,
      rpc: statusSepolia.rpcUrls.default.http[0],
      explorer: statusSepolia.blockExplorers.default.url,
    },
    deployer: account.address,
    contract: receipt.contractAddress,
    transactionHash: txHash,
    blockNumber: receipt.blockNumber.toString(),
    gasPrice: "0",
    constructorArgs: {
      _wsteth: constructorArgs[0],
      _owner: constructorArgs[1],
    },
    timestamp: new Date().toISOString(),
  };

  const proofPath = "proof/gasless-deploy.json";
  mkdirSync(dirname(proofPath), { recursive: true });
  writeFileSync(proofPath, JSON.stringify(proof, null, 2) + "\n");

  console.log(`\n✅ Deployment successful!`);
  console.log(`   Proof saved to ${proofPath}`);
  console.log(
    `   Explorer: ${statusSepolia.blockExplorers.default.url}/address/${receipt.contractAddress}`,
  );
}

main().catch((err) => {
  console.error("Deploy failed:", err.message ?? err);
  process.exit(1);
});
