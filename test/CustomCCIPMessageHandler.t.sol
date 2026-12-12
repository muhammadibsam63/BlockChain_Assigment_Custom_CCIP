// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {CustomCCIPMessageHandler} from "../src/CustomCCIPMessageHandler.sol";
import {NexoraCodec} from "../src/libraries/NexoraCodec.sol";
import {NexoraConstants} from "../src/libraries/NexoraConstants.sol";
import {NexoraStructs} from "../src/structs/NexoraStructs.sol";

import {NexoraTestBase} from "./mocks/NexoraTestBase.sol";

contract CustomCCIPMessageHandlerTest is NexoraTestBase {
    bytes32 internal constant MESSAGE_ID = keccak256("handler-message");

    function _message(uint8 messageType, address recipient, address token, uint256 tokenAmount, bytes memory data)
        internal
        view
        returns (bytes memory)
    {
        return _encode(
            NexoraStructs.NexoraMessage({
                protocolId: NexoraConstants.PROTOCOL_ID,
                protocolVersion: NexoraConstants.PROTOCOL_VERSION,
                messageType: messageType,
                sourceChainSelector: SOURCE_CHAIN_SELECTOR,
                sender: address(sender),
                recipient: recipient,
                token: token,
                tokenAmount: tokenAmount,
                applicationData: data
            })
        );
    }

    function _process(bytes32 messageId, bytes memory payload) internal returns (address, uint8, bytes32) {
        vm.prank(address(receiver));
        return handler.processMessage(messageId, SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    // -------------------------------------------------------------------------
    // Access control
    // -------------------------------------------------------------------------

    function test_OnlyReceiverCanProcess() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPMessageHandler.NotReceiver.selector, alice));
        handler.processMessage(
            MESSAGE_ID,
            SOURCE_CHAIN_SELECTOR,
            address(sender),
            _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, "x"),
            _emptyTokens()
        );
    }

    function test_SetReceiverOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        handler.setReceiver(alice);
    }

    function test_SetReceiverRejectsNonContract() public {
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPMessageHandler.NotAContract.selector, alice));
        handler.setReceiver(alice);
    }

    function test_PausedHandlerRejectsProcessing() public {
        handler.pause();
        vm.prank(address(receiver));
        vm.expectRevert(Pausable.EnforcedPause.selector);
        handler.processMessage(
            MESSAGE_ID,
            SOURCE_CHAIN_SELECTOR,
            address(sender),
            _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, "x"),
            _emptyTokens()
        );
    }

    // -------------------------------------------------------------------------
    // Valid processing
    // -------------------------------------------------------------------------

    function test_ValidMessageIsRecorded() public {
        bytes memory payload = _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, "hello");

        (address recipient, uint8 messageType, bytes32 payloadHash) = _process(MESSAGE_ID, payload);

        assertEq(recipient, address(receiver));
        assertEq(messageType, NexoraConstants.TYPE_MESSAGE);
        assertEq(payloadHash, keccak256(payload));
        assertTrue(handler.isMessageProcessed(MESSAGE_ID));

        NexoraStructs.InboundRecord memory record = handler.getMessageRecord(MESSAGE_ID);
        assertEq(record.sourceChainSelector, SOURCE_CHAIN_SELECTOR);
        assertEq(record.sender, address(sender));
        assertEq(record.recipient, address(receiver));
    }

    function test_ReplayIsRejected() public {
        bytes memory payload = _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, "hello");
        _process(MESSAGE_ID, payload);

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPMessageHandler.MessageAlreadyProcessed.selector, MESSAGE_ID));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    function test_ZeroMessageIdIsRejected() public {
        bytes memory payload = _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, "hello");
        vm.prank(address(receiver));
        vm.expectRevert(CustomCCIPMessageHandler.InvalidMessageId.selector);
        handler.processMessage(bytes32(0), SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    // -------------------------------------------------------------------------
    // Payload validation
    // -------------------------------------------------------------------------

    function test_WrongProtocolIdIsRejected() public {
        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: bytes4(0xdeadbeef),
            protocolVersion: NexoraConstants.PROTOCOL_VERSION,
            messageType: NexoraConstants.TYPE_MESSAGE,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: address(sender),
            recipient: address(receiver),
            token: address(0),
            tokenAmount: 0,
            applicationData: "x"
        });

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(NexoraCodec.InvalidProtocolId.selector, bytes4(0xdeadbeef)));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _encode(message), _emptyTokens());
    }

    function test_WrongVersionIsRejected() public {
        NexoraStructs.NexoraMessage memory message = NexoraStructs.NexoraMessage({
            protocolId: NexoraConstants.PROTOCOL_ID,
            protocolVersion: 2,
            messageType: NexoraConstants.TYPE_MESSAGE,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: address(sender),
            recipient: address(receiver),
            token: address(0),
            tokenAmount: 0,
            applicationData: "x"
        });

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(NexoraCodec.UnsupportedProtocolVersion.selector, uint16(2)));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), _encode(message), _emptyTokens());
    }

    function test_UnsupportedMessageTypeIsRejected() public {
        bytes memory payload = _message(42, address(receiver), address(0), 0, "x");

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(NexoraCodec.InvalidMessageType.selector, uint8(42)));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    function test_SourceChainMismatchIsRejected() public {
        bytes memory payload = _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, "x");

        vm.prank(address(receiver));
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomCCIPMessageHandler.SourceChainMismatch.selector, DEST_CHAIN_SELECTOR, SOURCE_CHAIN_SELECTOR
            )
        );
        handler.processMessage(MESSAGE_ID, DEST_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    function test_SenderMismatchIsRejected() public {
        bytes memory payload = _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, "x");

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPMessageHandler.SenderMismatch.selector, bob, address(sender)));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, bob, payload, _emptyTokens());
    }

    function test_ProtocolMessageNeedsProtocolRecipient() public {
        bytes memory payload = _message(NexoraConstants.TYPE_MESSAGE, bob, address(0), 0, "x");

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPMessageHandler.InvalidRecipient.selector, bob));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    function test_TruncatedPayloadIsRejected() public {
        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(NexoraCodec.InvalidPayloadLength.selector, uint256(4)));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), hex"12345678", _emptyTokens());
    }

    // -------------------------------------------------------------------------
    // Tokens
    // -------------------------------------------------------------------------

    function test_TokenPayloadRequiresMatchingTokenList() public {
        bytes memory payload = _message(NexoraConstants.TYPE_TOKEN_TRANSFER, bob, address(bridgedToken), 5 ether, "x");

        vm.prank(address(receiver));
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomCCIPMessageHandler.InvalidTokenTransfer.selector, address(bridgedToken), 5 ether, 0
            )
        );
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    function test_TokenPayloadAcceptsMatchingTokenList() public {
        bytes memory payload = _message(NexoraConstants.TYPE_TOKEN_TRANSFER, bob, address(bridgedToken), 5 ether, "x");

        vm.prank(address(receiver));
        (address recipient, uint8 messageType,) = handler.processMessage(
            MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _oneToken(address(bridgedToken), 5 ether)
        );

        assertEq(recipient, bob);
        assertEq(messageType, NexoraConstants.TYPE_TOKEN_TRANSFER);
    }

    function test_UnsupportedTokenPayloadIsRejected() public {
        bytes memory payload = _message(NexoraConstants.TYPE_TOKEN_TRANSFER, bob, address(nxct), 5 ether, "x");

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPMessageHandler.TokenNotSupported.selector, address(nxct)));
        handler.processMessage(
            MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _oneToken(address(nxct), 5 ether)
        );
    }

    // -------------------------------------------------------------------------
    // Commands
    // -------------------------------------------------------------------------

    function test_PingCommandIsAccepted() public {
        bytes memory payload = _message(
            NexoraConstants.TYPE_COMMAND,
            address(receiver),
            address(0),
            0,
            abi.encode(NexoraConstants.COMMAND_PING, bytes(""))
        );

        _process(MESSAGE_ID, payload);
        assertTrue(handler.isMessageProcessed(MESSAGE_ID));
    }

    function test_RecordCommandStoresValue() public {
        bytes32 key = bytes32("oracle-price");
        bytes32 value = bytes32(uint256(1234));

        bytes memory payload = _message(
            NexoraConstants.TYPE_COMMAND,
            address(receiver),
            address(0),
            0,
            abi.encode(NexoraConstants.COMMAND_RECORD, abi.encode(key, value))
        );

        _process(MESSAGE_ID, payload);

        bytes32 identity = handler.senderIdentity(SOURCE_CHAIN_SELECTOR, address(sender));
        assertEq(handler.getValue(identity, key), value);
    }

    function test_UnsupportedCommandIsRejected() public {
        bytes memory payload = _message(
            NexoraConstants.TYPE_COMMAND, address(receiver), address(0), 0, abi.encode(bytes1(0x09), bytes(""))
        );

        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(CustomCCIPMessageHandler.UnsupportedCommand.selector, bytes1(0x09)));
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    function test_MalformedCommandIsRejected() public {
        bytes memory payload = _message(
            NexoraConstants.TYPE_COMMAND,
            address(receiver),
            address(0),
            0,
            abi.encode(NexoraConstants.COMMAND_RECORD, bytes("short"))
        );

        vm.prank(address(receiver));
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomCCIPMessageHandler.InvalidCommandPayload.selector, NexoraConstants.COMMAND_RECORD
            )
        );
        handler.processMessage(MESSAGE_ID, SOURCE_CHAIN_SELECTOR, address(sender), payload, _emptyTokens());
    }

    // -------------------------------------------------------------------------
    // Fuzz
    // -------------------------------------------------------------------------

    function testFuzz_ArbitraryDataIsAcceptedForMessages(bytes calldata data) public {
        vm.assume(data.length <= NexoraConstants.MAX_APPLICATION_DATA);
        bytes memory payload = _message(NexoraConstants.TYPE_MESSAGE, address(receiver), address(0), 0, data);

        (address recipient,,) = _process(MESSAGE_ID, payload);
        assertEq(recipient, address(receiver));
        assertTrue(handler.isMessageProcessed(MESSAGE_ID));
    }
}
