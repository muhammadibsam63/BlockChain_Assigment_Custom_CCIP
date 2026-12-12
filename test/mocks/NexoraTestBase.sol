// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";

import {CustomCCIPSender} from "../../src/CustomCCIPSender.sol";
import {CustomCCIPReceiver} from "../../src/CustomCCIPReceiver.sol";
import {CustomCrossChainToken} from "../../src/CustomCrossChainToken.sol";
import {CustomCCIPManager} from "../../src/CustomCCIPManager.sol";
import {CustomCCIPMessageHandler} from "../../src/CustomCCIPMessageHandler.sol";
import {NexoraConstants} from "../../src/libraries/NexoraConstants.sol";
import {NexoraStructs} from "../../src/structs/NexoraStructs.sol";

import {MockCCIPRouter} from "./MockCCIPRouter.sol";
import {MockERC20} from "./MockERC20.sol";

/// @notice Shared fixture for the Nexora Custom CCIP tests.
/// @dev Sender and receiver live on two logical chains, but both are deployed in one
///      EVM for the test. The mock router stands in for the CCIP transport and for
///      the token pool that would move tokens on the real lane.
abstract contract NexoraTestBase is Test {
    uint64 internal constant SOURCE_CHAIN_SELECTOR = 16_015_286_601_757_825_753;
    uint64 internal constant DEST_CHAIN_SELECTOR = 3_478_487_238_524_512_106;
    uint256 internal constant ROUTER_FEE = 0.01 ether;
    uint256 internal constant INITIAL_SUPPLY = 100_000_000 ether;
    uint256 internal constant MAX_SUPPLY = 1_000_000_000 ether;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    MockCCIPRouter internal router;
    MockERC20 internal link;
    MockERC20 internal bridgedToken;
    CustomCrossChainToken internal nxct;
    CustomCCIPManager internal manager;
    CustomCCIPSender internal sender;
    CustomCCIPReceiver internal receiver;
    CustomCCIPMessageHandler internal handler;

    function setUp() public virtual {
        router = new MockCCIPRouter();
        router.setFee(ROUTER_FEE);
        router.setChainSupported(DEST_CHAIN_SELECTOR, true);

        link = new MockERC20("Chainlink Token", "LINK", 18);
        bridgedToken = new MockERC20("Bridged Token", "BRG", 18);
        nxct = new CustomCrossChainToken(INITIAL_SUPPLY, MAX_SUPPLY, address(this));

        manager = new CustomCCIPManager(address(this));
        handler = new CustomCCIPMessageHandler(address(manager), address(this));
        receiver = new CustomCCIPReceiver(address(router), address(manager), address(handler));
        sender = new CustomCCIPSender(
            address(router), address(manager), address(link), SOURCE_CHAIN_SELECTOR, address(this)
        );

        handler.setReceiver(address(receiver));
        _configureLane();

        bridgedToken.mint(alice, 1_000_000 ether);
        link.mint(alice, 1000 ether);
        vm.deal(alice, 1000 ether);
    }

    /// @dev Full, valid lane configuration used by most tests.
    function _configureLane() internal {
        manager.registerChain(DEST_CHAIN_SELECTOR, address(sender), address(receiver));
        manager.setSupportedToken(address(bridgedToken), true);
        manager.setRemoteToken(address(bridgedToken), DEST_CHAIN_SELECTOR, address(bridgedToken));

        sender.setDestinationReceiver(DEST_CHAIN_SELECTOR, address(receiver));
        sender.setDestinationChain(DEST_CHAIN_SELECTOR, true);

        receiver.allowlistSourceChain(SOURCE_CHAIN_SELECTOR, true);
        receiver.allowlistSender(SOURCE_CHAIN_SELECTOR, address(sender), true);
    }

    function _encode(NexoraStructs.NexoraMessage memory message) internal pure returns (bytes memory) {
        return abi.encode(message);
    }

    function _emptyTokens() internal pure returns (Client.EVMTokenAmount[] memory tokens) {
        tokens = new Client.EVMTokenAmount[](0);
    }

    function _oneToken(address token, uint256 amount) internal pure returns (Client.EVMTokenAmount[] memory tokens) {
        tokens = new Client.EVMTokenAmount[](1);
        tokens[0] = Client.EVMTokenAmount({token: token, amount: amount});
    }

    /// @dev A valid plain message payload from the sender contract.
    function _plainPayload(bytes memory data) internal view returns (bytes memory) {
        return _encode(
            NexoraStructs.NexoraMessage({
                protocolId: NexoraConstants.PROTOCOL_ID,
                protocolVersion: NexoraConstants.PROTOCOL_VERSION,
                messageType: NexoraConstants.TYPE_MESSAGE,
                sourceChainSelector: SOURCE_CHAIN_SELECTOR,
                sender: address(sender),
                recipient: address(receiver),
                token: address(0),
                tokenAmount: 0,
                applicationData: data
            })
        );
    }

    function _tokenPayload(address recipient, uint256 amount, bytes memory data) internal view returns (bytes memory) {
        return _encode(
            NexoraStructs.NexoraMessage({
                protocolId: NexoraConstants.PROTOCOL_ID,
                protocolVersion: NexoraConstants.PROTOCOL_VERSION,
                messageType: NexoraConstants.TYPE_TOKEN_TRANSFER,
                sourceChainSelector: SOURCE_CHAIN_SELECTOR,
                sender: address(sender),
                recipient: recipient,
                token: address(bridgedToken),
                tokenAmount: amount,
                applicationData: data
            })
        );
    }

    /// @dev Delivers an arbitrary message through the mock router.
    function _deliver(bytes32 messageId, uint64 sourceChain, address sourceSender, bytes memory data) internal {
        Client.Any2EVMMessage memory message = Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: sourceChain,
            sender: abi.encode(sourceSender),
            data: data,
            destTokenAmounts: _emptyTokens()
        });
        router.deliver(address(receiver), message);
    }

    /// @dev Delivers the last message the sender pushed to the mock router.
    function _deliverLastSent() internal returns (bytes32 messageId) {
        MockCCIPRouter.SentMessage memory sent = router.getLastSent();
        messageId = router.lastMessageId();
        Client.Any2EVMMessage memory message = Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: SOURCE_CHAIN_SELECTOR,
            sender: abi.encode(address(sender)),
            data: sent.data,
            destTokenAmounts: sent.tokenAmounts
        });
        router.deliver(address(receiver), message);
    }
}
