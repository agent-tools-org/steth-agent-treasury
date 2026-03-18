// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {StEthAgentTreasury} from "../src/StEthAgentTreasury.sol";

contract DeployScript is Script {
    // Mainnet wstETH
    address constant WSTETH_MAINNET = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    // Hoodi testnet wstETH
    address constant WSTETH_HOODI = 0x7E99eE3C66636DE415D2d7C880938F2f40f94De4;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);

        // Default to mainnet wstETH; override with WSTETH_ADDRESS env var
        address wsteth = vm.envOr("WSTETH_ADDRESS", WSTETH_MAINNET);

        console.log("Deployer:", deployer);
        console.log("wstETH:", wsteth);

        vm.startBroadcast(deployerPrivateKey);

        StEthAgentTreasury treasury = new StEthAgentTreasury(wsteth, deployer);
        console.log("StEthAgentTreasury deployed at:", address(treasury));

        vm.stopBroadcast();
    }
}
