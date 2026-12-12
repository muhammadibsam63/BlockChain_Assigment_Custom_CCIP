// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IRouterClient} from "@chainlink/contracts-ccip/src/v0.8/ccip/interfaces/IRouterClient.sol";
import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {ICustomCCIPManager} from "./interfaces/ICustomCCIPManager.sol";
import {NexoraCodec} from "./libraries/NexoraCodec.sol";
import {NexoraConstants} from "./libraries/NexoraConstants.sol";
import {NexoraStructs} from "./structs/NexoraStructs.sol";

/// @title CustomCCIPSender
/// @notice Source-chain entry point of the Nexora Custom CCIP protocol.
/// @dev The sender never talks to the destination chain directly. It builds a
///      Nexora payload, wraps it in an official Chainlink Client.EVM2AnyMessage,
///      pays the CCIP fee and calls the official CCIP Router.
///
///      Security model:
///        - only allowlisted destinations can be used,
///        - the destination receiver must be a contract,
///        - the manager must also have the lane enabled (two independent gates),
///        - tokens must be supported by the manager,
///        - fees are measured with router.getFee immediately before sending,
///        - native overpayment is refunded, LINK payment is capped by maxFee,
///        - a reentrancy guard and a pause switch are present.
contract CustomCCIPSender is Ownable, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Official Chainlink CCIP Router on this chain.
    IRouterClient public immutable iRouter;

    /// @notice Central protocol configuration.
    ICustomCCIPManager public immutable iManager;

    /// @notice LINK token used when a lane pays fees in LINK.
    IERC20 public immutable iLinkToken;

    /// @notice CCIP chain selector of this chain. Not the EVM chain id.
    uint64 public immutable iSourceChainSelector;

    /// @notice Per-destination transport configuration.
    mapping(uint64 => NexoraStructs.DestinationConfig) private _destinations;

    /// @notice Outbound message tracking by CCIP message id.
    mapping(bytes32 => NexoraStructs.OutboundMessage) private _outboundMessages;

    /// @notice Number of messages accepted by the router.
    uint256 public totalMessagesSent;

    uint64[] private _destinationSelectors;

    error ZeroAddress();
    error InvalidChainSelector(uint64 chainSelector);
    error DestinationNotAllowed(uint64 chainSelector);
    error DestinationReceiverNotSet(uint64 chainSelector);
    error DestinationReceiverNotContract(address receiver);
    error ChainNotSupportedByRouter(uint64 chainSelector);
    error UnsupportedFeeToken(address feeToken);
    error WrongFeeToken(address expected, address provided);
    error UnexpectedNativeValue(uint256 value);
    error InsufficientFee(uint256 provided, uint256 required);
    error FeeExceedsMax(uint256 fee, uint256 maxFee);
    error TokenNotSupported(address token);
    error InvalidTokenAmount();
    error InvalidRecipient();
    error ApplicationDataTooLarge(uint256 length);
    error InvalidGasLimit(uint256 gasLimit);
    error EmptyMessage();
    error RefundFailed(address to, uint256 amount);

    event MessageSent(
        bytes32 indexed messageId,
        uint64 indexed destinationChainSelector,
        address indexed receiver,
        uint8 messageType,
        address token,
        uint256 tokenAmount,
        address feeToken,
        uint256 feePaid,
        bytes32 payloadHash
    );
    event DestinationChainConfigured(uint64 indexed chainSelector, bool enabled);
    event DestinationReceiverConfigured(uint64 indexed chainSelector, address indexed receiver);
    event DestinationFeeTokenConfigured(uint64 indexed chainSelector, address indexed feeToken);
    event DestinationGasLimitConfigured(uint64 indexed chainSelector, uint256 gasLimit);
    event NativeFeeRefunded(address indexed payer, uint256 amount);

    /// @param router_ Official CCIP Router address for this chain.
    /// @param manager_ Nexora configuration contract.
    /// @param linkToken_ LINK token on this chain. Must be a contract.
    /// @param sourceChainSelector_ CCIP chain selector of this chain.
    /// @param initialOwner Owner of destination configuration.
    constructor(
        address router_,
        address manager_,
        address linkToken_,
        uint64 sourceChainSelector_,
        address initialOwner
    ) Ownable(initialOwner) {
        if (router_ == address(0) || manager_ == address(0) || linkToken_ == address(0)) {
            revert ZeroAddress();
        }
        if (sourceChainSelector_ == 0) revert InvalidChainSelector(sourceChainSelector_);
        if (router_.code.length == 0) revert ZeroAddress();
        if (manager_.code.length == 0) revert ZeroAddress();
        if (linkToken_.code.length == 0) revert ZeroAddress();

        iRouter = IRouterClient(router_);
        iManager = ICustomCCIPManager(manager_);
        iLinkToken = IERC20(linkToken_);
        iSourceChainSelector = sourceChainSelector_;
    }

    // -------------------------------------------------------------------------
    // Configuration
    // -------------------------------------------------------------------------

    /// @notice Enables or disables a destination chain for this sender.
    /// @dev A destination can only be enabled after its receiver is set.
    function setDestinationChain(uint64 chainSelector, bool enabled) external onlyOwner {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (enabled && _destinations[chainSelector].receiver == address(0)) {
            revert DestinationReceiverNotSet(chainSelector);
        }
        if (enabled && _destinations[chainSelector].gasLimit == 0) {
            _destinations[chainSelector].gasLimit = 250_000;
        }
        _destinations[chainSelector].enabled = enabled;
        if (enabled && !_isTrackedDestination(chainSelector)) _destinationSelectors.push(chainSelector);
        emit DestinationChainConfigured(chainSelector, enabled);
    }

    /// @notice Sets the trusted receiver contract on the destination chain.
    function setDestinationReceiver(uint64 chainSelector, address receiver) external onlyOwner {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (receiver == address(0)) revert ZeroAddress();
        if (receiver.code.length == 0) revert DestinationReceiverNotContract(receiver);
        _destinations[chainSelector].receiver = receiver;
        emit DestinationReceiverConfigured(chainSelector, receiver);
    }

    /// @notice Sets the fee token for a lane. address(0) means the native gas token.
    function setDestinationFeeToken(uint64 chainSelector, address feeToken) external onlyOwner {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (feeToken != address(0) && feeToken != address(iLinkToken)) revert UnsupportedFeeToken(feeToken);
        _destinations[chainSelector].feeToken = feeToken;
        emit DestinationFeeTokenConfigured(chainSelector, feeToken);
    }

    /// @notice Sets the gas limit the destination executor gives to _ccipReceive.
    function setDestinationGasLimit(uint64 chainSelector, uint256 gasLimit) external onlyOwner {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (
            gasLimit < NexoraConstants.MIN_DESTINATION_GAS_LIMIT || gasLimit > NexoraConstants.MAX_DESTINATION_GAS_LIMIT
        ) {
            revert InvalidGasLimit(gasLimit);
        }
        _destinations[chainSelector].gasLimit = gasLimit;
        emit DestinationGasLimitConfigured(chainSelector, gasLimit);
    }

    /// @notice Stops all outbound messages. Owner only.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes outbound messages. Owner only.
    function unpause() external onlyOwner {
        _unpause();
    }

    // -------------------------------------------------------------------------
    // Sending: native fee
    // -------------------------------------------------------------------------

    /// @notice Sends an application message and pays the CCIP fee in the native gas token.
    function sendMessage(uint64 destinationChainSelector, bytes calldata data)
        external
        payable
        returns (bytes32 messageId)
    {
        return _send(
            NexoraStructs.SendRequest({
                destinationChainSelector: destinationChainSelector,
                messageType: NexoraConstants.TYPE_MESSAGE,
                token: address(0),
                tokenAmount: 0,
                recipient: _destinations[destinationChainSelector].receiver,
                applicationData: data,
                payWithLink: false,
                maxFee: 0
            })
        );
    }

    /// @notice Sends an application command and pays the CCIP fee in the native gas token.
    function sendCommand(uint64 destinationChainSelector, bytes1 commandId, bytes calldata commandData)
        external
        payable
        returns (bytes32 messageId)
    {
        return _send(
            NexoraStructs.SendRequest({
                destinationChainSelector: destinationChainSelector,
                messageType: NexoraConstants.TYPE_COMMAND,
                token: address(0),
                tokenAmount: 0,
                recipient: _destinations[destinationChainSelector].receiver,
                applicationData: abi.encode(commandId, commandData),
                payWithLink: false,
                maxFee: 0
            })
        );
    }

    /// @notice Sends tokens with optional application data, fee in the native gas token.
    function sendToken(
        uint64 destinationChainSelector,
        address token,
        uint256 amount,
        address recipient,
        bytes calldata data
    ) external payable returns (bytes32 messageId) {
        return _send(
            NexoraStructs.SendRequest({
                destinationChainSelector: destinationChainSelector,
                messageType: NexoraConstants.TYPE_TOKEN_TRANSFER,
                token: token,
                tokenAmount: amount,
                recipient: recipient,
                applicationData: data,
                payWithLink: false,
                maxFee: 0
            })
        );
    }

    // -------------------------------------------------------------------------
    // Sending: LINK fee
    // -------------------------------------------------------------------------

    /// @notice Sends an application message and pays the CCIP fee in LINK.
    /// @param maxFee Highest LINK fee the caller accepts. Protects against fee spikes.
    function sendMessageWithLink(uint64 destinationChainSelector, bytes calldata data, uint256 maxFee)
        external
        returns (bytes32 messageId)
    {
        return _send(
            NexoraStructs.SendRequest({
                destinationChainSelector: destinationChainSelector,
                messageType: NexoraConstants.TYPE_MESSAGE,
                token: address(0),
                tokenAmount: 0,
                recipient: _destinations[destinationChainSelector].receiver,
                applicationData: data,
                payWithLink: true,
                maxFee: maxFee
            })
        );
    }

    /// @notice Sends an application command and pays the CCIP fee in LINK.
    function sendCommandWithLink(
        uint64 destinationChainSelector,
        bytes1 commandId,
        bytes calldata commandData,
        uint256 maxFee
    ) external returns (bytes32 messageId) {
        return _send(
            NexoraStructs.SendRequest({
                destinationChainSelector: destinationChainSelector,
                messageType: NexoraConstants.TYPE_COMMAND,
                token: address(0),
                tokenAmount: 0,
                recipient: _destinations[destinationChainSelector].receiver,
                applicationData: abi.encode(commandId, commandData),
                payWithLink: true,
                maxFee: maxFee
            })
        );
    }

    /// @notice Sends tokens with optional application data, fee in LINK.
    function sendTokenWithLink(
        uint64 destinationChainSelector,
        address token,
        uint256 amount,
        address recipient,
        bytes calldata data,
        uint256 maxFee
    ) external returns (bytes32 messageId) {
        return _send(
            NexoraStructs.SendRequest({
                destinationChainSelector: destinationChainSelector,
                messageType: NexoraConstants.TYPE_TOKEN_TRANSFER,
                token: token,
                tokenAmount: amount,
                recipient: recipient,
                applicationData: data,
                payWithLink: true,
                maxFee: maxFee
            })
        );
    }

    // -------------------------------------------------------------------------
    // Fee estimation
    // -------------------------------------------------------------------------

    /// @notice Fee for a plain message, in the fee token configured for the lane.
    function getFee(uint64 destinationChainSelector, bytes calldata data) external view returns (uint256) {
        NexoraStructs.DestinationConfig memory cfg = _requireDestination(destinationChainSelector);
        return _quote(destinationChainSelector, cfg, address(0), 0, cfg.receiver, data, cfg.feeToken);
    }

    /// @notice Fee for a plain message, in an explicit fee token.
    function getFee(uint64 destinationChainSelector, bytes calldata data, address feeToken)
        external
        view
        returns (uint256)
    {
        NexoraStructs.DestinationConfig memory cfg = _requireDestination(destinationChainSelector);
        _requireFeeToken(cfg, feeToken);
        return _quote(destinationChainSelector, cfg, address(0), 0, cfg.receiver, data, feeToken);
    }

    /// @notice Fee for a token transfer, in an explicit fee token.
    function getTokenFee(
        uint64 destinationChainSelector,
        address token,
        uint256 amount,
        address recipient,
        bytes calldata data,
        address feeToken
    ) external view returns (uint256) {
        NexoraStructs.DestinationConfig memory cfg = _requireDestination(destinationChainSelector);
        _requireFeeToken(cfg, feeToken);
        if (!iManager.isTokenSupported(token)) revert TokenNotSupported(token);
        return _quote(destinationChainSelector, cfg, token, amount, recipient, data, feeToken);
    }

    // -------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------

    function getDestinationConfig(uint64 chainSelector) external view returns (NexoraStructs.DestinationConfig memory) {
        return _destinations[chainSelector];
    }

    function getOutboundMessage(bytes32 messageId) external view returns (NexoraStructs.OutboundMessage memory) {
        return _outboundMessages[messageId];
    }

    function getDestinationSelectors() external view returns (uint64[] memory) {
        return _destinationSelectors;
    }

    // -------------------------------------------------------------------------
    // Internals
    // -------------------------------------------------------------------------

    function _send(NexoraStructs.SendRequest memory request)
        private
        nonReentrant
        whenNotPaused
        returns (bytes32 messageId)
    {
        NexoraStructs.DestinationConfig memory cfg = _requireDestination(request.destinationChainSelector);

        if (request.recipient == address(0)) revert InvalidRecipient();
        if (request.applicationData.length == 0) revert EmptyMessage();
        if (request.applicationData.length > NexoraConstants.MAX_APPLICATION_DATA) {
            revert ApplicationDataTooLarge(request.applicationData.length);
        }
        if (request.messageType == NexoraConstants.TYPE_TOKEN_TRANSFER) {
            if (request.token == address(0) || request.tokenAmount == 0) revert InvalidTokenAmount();
            if (!iManager.isTokenSupported(request.token)) revert TokenNotSupported(request.token);
        } else if (request.token != address(0) || request.tokenAmount != 0) {
            revert InvalidTokenAmount();
        }

        address feeToken = request.payWithLink ? address(iLinkToken) : address(0);
        _requireFeeToken(cfg, feeToken);
        if (request.payWithLink && msg.value != 0) revert UnexpectedNativeValue(msg.value);

        bytes memory payload = _encodePayload(request);
        Client.EVM2AnyMessage memory ccipMessage =
            _buildCcipMessage(cfg, request.token, request.tokenAmount, payload, feeToken);
        uint256 fee = iRouter.getFee(request.destinationChainSelector, ccipMessage);

        _takeTokens(request);
        messageId = _payFeeAndSend(request, ccipMessage, fee);
        _clearTokenAllowance(request);

        _outboundMessages[messageId] = NexoraStructs.OutboundMessage({
            destinationChainSelector: request.destinationChainSelector,
            receiver: cfg.receiver,
            messageType: request.messageType,
            token: request.token,
            tokenAmount: request.tokenAmount,
            feePaid: fee,
            feeToken: feeToken,
            timestamp: block.timestamp,
            payloadHash: keccak256(payload),
            exists: true
        });
        unchecked {
            ++totalMessagesSent;
        }

        emit MessageSent(
            messageId,
            request.destinationChainSelector,
            cfg.receiver,
            request.messageType,
            request.token,
            request.tokenAmount,
            feeToken,
            fee,
            keccak256(payload)
        );
    }

    function _encodePayload(NexoraStructs.SendRequest memory request) private view returns (bytes memory) {
        return NexoraCodec.encode(
            NexoraStructs.NexoraMessage({
                protocolId: NexoraConstants.PROTOCOL_ID,
                protocolVersion: NexoraConstants.PROTOCOL_VERSION,
                messageType: request.messageType,
                sourceChainSelector: iSourceChainSelector,
                sender: address(this),
                recipient: request.recipient,
                token: request.token,
                tokenAmount: request.tokenAmount,
                applicationData: request.applicationData
            })
        );
    }

    /// @dev Charges the caller, calls the router and clears every allowance.
    function _payFeeAndSend(
        NexoraStructs.SendRequest memory request,
        Client.EVM2AnyMessage memory ccipMessage,
        uint256 fee
    ) private returns (bytes32 messageId) {
        if (request.payWithLink) {
            if (fee > request.maxFee) revert FeeExceedsMax(fee, request.maxFee);
            iLinkToken.safeTransferFrom(msg.sender, address(this), fee);
            iLinkToken.forceApprove(address(iRouter), fee);
            messageId = iRouter.ccipSend(request.destinationChainSelector, ccipMessage);
            iLinkToken.forceApprove(address(iRouter), 0);
        } else {
            if (msg.value < fee) revert InsufficientFee(msg.value, fee);
            messageId = iRouter.ccipSend{value: fee}(request.destinationChainSelector, ccipMessage);
            uint256 refund = msg.value - fee;
            if (refund > 0) {
                (bool ok,) = payable(msg.sender).call{value: refund}("");
                if (!ok) revert RefundFailed(msg.sender, refund);
                emit NativeFeeRefunded(msg.sender, refund);
            }
        }
    }

    /// @dev Moves the bridged token from the caller to this contract and approves the router.
    ///      CCIP pulls the tokens from this contract when it accepts the message.
    function _takeTokens(NexoraStructs.SendRequest memory request) private {
        if (request.token == address(0)) return;
        IERC20(request.token).safeTransferFrom(msg.sender, address(this), request.tokenAmount);
        IERC20(request.token).forceApprove(address(iRouter), request.tokenAmount);
    }

    /// @dev Clears any allowance a non-standard token may have left behind.
    function _clearTokenAllowance(NexoraStructs.SendRequest memory request) private {
        if (request.token == address(0)) return;
        IERC20(request.token).forceApprove(address(iRouter), 0);
    }

    function _requireDestination(uint64 chainSelector)
        private
        view
        returns (NexoraStructs.DestinationConfig memory cfg)
    {
        cfg = _destinations[chainSelector];
        if (!cfg.enabled) revert DestinationNotAllowed(chainSelector);
        if (cfg.receiver == address(0)) revert DestinationReceiverNotSet(chainSelector);
        if (cfg.gasLimit == 0) revert InvalidGasLimit(0);
        if (!iManager.isChainEnabled(chainSelector)) revert DestinationNotAllowed(chainSelector);
        if (!iRouter.isChainSupported(chainSelector)) revert ChainNotSupportedByRouter(chainSelector);

        address managerReceiver = iManager.getRemoteReceiver(chainSelector);
        if (managerReceiver != address(0) && managerReceiver != cfg.receiver) {
            revert DestinationReceiverNotSet(chainSelector);
        }
    }

    function _requireFeeToken(NexoraStructs.DestinationConfig memory cfg, address feeToken) private pure {
        if (cfg.feeToken != feeToken) revert WrongFeeToken(cfg.feeToken, feeToken);
    }

    function _quote(
        uint64 destinationChainSelector,
        NexoraStructs.DestinationConfig memory cfg,
        address token,
        uint256 tokenAmount,
        address recipient,
        bytes memory applicationData,
        address feeToken
    ) private view returns (uint256) {
        bytes memory payload = NexoraCodec.encode(
            NexoraStructs.NexoraMessage({
                protocolId: NexoraConstants.PROTOCOL_ID,
                protocolVersion: NexoraConstants.PROTOCOL_VERSION,
                messageType: token == address(0) ? NexoraConstants.TYPE_MESSAGE : NexoraConstants.TYPE_TOKEN_TRANSFER,
                sourceChainSelector: iSourceChainSelector,
                sender: address(this),
                recipient: recipient,
                token: token,
                tokenAmount: tokenAmount,
                applicationData: applicationData
            })
        );
        return iRouter.getFee(destinationChainSelector, _buildCcipMessage(cfg, token, tokenAmount, payload, feeToken));
    }

    function _buildCcipMessage(
        NexoraStructs.DestinationConfig memory cfg,
        address token,
        uint256 tokenAmount,
        bytes memory payload,
        address feeToken
    ) private pure returns (Client.EVM2AnyMessage memory) {
        Client.EVMTokenAmount[] memory tokenAmounts = new Client.EVMTokenAmount[](token == address(0) ? 0 : 1);
        if (token != address(0)) {
            tokenAmounts[0] = Client.EVMTokenAmount({token: token, amount: tokenAmount});
        }
        return Client.EVM2AnyMessage({
            receiver: abi.encode(cfg.receiver),
            data: payload,
            tokenAmounts: tokenAmounts,
            feeToken: feeToken,
            extraArgs: Client._argsToBytes(Client.EVMExtraArgsV1({gasLimit: cfg.gasLimit}))
        });
    }

    function _isTrackedDestination(uint64 chainSelector) private view returns (bool) {
        uint256 length = _destinationSelectors.length;
        for (uint256 i = 0; i < length; ++i) {
            if (_destinationSelectors[i] == chainSelector) return true;
        }
        return false;
    }
}
