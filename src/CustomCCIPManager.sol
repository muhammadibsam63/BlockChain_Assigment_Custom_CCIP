// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ICustomCCIPManager} from "./interfaces/ICustomCCIPManager.sol";

/// @title CustomCCIPManager
/// @notice Central configuration and registry for the Nexora Custom CCIP protocol.
/// @dev The manager stores no funds and executes no messages. It is the single
///      source of truth for:
///        - which remote chains are enabled,
///        - which sender and receiver contracts this protocol trusts on each chain,
///        - which tokens are allowed to travel over CCIP,
///        - which accounts are operators.
///
///      Owners configure security-critical values. Operators can only change
///      low-risk values: chain enablement and token support.
contract CustomCCIPManager is Ownable, ICustomCCIPManager {
    struct ChainConfig {
        bool enabled;
        address remoteSender;
        address remoteReceiver;
    }

    /// @notice chainSelector => configuration of the remote side of the lane.
    mapping(uint64 => ChainConfig) private _chains;

    /// @notice Local token => true when the token is allowed in a CCIP transfer.
    mapping(address => bool) private _supportedTokens;

    /// @notice Local token => destination chain selector => remote token address.
    mapping(address => mapping(uint64 => address)) private _remoteTokens;

    /// @notice Accounts allowed to change low-risk configuration.
    mapping(address => bool) private _operators;

    uint64[] private _chainSelectors;
    address[] private _tokenList;

    error ZeroAddress();
    error InvalidChainSelector(uint64 chainSelector);
    error ChainNotSupported(uint64 chainSelector);
    error TokenNotSupported(address token);
    error NotOperator(address account);
    error RemoteReceiverNotConfigured(uint64 chainSelector);
    error InvalidRemoteToken();

    event ChainEnabled(uint64 indexed chainSelector, bool enabled);
    event RemoteSenderConfigured(uint64 indexed chainSelector, address indexed remoteSender);
    event RemoteReceiverConfigured(uint64 indexed chainSelector, address indexed remoteReceiver);
    event ChainRegistered(uint64 indexed chainSelector, address remoteSender, address remoteReceiver);
    event TokenSupportUpdated(address indexed token, bool supported);
    event RemoteTokenConfigured(
        address indexed localToken, uint64 indexed destinationChainSelector, address remoteToken
    );
    event OperatorUpdated(address indexed operator, bool allowed);

    constructor(address initialOwner) Ownable(initialOwner) {}

    // -------------------------------------------------------------------------
    // Modifiers
    // -------------------------------------------------------------------------

    modifier onlyOperator() {
        if (msg.sender != owner() && !_operators[msg.sender]) revert NotOperator(msg.sender);
        _;
    }

    // -------------------------------------------------------------------------
    // Chain configuration
    // -------------------------------------------------------------------------

    /// @notice Registers a lane and sets both trusted remote contracts in one call.
    function registerChain(uint64 chainSelector, address remoteSender, address remoteReceiver) external onlyOwner {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (remoteSender == address(0) || remoteReceiver == address(0)) revert ZeroAddress();

        if (_chains[chainSelector].remoteSender == address(0)) {
            _chainSelectors.push(chainSelector);
        }
        _chains[chainSelector] =
            ChainConfig({enabled: true, remoteSender: remoteSender, remoteReceiver: remoteReceiver});
        emit ChainRegistered(chainSelector, remoteSender, remoteReceiver);
        emit RemoteSenderConfigured(chainSelector, remoteSender);
        emit RemoteReceiverConfigured(chainSelector, remoteReceiver);
        emit ChainEnabled(chainSelector, true);
    }

    /// @notice Turns a lane on or off. Owner or operator.
    function setChainEnabled(uint64 chainSelector, bool enabled) external onlyOperator {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (_chains[chainSelector].remoteSender == address(0)) revert ChainNotSupported(chainSelector);
        if (enabled && _chains[chainSelector].remoteReceiver == address(0)) {
            revert RemoteReceiverNotConfigured(chainSelector);
        }
        _chains[chainSelector].enabled = enabled;
        emit ChainEnabled(chainSelector, enabled);
    }

    /// @notice Sets the trusted sender contract on the remote chain. Owner only.
    function setRemoteSender(uint64 chainSelector, address remoteSender) external onlyOwner {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (remoteSender == address(0)) revert ZeroAddress();
        if (_chains[chainSelector].remoteSender == address(0)) {
            _chainSelectors.push(chainSelector);
            emit ChainRegistered(chainSelector, remoteSender, _chains[chainSelector].remoteReceiver);
        }
        _chains[chainSelector].remoteSender = remoteSender;
        emit RemoteSenderConfigured(chainSelector, remoteSender);
    }

    /// @notice Sets the trusted receiver contract on the remote chain. Owner only.
    function setRemoteReceiver(uint64 chainSelector, address remoteReceiver) external onlyOwner {
        if (chainSelector == 0) revert InvalidChainSelector(chainSelector);
        if (remoteReceiver == address(0)) revert ZeroAddress();
        if (_chains[chainSelector].remoteSender == address(0)) revert ChainNotSupported(chainSelector);
        _chains[chainSelector].remoteReceiver = remoteReceiver;
        emit RemoteReceiverConfigured(chainSelector, remoteReceiver);
    }

    // -------------------------------------------------------------------------
    // Token configuration
    // -------------------------------------------------------------------------

    /// @notice Allows or blocks a local token in CCIP transfers. Owner or operator.
    function setSupportedToken(address token, bool supported) external onlyOperator {
        if (token == address(0)) revert ZeroAddress();
        if (supported && !_supportedTokens[token]) {
            _tokenList.push(token);
        }
        _supportedTokens[token] = supported;
        emit TokenSupportUpdated(token, supported);
    }

    /// @notice Maps a local token to its address on a destination chain.
    function setRemoteToken(address localToken, uint64 destinationChainSelector, address remoteToken)
        external
        onlyOperator
    {
        if (localToken == address(0) || remoteToken == address(0)) revert ZeroAddress();
        if (destinationChainSelector == 0) revert InvalidChainSelector(destinationChainSelector);
        if (!_supportedTokens[localToken]) revert TokenNotSupported(localToken);
        _remoteTokens[localToken][destinationChainSelector] = remoteToken;
        emit RemoteTokenConfigured(localToken, destinationChainSelector, remoteToken);
    }

    // -------------------------------------------------------------------------
    // Operators
    // -------------------------------------------------------------------------

    /// @notice Grants or revokes operator rights. Owner only.
    function setOperator(address operator, bool allowed) external onlyOwner {
        if (operator == address(0)) revert ZeroAddress();
        _operators[operator] = allowed;
        emit OperatorUpdated(operator, allowed);
    }

    // -------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------

    function isChainEnabled(uint64 chainSelector) external view returns (bool) {
        return _chains[chainSelector].enabled;
    }

    function getRemoteSender(uint64 chainSelector) external view returns (address) {
        return _chains[chainSelector].remoteSender;
    }

    function getRemoteReceiver(uint64 chainSelector) external view returns (address) {
        return _chains[chainSelector].remoteReceiver;
    }

    function getChainConfig(uint64 chainSelector) external view returns (ChainConfig memory) {
        return _chains[chainSelector];
    }

    function isTokenSupported(address token) external view returns (bool) {
        return _supportedTokens[token];
    }

    function getRemoteToken(address localToken, uint64 destinationChainSelector) external view returns (address) {
        return _remoteTokens[localToken][destinationChainSelector];
    }

    function isOperator(address account) external view returns (bool) {
        return account == owner() || _operators[account];
    }

    function getConfiguredChains() external view returns (uint64[] memory) {
        return _chainSelectors;
    }

    function getSupportedTokens() external view returns (address[] memory) {
        return _tokenList;
    }
}
