// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {CustomCCIPManager} from "../src/CustomCCIPManager.sol";
import {CustomCCIPSender} from "../src/CustomCCIPSender.sol";
import {CustomCCIPReceiver} from "../src/CustomCCIPReceiver.sol";
import {CustomCrossChainToken} from "../src/CustomCrossChainToken.sol";
import {CustomCCIPMessageHandler} from "../src/CustomCCIPMessageHandler.sol";

/// @title DeployCustomCCIP
/// @notice Deploys one side of the Nexora protocol on the chain selected by the RPC.
/// @dev Run this script once per chain. It reads every network value from the
///      environment and hardcodes nothing.
///
///      Required variables:
///        PRIVATE_KEY, CCIP_ROUTER, CCIP_LINK, CCIP_CHAIN_SELECTOR
///      Optional variables:
///        NXCT_INITIAL_SUPPLY (whole tokens, default 100000000)
///        NXCT_MAX_SUPPLY     (whole tokens, default 1000000000)
///
///      Foundry command:
///        forge script script/DeployCustomCCIP.s.sol --rpc-url $SEPOLIA_RPC_URL --broadcast
contract DeployCustomCCIP is Script {
    struct Deployment {
        CustomCCIPManager manager;
        CustomCrossChainToken token;
        CustomCCIPMessageHandler handler;
        CustomCCIPReceiver receiver;
        CustomCCIPSender sender;
    }

    function run() external returns (Deployment memory deployment) {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(privateKey);

        address router = vm.envAddress("CCIP_ROUTER");
        address link = vm.envAddress("CCIP_LINK");
        uint64 chainSelector = uint64(vm.envUint("CCIP_CHAIN_SELECTOR"));

        uint256 initialSupply = vm.envOr("NXCT_INITIAL_SUPPLY", uint256(100_000_000)) * 1 ether;
        uint256 maxSupply = vm.envOr("NXCT_MAX_SUPPLY", uint256(1_000_000_000)) * 1 ether;

        vm.startBroadcast(privateKey);

        deployment.manager = new CustomCCIPManager(deployer);
        deployment.token = new CustomCrossChainToken(initialSupply, maxSupply, deployer);
        deployment.handler = new CustomCCIPMessageHandler(address(deployment.manager), deployer);
        deployment.receiver = new CustomCCIPReceiver(router, address(deployment.manager), address(deployment.handler));
        deployment.sender = new CustomCCIPSender(router, address(deployment.manager), link, chainSelector, deployer);

        // The handler accepts messages only from its receiver.
        deployment.handler.setReceiver(address(deployment.receiver));

        vm.stopBroadcast();

        console2.log("Nexora manager  :", address(deployment.manager));
        console2.log("NXCT token      :", address(deployment.token));
        console2.log("Message handler :", address(deployment.handler));
        console2.log("Receiver        :", address(deployment.receiver));
        console2.log("Sender          :", address(deployment.sender));
        console2.log("CCIP router     :", router);
        console2.log("Chain selector  :", chainSelector);
        console2.log("");
        console2.log("Next: run ConfigureCCIP.s.sol on this chain and on the remote chain.");
    }
}
