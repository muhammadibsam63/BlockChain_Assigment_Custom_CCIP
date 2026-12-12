// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {CustomCCIPManager} from "../src/CustomCCIPManager.sol";
import {CustomCCIPSender} from "../src/CustomCCIPSender.sol";
import {CustomCCIPReceiver} from "../src/CustomCCIPReceiver.sol";

/// @title ConfigureCCIP
/// @notice Wires one deployed protocol side to the other chain.
/// @dev Run after both sides are deployed. This script is idempotent: it checks the
///      current configuration before it writes.
///
///      Required variables:
///        PRIVATE_KEY (owner of manager, sender and receiver)
///        MANAGER_ADDRESS, SENDER_ADDRESS, RECEIVER_ADDRESS
///        REMOTE_CHAIN_SELECTOR
///        REMOTE_SENDER, REMOTE_RECEIVER   (addresses on the other chain)
///      Optional variables:
///        CCIP_GAS_LIMIT (default 250000)
///        USE_LINK_FEE (default false = pay in native gas token)
///        TOKEN_ADDRESS (enables a local token for CCIP transfers)
///        REMOTE_TOKEN_ADDRESS (address of the same token on the other chain)
contract ConfigureCCIP is Script {
    function run() external {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");

        CustomCCIPManager manager = CustomCCIPManager(vm.envAddress("MANAGER_ADDRESS"));
        CustomCCIPSender sender = CustomCCIPSender(payable(vm.envAddress("SENDER_ADDRESS")));
        CustomCCIPReceiver receiver = CustomCCIPReceiver(vm.envAddress("RECEIVER_ADDRESS"));

        uint64 remoteSelector = uint64(vm.envUint("REMOTE_CHAIN_SELECTOR"));
        address remoteSender = vm.envAddress("REMOTE_SENDER");
        address remoteReceiver = vm.envAddress("REMOTE_RECEIVER");

        uint256 gasLimit = vm.envOr("CCIP_GAS_LIMIT", uint256(250_000));
        bool useLinkFee = vm.envOr("USE_LINK_FEE", false);
        address token = vm.envOr("TOKEN_ADDRESS", address(0));
        address remoteToken = vm.envOr("REMOTE_TOKEN_ADDRESS", address(0));

        vm.startBroadcast(privateKey);

        // 1. Central registry: trusted contracts on the remote chain.
        if (manager.getRemoteSender(remoteSelector) == address(0)) {
            manager.registerChain(remoteSelector, remoteSender, remoteReceiver);
        } else {
            manager.setRemoteSender(remoteSelector, remoteSender);
            manager.setRemoteReceiver(remoteSelector, remoteReceiver);
            manager.setChainEnabled(remoteSelector, true);
        }

        // 2. Sender: destination allowlist, receiver and fee settings.
        sender.setDestinationReceiver(remoteSelector, remoteReceiver);
        if (sender.getDestinationConfig(remoteSelector).gasLimit == 0) {
            sender.setDestinationGasLimit(remoteSelector, gasLimit);
        }
        sender.setDestinationChain(remoteSelector, true);
        sender.setDestinationFeeToken(remoteSelector, useLinkFee ? address(sender.iLinkToken()) : address(0));

        // 3. Receiver: source chain and source sender allowlists.
        if (!receiver.isSourceChainAllowed(remoteSelector)) {
            receiver.allowlistSourceChain(remoteSelector, true);
        }
        if (!receiver.isSenderAllowed(remoteSelector, remoteSender)) {
            receiver.allowlistSender(remoteSelector, remoteSender, true);
        }

        // 4. Optional token support. The token must already be registered with CCIP
        //    and have a token pool on both lanes, otherwise the router rejects it.
        if (token != address(0) && remoteToken != address(0)) {
            manager.setSupportedToken(token, true);
            manager.setRemoteToken(token, remoteSelector, remoteToken);
        }

        vm.stopBroadcast();

        console2.log("Configured lane to selector:", remoteSelector);
        console2.log("Remote sender             :", remoteSender);
        console2.log("Remote receiver           :", remoteReceiver);
        console2.log("Fees paid in LINK         :", useLinkFee);
    }
}
