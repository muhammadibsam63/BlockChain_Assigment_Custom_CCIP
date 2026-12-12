// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {CCIPReceiver} from "@chainlink/contracts-ccip/src/v0.8/ccip/applications/CCIPReceiver.sol";
import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";

import {CustomCCIPReceiver} from "../src/CustomCCIPReceiver.sol";
import {CustomCCIPSender} from "../src/CustomCCIPSender.sol";
import {CustomCCIPMessageHandler} from "../src/CustomCCIPMessageHandler.sol";
import {NexoraConstants} from "../src/libraries/NexoraConstants.sol";
import {NexoraStructs} from "../src/structs/NexoraStructs.sol";

import {NexoraTestBase} from "./mocks/NexoraTestBase.sol";

contract CustomCCIPReceiverTest is NexoraTestBase {
    bytes32 internal constant MESSAGE_ID = keccak256("message-1");

    // -------------------------------------------------------------------------
    // Valid delivery
    // -------------------------------------------------------------------------

    function test_ValidMessageIsProcessed() public {
        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("hello"));

        (CustomCCIPReceiver.MessageStatus status, NexoraStructs.InboundRecord memory record) =
            receiver.getMessageStatus(MESSAGE_ID);

        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.PROCESSED));
        assertEq(record.sourceChainSelector, SOURCE_CHAIN_SELECTOR);
        assertEq(record.sender, address(sender));
        assertEq(record.recipient, address(receiver));
        assertEq(record.messageType, NexoraConstants.TYPE_MESSAGE);
        assertTrue(handler.isMessageProcessed(MESSAGE_ID));
    }

    function test_ValidMessageThroughSender() public {
        vm.prank(alice);
        sender.sendMessage{value: 1 ether}(DEST_CHAIN_SELECTOR, "end to end");

        bytes32 messageId = _deliverLastSent();

        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(messageId);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.PROCESSED));
    }

    function test_MessageEmitsReceivedEvent() public {
        bytes memory payload = _plainPayload("hello");

        vm.expectEmit(true, true, true, false, address(receiver));
        emit CustomCCIPReceiver.MessageReceived(
            MESSAGE_ID,
            SOURCE_CHAIN_SELECTOR,
            address(sender),
            NexoraConstants.TYPE_MESSAGE,
            address(receiver),
            0,
            keccak256(payload)
        );

        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload);
    }

    // -------------------------------------------------------------------------
    // Authentication
    // -------------------------------------------------------------------------

    function test_OnlyRouterCanCallCcipReceive() public {
        Client.Any2EVMMessage memory message = Client.Any2EVMMessage({
            messageId: MESSAGE_ID,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: abi.encode(address(sender)),
            data: _plainPayload("hello"),
            destTokenAmounts: _emptyTokens()
        });

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CCIPReceiver.InvalidRouter.selector, alice));
        receiver.ccipReceive(message);
    }

    function test_InvalidSourceChainIsRejected() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPReceiver.SourceChainNotAllowed.selector, DEST_CHAIN_SELECTOR));
        _deliver(MESSAGE_ID, DEST_CHAIN_SELECTOR, address(sender), _plainPayload("hello"));
    }

    function test_InvalidSenderIsRejected() public {
        vm.expectRevert(
            abi.encodeWithSelector(CustomCCIPReceiver.SenderNotAllowed.selector, SOURCE_CHAIN_SELECTOR, address(0xBAD))
        );
        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(0xBAD), _plainPayload("hello"));
    }

    function test_RemovedSourceChainFailsClosed() public {
        receiver.allowlistSourceChain(SOURCE_CHAIN_SELECTOR, false);
        vm.expectRevert(
            abi.encodeWithSelector(CustomCCIPReceiver.SourceChainNotAllowed.selector, SOURCE_CHAIN_SELECTOR)
        );
        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("hello"));
    }

    function test_DuplicateMessageIdIsRejected() public {
        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("hello"));

        vm.expectRevert(abi.encodeWithSelector(CustomCCIPReceiver.MessageAlreadyProcessed.selector, MESSAGE_ID));
        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("hello"));
    }

    function test_ZeroMessageIdIsRejected() public {
        vm.expectRevert(CustomCCIPReceiver.InvalidMessageId.selector);
        _deliver(bytes32(0), SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("hello"));
    }

    function test_InvalidSenderEncodingIsRejected() public {
        Client.Any2EVMMessage memory message = Client.Any2EVMMessage({
            messageId: MESSAGE_ID,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: hex"1234",
            data: _plainPayload("hello"),
            destTokenAmounts: _emptyTokens()
        });

        vm.expectRevert(abi.encodeWithSelector(CustomCCIPReceiver.InvalidSenderEncoding.selector, uint256(2)));
        router.deliver(address(receiver), message);
    }

    // -------------------------------------------------------------------------
    // Payload validation
    // -------------------------------------------------------------------------

    function test_MalformedPayloadIsRejectedSafely() public {
        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), hex"1234");

        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(MESSAGE_ID);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.FAILED));
        assertFalse(handler.isMessageProcessed(MESSAGE_ID));
    }

    function test_UnsupportedMessageTypeIsRejectedSafely() public {
        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: NexoraConstants.PROTOCOL_ID,
            protocolVersion: NexoraConstants.PROTOCOL_VERSION,
            messageType: 9,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: address(sender),
            recipient: address(receiver),
            token: address(0),
            tokenAmount: 0,
            applicationData: "x"
        });

        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _encode(message));

        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(MESSAGE_ID);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.FAILED));
    }

    function test_PayloadChainMismatchIsRejectedSafely() public {
        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: NexoraConstants.PROTOCOL_ID,
            protocolVersion: NexoraConstants.PROTOCOL_VERSION,
            messageType: NexoraConstants.TYPE_MESSAGE,
            sourceChainSelector: DEST_CHAIN_SELECTOR,
            sender: address(sender),
            recipient: address(receiver),
            token: address(0),
            tokenAmount: 0,
            applicationData: "x"
        });

        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _encode(message));
        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(MESSAGE_ID);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.FAILED));
    }

    function test_PayloadSenderMismatchIsRejectedSafely() public {
        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: NexoraConstants.PROTOCOL_ID,
            protocolVersion: NexoraConstants.PROTOCOL_VERSION,
            messageType: NexoraConstants.TYPE_MESSAGE,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: bob,
            recipient: address(receiver),
            token: address(0),
            tokenAmount: 0,
            applicationData: "x"
        });

        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _encode(message));
        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(MESSAGE_ID);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.FAILED));
    }

    function test_WrongRecipientForProtocolMessageIsRejectedSafely() public {
        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: NexoraConstants.PROTOCOL_ID,
            protocolVersion: NexoraConstants.PROTOCOL_VERSION,
            messageType: NexoraConstants.TYPE_MESSAGE,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: address(sender),
            recipient: bob,
            token: address(0),
            tokenAmount: 0,
            applicationData: "x"
        });

        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _encode(message));
        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(MESSAGE_ID);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.FAILED));
    }

    function test_UnknownMessageStatusIsNone() public view {
        (CustomCCIPReceiver.MessageStatus status, NexoraStructs.InboundRecord memory record) =
            receiver.getMessageStatus(keccak256("unknown"));
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.NONE));
        assertEq(record.sender, address(0));
    }

    // -------------------------------------------------------------------------
    // Token reception
    // -------------------------------------------------------------------------

    function test_TokenIsForwardedToRecipient() public {
        vm.startPrank(alice);
        bridgedToken.approve(address(sender), 50 ether);
        sender.sendToken{value: 1 ether}(DEST_CHAIN_SELECTOR, address(bridgedToken), 50 ether, bob, "gift");
        vm.stopPrank();

        bytes32 messageId = _deliverLastSent();

        assertEq(bridgedToken.balanceOf(bob), 50 ether);
        assertEq(bridgedToken.balanceOf(address(receiver)), 0);
        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(messageId);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.PROCESSED));
    }

    function test_TokenAmountMismatchRevertsWholeDelivery() public {
        bridgedToken.mint(address(router), 10 ether);

        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: NexoraConstants.PROTOCOL_ID,
            protocolVersion: NexoraConstants.PROTOCOL_VERSION,
            messageType: NexoraConstants.TYPE_TOKEN_TRANSFER,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: address(sender),
            recipient: bob,
            token: address(bridgedToken),
            tokenAmount: 10 ether,
            applicationData: "x"
        });

        Client.Any2EVMMessage memory ccipMessage = Client.Any2EVMMessage({
            messageId: MESSAGE_ID,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: abi.encode(address(sender)),
            data: _encode(message),
            destTokenAmounts: _oneToken(address(bridgedToken), 9 ether)
        });

        vm.expectRevert();
        router.deliver(address(receiver), ccipMessage);

        (CustomCCIPReceiver.MessageStatus status,) = receiver.getMessageStatus(MESSAGE_ID);
        assertEq(uint8(status), uint8(CustomCCIPReceiver.MessageStatus.NONE));
    }

    function test_UnsupportedTokenRevertsTokenDelivery() public {
        bridgedToken.mint(address(router), 10 ether);
        manager.setSupportedToken(address(bridgedToken), false);

        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: NexoraConstants.PROTOCOL_ID,
            protocolVersion: NexoraConstants.PROTOCOL_VERSION,
            messageType: NexoraConstants.TYPE_TOKEN_TRANSFER,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: address(sender),
            recipient: bob,
            token: address(bridgedToken),
            tokenAmount: 10 ether,
            applicationData: "x"
        });

        Client.Any2EVMMessage memory ccipMessage = Client.Any2EVMMessage({
            messageId: MESSAGE_ID,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: abi.encode(address(sender)),
            data: _encode(message),
            destTokenAmounts: _oneToken(address(bridgedToken), 10 ether)
        });

        vm.expectRevert(
            abi.encodeWithSelector(CustomCCIPMessageHandler.TokenNotSupported.selector, address(bridgedToken))
        );
        router.deliver(address(receiver), ccipMessage);
    }

    // -------------------------------------------------------------------------
    // Administration
    // -------------------------------------------------------------------------

    function test_PausedReceiverRejectsDelivery() public {
        receiver.pause();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        _deliver(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("hello"));
    }

    function test_AllowlistFunctionsAreOwnerOnly() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        receiver.allowlistSourceChain(42, true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        receiver.allowlistSender(SOURCE_CHAIN_SELECTOR, bob, true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        receiver.setHandler(address(handler));
        vm.stopPrank();
    }

    function test_AllowlistSenderRequiresAllowedChain() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPReceiver.SourceChainNotAllowed.selector, uint64(77)));
        receiver.allowlistSender(77, bob, true);
    }

    function test_HandlerCanBeReplacedAndRejectsZero() public {
        receiver.setHandler(address(receiver));
        assertEq(address(receiver.handler()), address(receiver));

        vm.expectRevert(CustomCCIPReceiver.ZeroAddress.selector);
        receiver.setHandler(address(0));
    }

    function test_GetRouterIsTheOfficialRouter() public view {
        assertEq(receiver.getRouter(), address(router));
    }

    // -------------------------------------------------------------------------
    // Fuzz
    // -------------------------------------------------------------------------

    function testFuzz_UnknownSourceChainIsAlwaysRejected(uint64 chainSelector) public {
        vm.assume(chainSelector != SOURCE_CHAIN_SELECTOR && chainSelector != 0);

        vm.expectRevert(abi.encodeWithSelector(CustomCCIPReceiver.SourceChainNotAllowed.selector, chainSelector));
        _deliver(MESSAGE_ID, chainSelector, address(sender), _plainPayload("x"));
    }

    function testFuzz_MessageIdIsSingleUse(bytes32 messageId) public {
        vm.assume(messageId != bytes32(0));

        _deliver(messageId, SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("x"));

        vm.expectRevert(abi.encodeWithSelector(CustomCCIPReceiver.MessageAlreadyProcessed.selector, messageId));
        _deliver(messageId, SOURCE_CHAIN_SELECTOR, address(sender), _plainPayload("x"));
    }
}
