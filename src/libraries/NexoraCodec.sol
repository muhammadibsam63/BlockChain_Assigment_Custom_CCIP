// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {NexoraConstants} from "./NexoraConstants.sol";
import {NexoraStructs} from "../structs/NexoraStructs.sol";

/// @title NexoraCodec
/// @notice Encodes and strictly decodes the Nexora application payload.
/// @dev Strict decoding is the first security gate of the receiver. Every field is
///      checked before the handler acts on it. The decoder never calls out to
///      another contract, so a malformed payload can only revert.
library NexoraCodec {
    error InvalidPayloadLength(uint256 length);
    error InvalidProtocolId(bytes4 protocolId);
    error UnsupportedProtocolVersion(uint16 version);
    error InvalidMessageType(uint8 messageType);
    error InvalidAddress(address account);
    error InvalidTokenAmount();
    error ApplicationDataTooLarge(uint256 length);

    /// @dev 8 static words (protocolId..tokenAmount) plus the dynamic bytes offset word.
    uint256 private constant MIN_STATIC_SIZE = 9 * 32;

    /// @notice ABI-encodes a Nexora message.
    function encode(NexoraStructs.NexoraMessage memory message) internal pure returns (bytes memory) {
        return abi.encode(message);
    }

    /// @notice Decodes a payload and rejects malformed or foreign payloads.
    /// @dev Reverts on any structural or semantic problem.
    function decode(bytes memory rawPayload) internal pure returns (NexoraStructs.NexoraMessage memory message) {
        if (rawPayload.length < MIN_STATIC_SIZE) revert InvalidPayloadLength(rawPayload.length);
        message = abi.decode(rawPayload, (NexoraStructs.NexoraMessage));
        validate(message);
    }

    /// @notice Checks the self-describing header and the address and amount rules.
    function validate(NexoraStructs.NexoraMessage memory message) internal pure {
        if (message.protocolId != NexoraConstants.PROTOCOL_ID) revert InvalidProtocolId(message.protocolId);
        if (message.protocolVersion != NexoraConstants.PROTOCOL_VERSION) {
            revert UnsupportedProtocolVersion(message.protocolVersion);
        }
        if (
            message.messageType != NexoraConstants.TYPE_MESSAGE
                && message.messageType != NexoraConstants.TYPE_TOKEN_TRANSFER
                && message.messageType != NexoraConstants.TYPE_COMMAND
        ) {
            revert InvalidMessageType(message.messageType);
        }
        if (message.sender == address(0)) revert InvalidAddress(message.sender);
        if (message.recipient == address(0)) revert InvalidAddress(message.recipient);
        if (message.applicationData.length > NexoraConstants.MAX_APPLICATION_DATA) {
            revert ApplicationDataTooLarge(message.applicationData.length);
        }
        if (message.token == address(0)) {
            if (message.tokenAmount != 0) revert InvalidTokenAmount();
        } else if (message.tokenAmount == 0) {
            revert InvalidTokenAmount();
        }
        if (message.messageType == NexoraConstants.TYPE_TOKEN_TRANSFER) {
            if (message.token == address(0)) revert InvalidTokenAmount();
        } else if (message.token != address(0)) {
            revert InvalidTokenAmount();
        }
    }

    /// @notice Hash of the decoded payload, used for tracking and audit events.
    function payloadHash(NexoraStructs.NexoraMessage memory message) internal pure returns (bytes32) {
        return keccak256(abi.encode(message));
    }
}
