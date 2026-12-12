// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {ERC20Pausable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title CustomCrossChainToken
/// @notice Nexora CrossChain Token (NXCT), the ERC20 asset of the protocol.
/// @dev This contract is a normal, capped, pausable ERC20. It does not move itself
///      across chains and it does not call CCIP.
///
///      CCIP token transfers are executed by the CCIP Router and by a token pool
///      that Chainlink (or the token issuer) registers for this token. Bridging a
///      brand new token therefore needs an extra, off-chain step: deploy the token
///      on both chains, register it in the Token Admin Registry, and attach a
///      lock-and-mint or burn-and-mint pool to every lane. Until that is done,
///      CustomCCIPSender can only carry messages, not NXCT.
contract CustomCrossChainToken is ERC20, ERC20Burnable, ERC20Pausable, Ownable {
    /// @notice Hard cap on total supply. Immutable, so it can never be raised.
    uint256 public immutable iMaxSupply;

    error ZeroAddress();
    error ZeroAmount();
    error MaxSupplyExceeded(uint256 requested, uint256 available);
    error InvalidMaxSupply();

    /// @param initialSupply Amount minted to `initialOwner` at deployment.
    /// @param maxSupply_ Hard supply cap, must be >= initialSupply.
    /// @param initialOwner Owner of mint, pause and unpause rights.
    constructor(uint256 initialSupply, uint256 maxSupply_, address initialOwner)
        ERC20("Nexora CrossChain Token", "NXCT")
        Ownable(initialOwner)
    {
        if (maxSupply_ == 0 || maxSupply_ < initialSupply) revert InvalidMaxSupply();
        iMaxSupply = maxSupply_;
        if (initialSupply > 0) _mint(initialOwner, initialSupply);
    }

    /// @notice ERC20 metadata decimals. Fixed at 18.
    function decimals() public pure override returns (uint8) {
        return 18;
    }

    /// @notice Mints new tokens. Owner only, and never above iMaxSupply.
    function mint(address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        uint256 available = iMaxSupply - totalSupply();
        if (amount > available) revert MaxSupplyExceeded(amount, available);
        _mint(to, amount);
    }

    /// @notice Pauses all token movement. Owner only. Use only in an emergency.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes token movement. Owner only.
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @dev Resolve the ERC20 and ERC20Pausable override chain.
    function _update(address from, address to, uint256 value) internal override(ERC20, ERC20Pausable) {
        super._update(from, to, value);
    }
}
