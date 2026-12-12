// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {CustomCCIPManager} from "../src/CustomCCIPManager.sol";
import {NexoraTestBase} from "./mocks/NexoraTestBase.sol";

contract CustomCCIPManagerTest is NexoraTestBase {
    event ChainRegistered(uint64 indexed chainSelector, address remoteSender, address remoteReceiver);
    event OperatorUpdated(address indexed operator, bool allowed);

    // -------------------------------------------------------------------------
    // Chain configuration
    // -------------------------------------------------------------------------

    function test_RegisterChainStoresConfiguration() public {
        uint64 selector = 1234;
        manager.registerChain(selector, address(sender), address(receiver));

        assertTrue(manager.isChainEnabled(selector));
        assertEq(manager.getRemoteSender(selector), address(sender));
        assertEq(manager.getRemoteReceiver(selector), address(receiver));

        CustomCCIPManager.ChainConfig memory cfg = manager.getChainConfig(selector);
        assertTrue(cfg.enabled);
        assertEq(cfg.remoteReceiver, address(receiver));
    }

    function test_RegisterChainEmitsAndTracksSelector() public {
        uint64 selector = 4321;

        vm.expectEmit(true, false, false, true, address(manager));
        emit ChainRegistered(selector, address(sender), address(receiver));
        manager.registerChain(selector, address(sender), address(receiver));

        uint64[] memory chains = manager.getConfiguredChains();
        assertEq(chains.length, 2);
        assertEq(chains[1], selector);
    }

    function test_RegisterChainRejectsZeroSelectorAndZeroAddresses() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPManager.InvalidChainSelector.selector, uint64(0)));
        manager.registerChain(0, address(sender), address(receiver));

        vm.expectRevert(CustomCCIPManager.ZeroAddress.selector);
        manager.registerChain(99, address(0), address(receiver));
    }

    function test_DisableAndEnableChain() public {
        manager.setChainEnabled(DEST_CHAIN_SELECTOR, false);
        assertFalse(manager.isChainEnabled(DEST_CHAIN_SELECTOR));

        manager.setChainEnabled(DEST_CHAIN_SELECTOR, true);
        assertTrue(manager.isChainEnabled(DEST_CHAIN_SELECTOR));
    }

    function test_SetChainEnabledRejectsUnknownChain() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPManager.ChainNotSupported.selector, uint64(555)));
        manager.setChainEnabled(555, true);
    }

    function test_SetRemoteReceiverRequiresRegisteredChain() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPManager.ChainNotSupported.selector, uint64(555)));
        manager.setRemoteReceiver(555, address(receiver));
    }

    function test_SetRemoteSenderRegistersChain() public {
        uint64 selector = 777;
        manager.setRemoteSender(selector, address(sender));
        assertEq(manager.getRemoteSender(selector), address(sender));
        assertFalse(manager.isChainEnabled(selector));
    }

    // -------------------------------------------------------------------------
    // Token configuration
    // -------------------------------------------------------------------------

    function test_TokenSupportAndRemoteToken() public {
        manager.setSupportedToken(address(nxct), true);
        assertTrue(manager.isTokenSupported(address(nxct)));

        manager.setRemoteToken(address(nxct), DEST_CHAIN_SELECTOR, address(nxct));
        assertEq(manager.getRemoteToken(address(nxct), DEST_CHAIN_SELECTOR), address(nxct));

        address[] memory tokens = manager.getSupportedTokens();
        assertEq(tokens.length, 2);
        assertEq(tokens[1], address(nxct));
    }

    function test_TokenSupportCanBeRevoked() public {
        manager.setSupportedToken(address(bridgedToken), false);
        assertFalse(manager.isTokenSupported(address(bridgedToken)));
    }

    function test_SetRemoteTokenRequiresSupportedToken() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPManager.TokenNotSupported.selector, address(nxct)));
        manager.setRemoteToken(address(nxct), DEST_CHAIN_SELECTOR, address(nxct));
    }

    function test_SetRemoteTokenRejectsZeroAddresses() public {
        vm.expectRevert(CustomCCIPManager.ZeroAddress.selector);
        manager.setRemoteToken(address(bridgedToken), DEST_CHAIN_SELECTOR, address(0));
    }

    // -------------------------------------------------------------------------
    // Operators and access control
    // -------------------------------------------------------------------------

    function test_OwnerCanAddAndRemoveOperator() public {
        assertFalse(manager.isOperator(alice));

        vm.expectEmit(true, false, false, true, address(manager));
        emit OperatorUpdated(alice, true);
        manager.setOperator(alice, true);
        assertTrue(manager.isOperator(alice));

        manager.setOperator(alice, false);
        assertFalse(manager.isOperator(alice));
    }

    function test_OperatorCanEnableChainButNotSetRemoteSender() public {
        manager.setOperator(alice, true);

        vm.startPrank(alice);
        manager.setChainEnabled(DEST_CHAIN_SELECTOR, false);
        assertFalse(manager.isChainEnabled(DEST_CHAIN_SELECTOR));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        manager.setRemoteSender(DEST_CHAIN_SELECTOR, bob);
        vm.stopPrank();
    }

    function test_OperatorCanAddTokenButNotOperators() public {
        manager.setOperator(alice, true);

        vm.startPrank(alice);
        manager.setSupportedToken(address(nxct), true);
        assertTrue(manager.isTokenSupported(address(nxct)));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        manager.setOperator(bob, true);
        vm.stopPrank();
    }

    function test_UnauthorizedUserCannotConfigure() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPManager.NotOperator.selector, alice));
        manager.setChainEnabled(DEST_CHAIN_SELECTOR, false);

        vm.expectRevert(abi.encodeWithSelector(CustomCCIPManager.NotOperator.selector, alice));
        manager.setSupportedToken(address(nxct), true);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        manager.registerChain(99, address(sender), address(receiver));
        vm.stopPrank();
    }

    function test_SetOperatorRejectsZeroAddress() public {
        vm.expectRevert(CustomCCIPManager.ZeroAddress.selector);
        manager.setOperator(address(0), true);
    }

    // -------------------------------------------------------------------------
    // Fuzz
    // -------------------------------------------------------------------------

    function testFuzz_ChainConfigurationRoundTrip(uint64 selector, address remoteSender) public {
        vm.assume(selector != 0 && selector != DEST_CHAIN_SELECTOR);
        vm.assume(remoteSender != address(0));

        manager.registerChain(selector, remoteSender, address(receiver));
        assertTrue(manager.isChainEnabled(selector));
        assertEq(manager.getRemoteSender(selector), remoteSender);

        manager.setChainEnabled(selector, false);
        assertFalse(manager.isChainEnabled(selector));
        assertEq(manager.getRemoteReceiver(selector), address(receiver));
    }
}
