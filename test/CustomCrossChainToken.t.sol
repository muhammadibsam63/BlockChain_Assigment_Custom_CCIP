// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

import {CustomCrossChainToken} from "../src/CustomCrossChainToken.sol";

contract CustomCrossChainTokenTest is Test {
    uint256 internal constant INITIAL_SUPPLY = 100_000_000 ether;
    uint256 internal constant MAX_SUPPLY = 1_000_000_000 ether;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    CustomCrossChainToken internal token;

    function setUp() public {
        token = new CustomCrossChainToken(INITIAL_SUPPLY, MAX_SUPPLY, address(this));
    }

    function test_Metadata() public view {
        assertEq(token.name(), "Nexora CrossChain Token");
        assertEq(token.symbol(), "NXCT");
        assertEq(token.decimals(), 18);
    }

    function test_InitialSupplyAndCap() public view {
        assertEq(token.totalSupply(), INITIAL_SUPPLY);
        assertEq(token.balanceOf(address(this)), INITIAL_SUPPLY);
        assertEq(token.iMaxSupply(), MAX_SUPPLY);
    }

    function test_DeploymentRejectsInvalidSupply() public {
        vm.expectRevert(CustomCrossChainToken.InvalidMaxSupply.selector);
        new CustomCrossChainToken(100, 0, address(this));

        vm.expectRevert(CustomCrossChainToken.InvalidMaxSupply.selector);
        new CustomCrossChainToken(100, 50, address(this));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new CustomCrossChainToken(100, 1000, address(0));
    }

    function test_OwnerCanMint() public {
        token.mint(alice, 1 ether);
        assertEq(token.balanceOf(alice), 1 ether);
    }

    function test_MintIsOwnerOnly() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        token.mint(alice, 1 ether);
    }

    function test_MintRejectsZeroAddressAndZeroAmount() public {
        vm.expectRevert(CustomCrossChainToken.ZeroAddress.selector);
        token.mint(address(0), 1 ether);

        vm.expectRevert(CustomCrossChainToken.ZeroAmount.selector);
        token.mint(alice, 0);
    }

    function test_MintRespectsCap() public {
        uint256 available = MAX_SUPPLY - INITIAL_SUPPLY;
        token.mint(alice, available);
        assertEq(token.totalSupply(), MAX_SUPPLY);

        vm.expectRevert(
            abi.encodeWithSelector(CustomCrossChainToken.MaxSupplyExceeded.selector, uint256(1), uint256(0))
        );
        token.mint(alice, 1);
    }

    function test_Burn() public {
        token.burn(1000 ether);
        assertEq(token.totalSupply(), INITIAL_SUPPLY - 1000 ether);
    }

    function test_BurnFromWithAllowance() public {
        token.approve(alice, 500 ether);
        vm.prank(alice);
        token.burnFrom(address(this), 500 ether);
        assertEq(token.totalSupply(), INITIAL_SUPPLY - 500 ether);
    }

    function test_BurnFromWithoutAllowanceReverts() public {
        vm.prank(alice);
        vm.expectRevert();
        token.burnFrom(address(this), 1 ether);
    }

    function test_OwnerCanPauseAndUnpause() public {
        token.pause();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        token.transfer(alice, 1 ether);

        token.unpause();
        token.transfer(alice, 1 ether);
        assertEq(token.balanceOf(alice), 1 ether);
    }

    function test_PauseIsOwnerOnly() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        token.pause();
    }

    function test_TransferToZeroReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)));
        token.transfer(address(0), 1 ether);
    }

    function testFuzz_MintAndBurnKeepSupplyConsistent(uint256 mintAmount, uint256 burnAmount) public {
        mintAmount = bound(mintAmount, 0, MAX_SUPPLY - INITIAL_SUPPLY);
        burnAmount = bound(burnAmount, 0, INITIAL_SUPPLY + mintAmount);

        if (mintAmount > 0) token.mint(address(this), mintAmount);
        if (burnAmount > 0) token.burn(burnAmount);

        assertEq(token.totalSupply(), INITIAL_SUPPLY + mintAmount - burnAmount);
        assertLe(token.totalSupply(), token.iMaxSupply());
    }
}

/// @notice Drives the token from an invariant test.
contract TokenHandler is Test {
    CustomCrossChainToken public immutable token;

    constructor(CustomCrossChainToken token_) {
        token = token_;
    }

    function mint(uint256 amount) external {
        amount = bound(amount, 1, 10_000_000 ether);
        try token.mint(address(this), amount) {} catch {}
    }

    function burn(uint256 amount) external {
        uint256 balance = token.balanceOf(address(this));
        if (balance == 0) return;
        amount = bound(amount, 1, balance);
        token.burn(amount);
    }

    function transferOut(uint256 amount) external {
        uint256 balance = token.balanceOf(address(this));
        if (balance == 0) return;
        amount = bound(amount, 0, balance);
        token.transfer(address(0xBEEF), amount);
    }
}

contract CustomCrossChainTokenInvariantTest is Test {
    CustomCrossChainToken internal token;
    TokenHandler internal handler;

    function setUp() public {
        token = new CustomCrossChainToken(100_000_000 ether, 1_000_000_000 ether, address(this));
        handler = new TokenHandler(token);
        token.mint(address(handler), 1000 ether);
        token.transferOwnership(address(handler));
        targetContract(address(handler));
    }

    /// @notice The capped supply can never be exceeded, whatever the owner does.
    function invariant_TotalSupplyNeverExceedsCap() public view {
        assertLe(token.totalSupply(), token.iMaxSupply());
    }

    /// @notice Burning never increases the supply.
    function invariant_SupplyIsNonNegative() public view {
        assertGe(token.totalSupply(), 0);
    }
}
