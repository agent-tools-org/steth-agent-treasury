import { createWalletClient, createPublicClient, http, defineChain } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import * as fs from 'fs';

const chain = defineChain({
  id: 1660990954,
  name: 'Status Network Sepolia',
  nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
  rpcUrls: { default: { http: ['https://public.sepolia.rpc.status.network'] } },
  blockExplorers: { default: { name: 'Blockscout', url: 'https://sepoliascan.status.network' } },
});

async function main() {
  const account = privateKeyToAccount(process.env.PRIVATE_KEY as `0x${string}`);
  const artifact = JSON.parse(fs.readFileSync('out/StEthAgentTreasury.sol/StEthAgentTreasury.json', 'utf8'));

  const wallet = createWalletClient({ account, chain, transport: http() });
  const pub = createPublicClient({ chain, transport: http() });

  console.log('Deploying StEthAgentTreasury from', account.address);

  // Constructor: (address _wstEth, address _agent, address _guardian)
  // Use deployer address for all roles in demo
  const hash = await wallet.deployContract({
    abi: artifact.abi,
    bytecode: artifact.bytecode.object as `0x${string}`,
    args: [account.address, account.address],
    gasPrice: 0n,
    gas: 5000000n,
  });
  console.log('TX:', hash);
  const receipt = await pub.waitForTransactionReceipt({ hash });
  console.log('Contract:', receipt.contractAddress);
  console.log('Block:', receipt.blockNumber, 'Gas:', receipt.gasUsed);

  fs.mkdirSync('proof', { recursive: true });
  fs.writeFileSync('proof/gasless-deploy.json', JSON.stringify({
    deployer: account.address,
    contractAddress: receipt.contractAddress,
    deployTxHash: hash,
    deployBlock: Number(receipt.blockNumber),
    gasUsed: Number(receipt.gasUsed),
    effectiveGasPrice: 0,
    explorerUrl: `https://sepoliascan.status.network/address/${receipt.contractAddress}`,
    network: 'Status Network Sepolia',
    chainId: 1660990954,
    timestamp: new Date().toISOString()
  }, null, 2));
  console.log('Proof saved to proof/gasless-deploy.json');
}

main().catch(e => { console.error(e.message); process.exit(1); });
