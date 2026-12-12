// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title NexoraStructs
/// @notice Data structures used by the Nexora Custom CCIP protocol.
library NexoraStructs {
    /// @notice Custom application payload carried inside Client.EVM2AnyMessage.data.
    /// @dev The chain selector, sender and recipient are repeated here on purpose.
    ///      CCIP authenticates the transport envelope; this struct binds the payload
    ///      to that envelope, so a replayed or re-addressed payload fails validation.
    struct NexoraMessage {
        bytes4 protocolId;
        uint16 protocolVersion;
        uint8 messageType;
        uint64 sourceChainSelector;
        address sender;
        address recipient;
        address token;
        uint256 tokenAmount;
        bytes applicationData;
    }

    /// @notice One outbound send request, assembled by the sender's external functions.
    /// @dev Passed as one memory value to keep the internal send path readable and
    ///      to stay below the EVM stack limit.
    struct SendRequest {
        uint64 destinationChainSelector;
        uint8 messageType;
        address token;
        uint256 tokenAmount;
        address recipient;
        bytes applicationData;
        bool payWithLink;
        uint256 maxFee;
    }

    /// @notice Per-destination transport configuration kept by the sender.
    struct DestinationConfig {
        bool enabled;
        address receiver;
        address feeToken;
        uint256 gasLimit;
    }

    /// @notice Record of a message sent by this protocol.
    struct OutboundMessage {
        uint64 destinationChainSelector;
        address receiver;
        uint8 messageType;
        address token;
        uint256 tokenAmount;
        uint256 feePaid;
        address feeToken;
        uint256 timestamp;
        bytes32 payloadHash;
        bool exists;
    }

    /// @notice Record of a message accepted and processed on this chain.
    struct InboundRecord {
        uint64 sourceChainSelector;
        address sender;
        address recipient;
        uint8 messageType;
        uint256 timestamp;
        bytes32 payloadHash;
    }
}
