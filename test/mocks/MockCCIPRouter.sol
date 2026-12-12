// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IRouterClient} from "@chainlink/contracts-ccip/src/v0.8/ccip/interfaces/IRouterClient.sol";
import {IAny2EVMMessageReceiver} from "@chainlink/contracts-ccip/src/v0.8/ccip/interfaces/IAny2EVMMessageReceiver.sol";
import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title MockCCIPRouter
/// @notice Local test double for the official Chainlink CCIP Router.
/// @dev It implements the real IRouterClient interface, records the message, pulls the
///      fee and the bridged tokens, and can deliver a message to a receiver on demand.
///      It is not a simulator of Chainlink infrastructure: it proves our contract
///      encoding, fee handling and receiver authentication, nothing more.
contract MockCCIPRouter is IRouterClient {
    using SafeERC20 for IERC20;

    struct SentMessage {
        uint64 destinationChainSelector;
        bytes receiver;
        bytes data;
        address feeToken;
        uint256 feePaid;
        Client.EVMTokenAmount[] tokenAmounts;
    }

    uint256 private _fee;
    mapping(uint64 => bool) private _supportedChains;
    SentMessage private _lastSent;

    bytes32 public lastMessageId;
    uint256 public sendCount;

    error ChainNotSupported(uint64 chainSelector);
    error FeeNotPaid(uint256 required, uint256 provided);
    error UnexpectedValue();

    function setFee(uint256 newFee) external {
        _fee = newFee;
    }

    function setChainSupported(uint64 chainSelector, bool supported) external {
        _supportedChains[chainSelector] = supported;
    }

    function isChainSupported(uint64 chainSelector) external view returns (bool supported) {
        return _supportedChains[chainSelector];
    }

    function getFee(uint64 destinationChainSelector, Client.EVM2AnyMessage memory) external view returns (uint256 fee) {
        if (!_supportedChains[destinationChainSelector]) revert ChainNotSupported(destinationChainSelector);
        return _fee;
    }

    function ccipSend(uint64 destinationChainSelector, Client.EVM2AnyMessage calldata message)
        external
        payable
        returns (bytes32)
    {
        if (!_supportedChains[destinationChainSelector]) revert ChainNotSupported(destinationChainSelector);

        if (message.feeToken == address(0)) {
            if (msg.value < _fee) revert FeeNotPaid(_fee, msg.value);
        } else {
            if (msg.value != 0) revert UnexpectedValue();
            IERC20(message.feeToken).safeTransferFrom(msg.sender, address(this), _fee);
        }

        for (uint256 i = 0; i < message.tokenAmounts.length; ++i) {
            Client.EVMTokenAmount calldata tokenAmount = message.tokenAmounts[i];
            IERC20(tokenAmount.token).safeTransferFrom(msg.sender, address(this), tokenAmount.amount);
        }

        bytes32 messageId = keccak256(abi.encode(destinationChainSelector, message.data, sendCount, address(this)));
        lastMessageId = messageId;
        unchecked {
            ++sendCount;
        }

        _lastSent.destinationChainSelector = destinationChainSelector;
        _lastSent.receiver = message.receiver;
        _lastSent.data = message.data;
        _lastSent.feeToken = message.feeToken;
        _lastSent.feePaid = _fee;
        delete _lastSent.tokenAmounts;
        for (uint256 i = 0; i < message.tokenAmounts.length; ++i) {
            _lastSent.tokenAmounts.push(message.tokenAmounts[i]);
        }

        return messageId;
    }

    /// @notice Delivers a message to a receiver, as the CCIP OffRamp would.
    /// @dev Moves the attached tokens from this mock router to the receiver first.
    function deliver(address receiver, Client.Any2EVMMessage calldata message) external {
        for (uint256 i = 0; i < message.destTokenAmounts.length; ++i) {
            Client.EVMTokenAmount calldata tokenAmount = message.destTokenAmounts[i];
            IERC20(tokenAmount.token).safeTransfer(receiver, tokenAmount.amount);
        }
        IAny2EVMMessageReceiver(receiver).ccipReceive(message);
    }

    function getLastSent() external view returns (SentMessage memory) {
        return _lastSent;
    }

    function getFeeConfig() external view returns (uint256) {
        return _fee;
    }
}
