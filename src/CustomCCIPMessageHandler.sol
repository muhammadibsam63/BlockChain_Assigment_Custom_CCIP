// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {ICustomCCIPManager} from "./interfaces/ICustomCCIPManager.sol";
import {ICustomCCIPMessageHandler} from "./interfaces/ICustomCCIPMessageHandler.sol";
import {NexoraCodec} from "./libraries/NexoraCodec.sol";
import {NexoraConstants} from "./libraries/NexoraConstants.sol";
import {NexoraStructs} from "./structs/NexoraStructs.sol";

/// @title CustomCCIPMessageHandler
/// @notice Validates and records cross-chain application messages for the Nexora protocol.
/// @dev This contract is the protocol state machine. It only accepts calls from the
///      receiver. It never performs an arbitrary external call: the supported commands
///      just record data. A payload can therefore never turn into a call to an
///      attacker-controlled contract.
contract CustomCCIPMessageHandler is Ownable, Pausable, ICustomCCIPMessageHandler {
    /// @notice Central protocol configuration.
    ICustomCCIPManager public immutable iManager;

    /// @notice The only contract allowed to submit messages.
    address public receiver;

    /// @notice messageId => processed. Second replay barrier after the receiver.
    mapping(bytes32 => bool) private _processed;

    /// @notice messageId => record of the processed message.
    mapping(bytes32 => NexoraStructs.InboundRecord) private _records;

    /// @notice Sender identity => key => value, written by the RECORD command.
    mapping(bytes32 => mapping(bytes32 => bytes32)) private _values;

    error ZeroAddress();
    error NotAContract(address account);
    error NotReceiver(address caller);
    error InvalidMessageId();
    error MessageAlreadyProcessed(bytes32 messageId);
    error SourceChainMismatch(uint64 expected, uint64 provided);
    error SenderMismatch(address expected, address provided);
    error InvalidRecipient(address recipient);
    error UnsupportedMessageType(uint8 messageType);
    error InvalidTokenTransfer(address declaredToken, uint256 declaredAmount, uint256 receivedTokenCount);
    error TokenNotSupported(address token);
    error UnsupportedCommand(bytes1 commandId);
    error InvalidCommandPayload(bytes1 commandId);

    event MessageProcessed(
        bytes32 indexed messageId,
        uint64 indexed sourceChainSelector,
        address indexed sender,
        uint8 messageType,
        address recipient,
        bytes32 payloadHash
    );
    event CommandProcessed(bytes32 indexed messageId, bytes1 indexed commandId, bytes32 key, bytes32 value);
    event ReceiverConfigured(address indexed receiver);

    modifier onlyReceiver() {
        if (msg.sender != receiver) revert NotReceiver(msg.sender);
        _;
    }

    constructor(address manager_, address initialOwner) Ownable(initialOwner) {
        if (manager_ == address(0)) revert ZeroAddress();
        if (manager_.code.length == 0) revert NotAContract(manager_);
        iManager = ICustomCCIPManager(manager_);
    }

    // -------------------------------------------------------------------------
    // Configuration
    // -------------------------------------------------------------------------

    /// @notice Sets the receiver that may submit messages. Owner only.
    function setReceiver(address newReceiver) external onlyOwner {
        if (newReceiver == address(0)) revert ZeroAddress();
        if (newReceiver.code.length == 0) revert NotAContract(newReceiver);
        receiver = newReceiver;
        emit ReceiverConfigured(newReceiver);
    }

    /// @notice Stops message processing. Owner only.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes message processing. Owner only.
    function unpause() external onlyOwner {
        _unpause();
    }

    // -------------------------------------------------------------------------
    // Message processing
    // -------------------------------------------------------------------------

    /// @inheritdoc ICustomCCIPMessageHandler
    function processMessage(
        bytes32 messageId,
        uint64 sourceChainSelector,
        address sourceSender,
        bytes calldata rawPayload,
        Client.EVMTokenAmount[] calldata receivedTokens
    ) external onlyReceiver whenNotPaused returns (address recipient, uint8 messageType, bytes32 payloadHash) {
        if (messageId == bytes32(0)) revert InvalidMessageId();
        if (_processed[messageId]) revert MessageAlreadyProcessed(messageId);

        NexoraStructs.NexoraMessage memory message = NexoraCodec.decode(rawPayload);

        if (message.sourceChainSelector != sourceChainSelector) {
            revert SourceChainMismatch(sourceChainSelector, message.sourceChainSelector);
        }
        if (message.sender != sourceSender) revert SenderMismatch(sourceSender, message.sender);
        if (message.recipient == address(0)) revert InvalidRecipient(message.recipient);
        if (message.messageType == NexoraConstants.TYPE_MESSAGE || message.messageType == NexoraConstants.TYPE_COMMAND)
        {
            if (message.recipient != address(this) && message.recipient != receiver) {
                revert InvalidRecipient(message.recipient);
            }
        }
        if (message.messageType == NexoraConstants.TYPE_TOKEN_TRANSFER && message.token == address(0)) {
            revert UnsupportedMessageType(message.messageType);
        }

        _validateTokens(message, receivedTokens);

        recipient = message.recipient;
        messageType = message.messageType;
        payloadHash = NexoraCodec.payloadHash(message);

        _processed[messageId] = true;
        _records[messageId] = NexoraStructs.InboundRecord({
            sourceChainSelector: sourceChainSelector,
            sender: sourceSender,
            recipient: recipient,
            messageType: messageType,
            timestamp: block.timestamp,
            payloadHash: payloadHash
        });

        if (messageType == NexoraConstants.TYPE_COMMAND) {
            _processCommand(messageId, sourceChainSelector, sourceSender, message.applicationData);
        }

        emit MessageProcessed(messageId, sourceChainSelector, sourceSender, messageType, recipient, payloadHash);
    }

    // -------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------

    function isMessageProcessed(bytes32 messageId) external view returns (bool) {
        return _processed[messageId];
    }

    function getMessageRecord(bytes32 messageId) external view returns (NexoraStructs.InboundRecord memory) {
        return _records[messageId];
    }

    function getValue(bytes32 identity, bytes32 key) external view returns (bytes32) {
        return _values[identity][key];
    }

    function senderIdentity(uint64 sourceChainSelector, address sender) public pure returns (bytes32) {
        return keccak256(abi.encode(sourceChainSelector, sender));
    }

    // -------------------------------------------------------------------------
    // Internals
    // -------------------------------------------------------------------------

    /// @dev The token list must match the payload exactly. The receiver forwards the
    ///      same list to the recipient, so a mismatch would break accounting.
    function _validateTokens(
        NexoraStructs.NexoraMessage memory message,
        Client.EVMTokenAmount[] calldata receivedTokens
    ) private view {
        if (message.token == address(0)) {
            if (message.tokenAmount != 0 || receivedTokens.length != 0) {
                revert InvalidTokenTransfer(address(0), message.tokenAmount, receivedTokens.length);
            }
            return;
        }

        if (!iManager.isTokenSupported(message.token)) revert TokenNotSupported(message.token);
        if (receivedTokens.length != 1) {
            revert InvalidTokenTransfer(message.token, message.tokenAmount, receivedTokens.length);
        }
        if (receivedTokens[0].token != message.token || receivedTokens[0].amount != message.tokenAmount) {
            revert InvalidTokenTransfer(message.token, message.tokenAmount, receivedTokens.length);
        }
    }

    /// @dev Supported commands are fixed and never call external contracts.
    function _processCommand(
        bytes32 messageId,
        uint64 sourceChainSelector,
        address sourceSender,
        bytes memory applicationData
    ) private {
        (bytes1 commandId, bytes memory commandData) = abi.decode(applicationData, (bytes1, bytes));

        if (commandId == NexoraConstants.COMMAND_PING) {
            if (commandData.length != 0) revert InvalidCommandPayload(commandId);
            emit CommandProcessed(messageId, commandId, bytes32(0), bytes32(0));
            return;
        }

        if (commandId == NexoraConstants.COMMAND_RECORD) {
            if (commandData.length != 64) revert InvalidCommandPayload(commandId);
            (bytes32 key, bytes32 value) = abi.decode(commandData, (bytes32, bytes32));
            if (key == bytes32(0)) revert InvalidCommandPayload(commandId);
            _values[senderIdentity(sourceChainSelector, sourceSender)][key] = value;
            emit CommandProcessed(messageId, commandId, key, value);
            return;
        }

        revert UnsupportedCommand(commandId);
    }
}
