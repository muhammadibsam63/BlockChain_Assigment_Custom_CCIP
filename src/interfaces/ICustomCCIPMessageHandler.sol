// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";

/// @title ICustomCCIPMessageHandler
/// @notice Interface the receiver uses to hand a validated message to the handler.
interface ICustomCCIPMessageHandler {
    function processMessage(
        bytes32 messageId,
        uint64 sourceChainSelector,
        address sourceSender,
        bytes calldata rawPayload,
        Client.EVMTokenAmount[] calldata receivedTokens
    ) external returns (address recipient, uint8 messageType, bytes32 payloadHash);

    function isMessageProcessed(bytes32 messageId) external view returns (bool);
}
