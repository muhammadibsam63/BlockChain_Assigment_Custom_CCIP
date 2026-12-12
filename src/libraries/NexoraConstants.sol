// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title NexoraConstants
/// @notice Fixed protocol values shared by the Nexora Custom CCIP contracts.
/// @dev The protocol id and version make every payload self-describing. The receiver
///      rejects payloads that do not carry the exact values expected by this protocol.
library NexoraConstants {
    /// @notice ASCII "NXRA" as bytes4.
    bytes4 internal constant PROTOCOL_ID = 0x4e585241;

    /// @notice Current payload schema version. Increase this on any breaking change.
    uint16 internal constant PROTOCOL_VERSION = 1;

    /// @notice Plain application message. Recipient must be the receiver contract.
    uint8 internal constant TYPE_MESSAGE = 1;

    /// @notice Token transfer, optionally with application data. Recipient can be any user.
    uint8 internal constant TYPE_TOKEN_TRANSFER = 2;

    /// @notice Application command carried inside a message. Recipient must be the receiver.
    uint8 internal constant TYPE_COMMAND = 3;

    /// @notice Command payload: no arguments.
    bytes1 internal constant COMMAND_PING = 0x01;

    /// @notice Command payload: (bytes32 key, bytes32 value) stored by the handler.
    bytes1 internal constant COMMAND_RECORD = 0x02;

    /// @notice Maximum accepted size of NexoraMessage.applicationData.
    uint256 internal constant MAX_APPLICATION_DATA = 4096;

    /// @notice Lower bound for the destination gas limit requested in CCIP extraArgs.
    uint256 internal constant MIN_DESTINATION_GAS_LIMIT = 50_000;

    /// @notice Upper bound for the destination gas limit requested in CCIP extraArgs.
    uint256 internal constant MAX_DESTINATION_GAS_LIMIT = 2_500_000;

    /// @notice Address of the native fee token, as defined by Chainlink CCIP.
    address internal constant NATIVE_FEE_TOKEN = address(0);
}
