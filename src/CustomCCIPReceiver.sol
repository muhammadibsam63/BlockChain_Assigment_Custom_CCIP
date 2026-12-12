// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {CCIPReceiver} from "@chainlink/contracts-ccip/src/v0.8/ccip/applications/CCIPReceiver.sol";
import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {ICustomCCIPManager} from "./interfaces/ICustomCCIPManager.sol";
import {ICustomCCIPMessageHandler} from "./interfaces/ICustomCCIPMessageHandler.sol";
import {NexoraStructs} from "./structs/NexoraStructs.sol";

/// @title CustomCCIPReceiver
/// @notice Destination-chain entry point of the Nexora Custom CCIP protocol.
/// @dev Security model, in order:
///        1. only the official CCIP Router can call ccipReceive (parent contract),
///        2. the source chain selector must be allowlisted,
///        3. the source sender must be allowlisted for that chain,
///        4. the CCIP message id must not have been processed before,
///        5. the message is decoded and validated by the handler,
///        6. attached tokens are forwarded to the recipient chosen by the handler.
///
///      Messages that carry tokens are processed strictly: if the handler reverts,
///      the whole delivery reverts and CCIP keeps the message in a FAILED state for
///      manual execution. Messages without tokens are processed with try/catch, so a
///      bad payload becomes a recorded failure instead of a stuck message.
contract CustomCCIPReceiver is CCIPReceiver, Ownable, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum MessageStatus {
        NONE,
        PROCESSED,
        FAILED
    }

    /// @notice Trusted message handler. Owner controlled.
    ICustomCCIPMessageHandler public handler;

    /// @notice Central protocol configuration, read only.
    ICustomCCIPManager public immutable iManager;

    /// @notice Source chain selector => allowed.
    mapping(uint64 => bool) private _allowedSourceChains;

    /// @notice Source chain selector => sender address => allowed.
    mapping(uint64 => mapping(address => bool)) private _allowedSenders;

    /// @notice CCIP message id => status. The same id can never be processed twice.
    mapping(bytes32 => MessageStatus) private _messageStatus;

    /// @notice CCIP message id => record of the processed message.
    mapping(bytes32 => NexoraStructs.InboundRecord) private _messageRecords;

    error ZeroAddress();
    error NotAContract(address account);
    error InvalidChainSelector(uint64 chainSelector);
    error SourceChainNotAllowed(uint64 sourceChainSelector);
    error SenderNotAllowed(uint64 sourceChainSelector, address sender);
    error MessageAlreadyProcessed(bytes32 messageId);
    error InvalidMessageId();
    error HandlerNotConfigured();
    error InvalidSenderEncoding(uint256 length);
    error InvalidMessageSender();

    event MessageReceived(
        bytes32 indexed messageId,
        uint64 indexed sourceChainSelector,
        address indexed sender,
        uint8 messageType,
        address recipient,
        uint256 tokenCount,
        bytes32 payloadHash
    );
    event MessageRejected(
        bytes32 indexed messageId, uint64 indexed sourceChainSelector, address indexed sender, bytes reason
    );
    event SourceChainAllowlisted(uint64 indexed sourceChainSelector, bool allowed);
    event SenderAllowlisted(uint64 indexed sourceChainSelector, address indexed sender, bool allowed);
    event HandlerConfigured(address indexed handler);

    modifier onlyAllowedSource(uint64 sourceChainSelector, address sender) {
        if (!_allowedSourceChains[sourceChainSelector]) revert SourceChainNotAllowed(sourceChainSelector);
        if (!_allowedSenders[sourceChainSelector][sender]) revert SenderNotAllowed(sourceChainSelector, sender);
        _;
    }

    /// @param router_ Official CCIP Router on this chain.
    /// @param manager_ Nexora configuration contract.
    /// @param initialHandler Trusted message handler on this chain.
    constructor(address router_, address manager_, address initialHandler) CCIPReceiver(router_) Ownable(msg.sender) {
        if (manager_ == address(0)) revert ZeroAddress();
        if (manager_.code.length == 0) revert NotAContract(manager_);
        if (initialHandler == address(0)) revert ZeroAddress();
        if (initialHandler.code.length == 0) revert NotAContract(initialHandler);
        iManager = ICustomCCIPManager(manager_);
        handler = ICustomCCIPMessageHandler(initialHandler);
        emit HandlerConfigured(initialHandler);
    }

    // -------------------------------------------------------------------------
    // Configuration
    // -------------------------------------------------------------------------

    /// @notice Allows or blocks a source chain. Owner only.
    function allowlistSourceChain(uint64 sourceChainSelector, bool allowed) external onlyOwner {
        if (sourceChainSelector == 0) revert InvalidChainSelector(sourceChainSelector);
        _allowedSourceChains[sourceChainSelector] = allowed;
        emit SourceChainAllowlisted(sourceChainSelector, allowed);
    }

    /// @notice Allows or blocks a sender contract on a source chain. Owner only.
    /// @dev The source chain must be allowed first. Removing a chain fails closed for all its senders.
    function allowlistSender(uint64 sourceChainSelector, address sender, bool allowed) external onlyOwner {
        if (sourceChainSelector == 0) revert InvalidChainSelector(sourceChainSelector);
        if (sender == address(0)) revert ZeroAddress();
        if (allowed && !_allowedSourceChains[sourceChainSelector]) revert SourceChainNotAllowed(sourceChainSelector);
        _allowedSenders[sourceChainSelector][sender] = allowed;
        emit SenderAllowlisted(sourceChainSelector, sender, allowed);
    }

    /// @notice Replaces the trusted message handler. Owner only.
    function setHandler(address newHandler) external onlyOwner {
        if (newHandler == address(0)) revert ZeroAddress();
        if (newHandler.code.length == 0) revert NotAContract(newHandler);
        handler = ICustomCCIPMessageHandler(newHandler);
        emit HandlerConfigured(newHandler);
    }

    /// @notice Pauses message processing. Owner only. Tokens are not accepted while paused.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes message processing. Owner only.
    function unpause() external onlyOwner {
        _unpause();
    }

    // -------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------

    /// @notice Returns the processing status and the record of one CCIP message.
    function getMessageStatus(bytes32 messageId)
        external
        view
        returns (MessageStatus status, NexoraStructs.InboundRecord memory record)
    {
        return (_messageStatus[messageId], _messageRecords[messageId]);
    }

    function isSourceChainAllowed(uint64 sourceChainSelector) external view returns (bool) {
        return _allowedSourceChains[sourceChainSelector];
    }

    function isSenderAllowed(uint64 sourceChainSelector, address sender) external view returns (bool) {
        return _allowedSenders[sourceChainSelector][sender];
    }

    // -------------------------------------------------------------------------
    // CCIP entry point
    // -------------------------------------------------------------------------

    /// @notice Processes one message delivered by the official CCIP Router.
    /// @dev Router-only through the parent contract's onlyRouter modifier.
    function _ccipReceive(Client.Any2EVMMessage memory message) internal override nonReentrant whenNotPaused {
        if (message.messageId == bytes32(0)) revert InvalidMessageId();
        if (address(handler) == address(0)) revert HandlerNotConfigured();
        if (message.sender.length != 32) revert InvalidSenderEncoding(message.sender.length);

        uint64 sourceChainSelector = message.sourceChainSelector;
        address sourceSender = abi.decode(message.sender, (address));
        if (sourceSender == address(0)) revert InvalidMessageSender();
        if (!_allowedSourceChains[sourceChainSelector]) revert SourceChainNotAllowed(sourceChainSelector);
        if (!_allowedSenders[sourceChainSelector][sourceSender]) {
            revert SenderNotAllowed(sourceChainSelector, sourceSender);
        }
        if (_messageStatus[message.messageId] != MessageStatus.NONE) {
            revert MessageAlreadyProcessed(message.messageId);
        }

        if (message.destTokenAmounts.length > 0) {
            // Strict path: a failure reverts the whole delivery, so tokens can never be
            // split from the protocol state. CCIP keeps the message retryable.
            (address recipient, uint8 messageType, bytes32 payloadHash) = handler.processMessage(
                message.messageId, sourceChainSelector, sourceSender, message.data, message.destTokenAmounts
            );
            for (uint256 i = 0; i < message.destTokenAmounts.length; ++i) {
                Client.EVMTokenAmount memory tokenAmount = message.destTokenAmounts[i];
                IERC20(tokenAmount.token).safeTransfer(recipient, tokenAmount.amount);
            }
            _finalise(message.messageId, sourceChainSelector, sourceSender, recipient, messageType, payloadHash);
            emit MessageReceived(
                message.messageId,
                sourceChainSelector,
                sourceSender,
                messageType,
                recipient,
                message.destTokenAmounts.length,
                payloadHash
            );
        } else {
            // Lenient path: nothing of value is at risk, so record a failure instead of
            // reverting and leaving the message unprocessed forever.
            try handler.processMessage(
                message.messageId, sourceChainSelector, sourceSender, message.data, message.destTokenAmounts
            ) returns (
                address recipient, uint8 messageType, bytes32 payloadHash
            ) {
                _finalise(message.messageId, sourceChainSelector, sourceSender, recipient, messageType, payloadHash);
                emit MessageReceived(
                    message.messageId, sourceChainSelector, sourceSender, messageType, recipient, 0, payloadHash
                );
            } catch (bytes memory reason) {
                _messageStatus[message.messageId] = MessageStatus.FAILED;
                emit MessageRejected(message.messageId, sourceChainSelector, sourceSender, reason);
            }
        }
    }

    function _finalise(
        bytes32 messageId,
        uint64 sourceChainSelector,
        address sourceSender,
        address recipient,
        uint8 messageType,
        bytes32 payloadHash
    ) private {
        _messageStatus[messageId] = MessageStatus.PROCESSED;
        _messageRecords[messageId] = NexoraStructs.InboundRecord({
            sourceChainSelector: sourceChainSelector,
            sender: sourceSender,
            recipient: recipient,
            messageType: messageType,
            timestamp: block.timestamp,
            payloadHash: payloadHash
        });
    }
}
