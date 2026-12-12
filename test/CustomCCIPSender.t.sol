// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IRouterClient} from "@chainlink/contracts-ccip/src/v0.8/ccip/interfaces/IRouterClient.sol";

import {CustomCCIPSender} from "../src/CustomCCIPSender.sol";
import {CustomCCIPManager} from "../src/CustomCCIPManager.sol";
import {NexoraConstants} from "../src/libraries/NexoraConstants.sol";
import {NexoraStructs} from "../src/structs/NexoraStructs.sol";

import {NexoraTestBase} from "./mocks/NexoraTestBase.sol";
import {MockCCIPRouter} from "./mocks/MockCCIPRouter.sol";

contract CustomCCIPSenderTest is NexoraTestBase {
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

    // -------------------------------------------------------------------------
    // Deployment and configuration
    // -------------------------------------------------------------------------

    function test_DeploymentSetsOfficialRouterAndManager() public view {
        assertEq(address(sender.iRouter()), address(router));
        assertEq(address(sender.iManager()), address(manager));
        assertEq(address(sender.iLinkToken()), address(link));
        assertEq(sender.iSourceChainSelector(), SOURCE_CHAIN_SELECTOR);
        assertEq(sender.owner(), address(this));
    }

    function test_DeploymentRevertsOnZeroRouter() public {
        vm.expectRevert(CustomCCIPSender.ZeroAddress.selector);
        new CustomCCIPSender(address(0), address(manager), address(link), SOURCE_CHAIN_SELECTOR, address(this));
    }

    function test_DeploymentRevertsOnZeroSelector() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.InvalidChainSelector.selector, uint64(0)));
        new CustomCCIPSender(address(router), address(manager), address(link), 0, address(this));
    }

    function test_SetDestinationReceiverOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        sender.setDestinationReceiver(DEST_CHAIN_SELECTOR, address(receiver));
    }

    function test_SetDestinationReceiverRejectsEOA() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.DestinationReceiverNotContract.selector, alice));
        sender.setDestinationReceiver(DEST_CHAIN_SELECTOR, alice);
    }

    function test_SetDestinationChainRequiresReceiver() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.DestinationReceiverNotSet.selector, uint64(42)));
        sender.setDestinationChain(42, true);
    }

    function test_SetDestinationChainTracksSelectorOnce() public {
        sender.setDestinationChain(DEST_CHAIN_SELECTOR, true);
        sender.setDestinationChain(DEST_CHAIN_SELECTOR, true);
        uint64[] memory selectors = sender.getDestinationSelectors();
        assertEq(selectors.length, 1);
        assertEq(selectors[0], DEST_CHAIN_SELECTOR);
    }

    function test_SetDestinationFeeTokenRejectsUnknownToken() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.UnsupportedFeeToken.selector, alice));
        sender.setDestinationFeeToken(DEST_CHAIN_SELECTOR, alice);
    }

    function test_SetDestinationGasLimitBounds() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.InvalidGasLimit.selector, uint256(1)));
        sender.setDestinationGasLimit(DEST_CHAIN_SELECTOR, 1);

        sender.setDestinationGasLimit(DEST_CHAIN_SELECTOR, 500_000);
        assertEq(sender.getDestinationConfig(DEST_CHAIN_SELECTOR).gasLimit, 500_000);
    }

    // -------------------------------------------------------------------------
    // Message creation
    // -------------------------------------------------------------------------

    function test_SendMessageStoresTrackingAndEmits() public {
        uint256 balanceBefore = alice.balance;

        vm.expectEmit(false, true, true, false, address(sender));
        emit MessageSent(
            bytes32(0), DEST_CHAIN_SELECTOR, address(receiver), 1, address(0), 0, address(0), ROUTER_FEE, bytes32(0)
        );

        vm.prank(alice);
        bytes32 messageId = sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "hello nexora");

        NexoraStructs.OutboundMessage memory record = sender.getOutboundMessage(messageId);
        assertTrue(record.exists);
        assertEq(record.destinationChainSelector, DEST_CHAIN_SELECTOR);
        assertEq(record.receiver, address(receiver));
        assertEq(record.messageType, NexoraConstants.TYPE_MESSAGE);
        assertEq(record.feePaid, ROUTER_FEE);
        assertEq(record.feeToken, address(0));
        assertEq(sender.totalMessagesSent(), 1);
        assertEq(alice.balance, balanceBefore - ROUTER_FEE);
    }

    function test_SendMessageBuildsValidCustomPayload() public {
        vm.prank(alice);
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "payload");

        MockCCIPRouter.SentMessage memory sent = router.getLastSent();
        assertEq(sent.destinationChainSelector, DEST_CHAIN_SELECTOR);
        assertEq(sent.tokenAmounts.length, 0);
        assertEq(abi.decode(sent.receiver, (address)), address(receiver));

        NexoraStructs.NexoraMessage memory message = abi.decode(sent.data, (NexoraStructs.NexoraMessage));
        assertEq(message.protocolId, NexoraConstants.PROTOCOL_ID);
        assertEq(message.protocolVersion, NexoraConstants.PROTOCOL_VERSION);
        assertEq(message.messageType, NexoraConstants.TYPE_MESSAGE);
        assertEq(message.sourceChainSelector, SOURCE_CHAIN_SELECTOR);
        assertEq(message.sender, address(sender));
        assertEq(message.recipient, address(receiver));
        assertEq(message.token, address(0));
        assertEq(message.tokenAmount, 0);
        assertEq(message.applicationData, bytes("payload"));
    }

    function test_SendCommandEncodesCommandPayload() public {
        vm.prank(alice);
        sender.sendCommand{value: 1 ether}(
            DEST_CHAIN_SELECTOR, NexoraConstants.COMMAND_RECORD, abi.encode(bytes32("k"), bytes32("v"))
        );

        NexoraStructs.NexoraMessage memory message =
            abi.decode(router.getLastSent().data, (NexoraStructs.NexoraMessage));
        assertEq(message.messageType, NexoraConstants.TYPE_COMMAND);

        (bytes1 commandId, bytes memory commandData) = abi.decode(message.applicationData, (bytes1, bytes));
        assertEq(commandId, NexoraConstants.COMMAND_RECORD);
        (bytes32 key, bytes32 value) = abi.decode(commandData, (bytes32, bytes32));
        assertEq(key, bytes32("k"));
        assertEq(value, bytes32("v"));
    }

    function test_SendMessageRevertsOnEmptyData() public {
        vm.prank(alice);
        vm.expectRevert(CustomCCIPSender.EmptyMessage.selector);
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "");
    }

    function test_SendMessageRevertsWhenPaused() public {
        sender.pause();
        vm.prank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "x");
    }

    function test_SendMessageRevertsWhenDestinationDisabled() public {
        sender.setDestinationChain(DEST_CHAIN_SELECTOR, false);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.DestinationNotAllowed.selector, DEST_CHAIN_SELECTOR));
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "x");
    }

    function test_SendMessageRevertsWhenManagerChainDisabled() public {
        manager.setChainEnabled(DEST_CHAIN_SELECTOR, false);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.DestinationNotAllowed.selector, DEST_CHAIN_SELECTOR));
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "x");
    }

    function test_SendMessageRevertsOnReceiverDrift() public {
        sender.setDestinationReceiver(DEST_CHAIN_SELECTOR, address(handler));
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(CustomCCIPSender.DestinationReceiverNotSet.selector, DEST_CHAIN_SELECTOR)
        );
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "x");
    }

    function test_SendMessageRevertsWhenRouterDoesNotSupportChain() public {
        router.setChainSupported(DEST_CHAIN_SELECTOR, false);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(CustomCCIPSender.ChainNotSupportedByRouter.selector, DEST_CHAIN_SELECTOR)
        );
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "x");
    }

    // -------------------------------------------------------------------------
    // Fees
    // -------------------------------------------------------------------------

    function test_GetFeeReturnsRouterQuote() public view {
        assertEq(sender.getFee(DEST_CHAIN_SELECTOR, "hello"), ROUTER_FEE);
        assertEq(sender.getFee(DEST_CHAIN_SELECTOR, "hello", address(0)), ROUTER_FEE);
    }

    function test_GetFeeRevertsOnWrongFeeToken() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.WrongFeeToken.selector, address(0), address(link)));
        sender.getFee(DEST_CHAIN_SELECTOR, "hello", address(link));
    }

    function test_SendMessageRevertsWhenFeeNotPaid() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.InsufficientFee.selector, 0.001 ether, ROUTER_FEE));
        sender.sendMessage{value: 0.001 ether}(DEST_CHAIN_SELECTOR, "x");
    }

    function test_SendMessageRefundsExcessNativeFee() public {
        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        sender.sendMessage{value: 2 ether}(DEST_CHAIN_SELECTOR, "x");
        assertEq(alice.balance, balanceBefore - ROUTER_FEE);
        assertEq(address(sender).balance, 0);
    }

    function test_SendMessageWithLinkPullsLinkFee() public {
        sender.setDestinationFeeToken(DEST_CHAIN_SELECTOR, address(link));

        vm.startPrank(alice);
        link.approve(address(sender), ROUTER_FEE);
        bytes32 messageId = sender.sendMessageWithLink(DEST_CHAIN_SELECTOR, "paid in link", ROUTER_FEE);
        vm.stopPrank();

        assertEq(link.balanceOf(address(router)), ROUTER_FEE);
        assertEq(link.allowance(address(sender), address(router)), 0);

        NexoraStructs.OutboundMessage memory record = sender.getOutboundMessage(messageId);
        assertEq(record.feeToken, address(link));
        assertEq(record.feePaid, ROUTER_FEE);
    }

    function test_SendMessageWithLinkRevertsAboveMaxFee() public {
        sender.setDestinationFeeToken(DEST_CHAIN_SELECTOR, address(link));

        vm.startPrank(alice);
        link.approve(address(sender), 1 ether);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.FeeExceedsMax.selector, ROUTER_FEE, ROUTER_FEE - 1));
        sender.sendMessageWithLink(DEST_CHAIN_SELECTOR, "x", ROUTER_FEE - 1);
        vm.stopPrank();
    }

    function test_SendMessageWithLinkRevertsOnNativeLane() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.WrongFeeToken.selector, address(0), address(link)));
        sender.sendMessageWithLink(DEST_CHAIN_SELECTOR, "x", ROUTER_FEE);
    }

    function test_SendMessageRevertsOnLinkLane() public {
        sender.setDestinationFeeToken(DEST_CHAIN_SELECTOR, address(link));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.WrongFeeToken.selector, address(link), address(0)));
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "x");
    }

    // -------------------------------------------------------------------------
    // Token transfers
    // -------------------------------------------------------------------------

    function test_SendTokenTransfersTokensToRouter() public {
        vm.startPrank(alice);
        bridgedToken.approve(address(sender), 100 ether);
        sender.sendToken{value: 1 ether}(DEST_CHAIN_SELECTOR, address(bridgedToken), 100 ether, bob, "gift");
        vm.stopPrank();

        assertEq(bridgedToken.balanceOf(address(router)), 100 ether);
        assertEq(bridgedToken.balanceOf(alice), 1_000_000 ether - 100 ether);
        assertEq(bridgedToken.allowance(address(sender), address(router)), 0);

        MockCCIPRouter.SentMessage memory sent = router.getLastSent();
        assertEq(sent.tokenAmounts.length, 1);
        assertEq(sent.tokenAmounts[0].token, address(bridgedToken));
        assertEq(sent.tokenAmounts[0].amount, 100 ether);

        NexoraStructs.NexoraMessage memory message = abi.decode(sent.data, (NexoraStructs.NexoraMessage));
        assertEq(message.messageType, NexoraConstants.TYPE_TOKEN_TRANSFER);
        assertEq(message.recipient, bob);
        assertEq(message.tokenAmount, 100 ether);
    }

    function test_SendTokenRevertsForUnsupportedToken() public {
        manager.setSupportedToken(address(bridgedToken), false);

        vm.startPrank(alice);
        bridgedToken.approve(address(sender), 1 ether);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.TokenNotSupported.selector, address(bridgedToken)));
        sender.sendToken{value: 1 ether}(DEST_CHAIN_SELECTOR, address(bridgedToken), 1 ether, bob, "x");
        vm.stopPrank();
    }

    function test_SendTokenRevertsOnZeroAmount() public {
        vm.prank(alice);
        vm.expectRevert(CustomCCIPSender.InvalidTokenAmount.selector);
        sender.sendToken{value: 1 ether}(DEST_CHAIN_SELECTOR, address(bridgedToken), 0, bob, "x");
    }

    function test_SendTokenRevertsOnZeroRecipient() public {
        vm.prank(alice);
        vm.expectRevert(CustomCCIPSender.InvalidRecipient.selector);
        sender.sendToken{value: 1 ether}(DEST_CHAIN_SELECTOR, address(bridgedToken), 1 ether, address(0), "x");
    }

    function test_GetTokenFeeReturnsQuote() public view {
        assertEq(
            sender.getTokenFee(DEST_CHAIN_SELECTOR, address(bridgedToken), 1 ether, bob, "x", address(0)), ROUTER_FEE
        );
    }

    // -------------------------------------------------------------------------
    // Fuzz
    // -------------------------------------------------------------------------

    function testFuzz_SendMessagePaysExactFee(uint96 feeSeed, bytes calldata data) public {
        uint256 fee = bound(uint256(feeSeed), 0, 1 ether);
        vm.assume(data.length > 0 && data.length <= NexoraConstants.MAX_APPLICATION_DATA);
        router.setFee(fee);

        uint256 value = fee + 0.5 ether;
        vm.deal(alice, value);
        vm.prank(alice);
        bytes32 messageId = sender.sendMessage{value: value}(DEST_CHAIN_SELECTOR, data);

        assertEq(alice.balance, 0.5 ether);
        assertEq(sender.getOutboundMessage(messageId).feePaid, fee);
        assertEq(sender.getOutboundMessage(messageId).payloadHash, keccak256(router.getLastSent().data));
    }

    function testFuzz_UnknownDestinationAlwaysReverts(uint64 chainSelector) public {
        vm.assume(chainSelector != DEST_CHAIN_SELECTOR && chainSelector != 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPSender.DestinationNotAllowed.selector, chainSelector));
        sender.sendMessage{value: 1 ether}(chainSelector, "x");
    }
}
