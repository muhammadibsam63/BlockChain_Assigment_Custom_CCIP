// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title ICustomCCIPManager
/// @notice Read interface of the central Nexora protocol configuration.
interface ICustomCCIPManager {
    function isChainEnabled(uint64 chainSelector) external view returns (bool);

    function getRemoteSender(uint64 chainSelector) external view returns (address);

    function getRemoteReceiver(uint64 chainSelector) external view returns (address);

    function isTokenSupported(address token) external view returns (bool);

    function getRemoteToken(address localToken, uint64 destinationChainSelector) external view returns (address);

    function isOperator(address account) external view returns (bool);
}
