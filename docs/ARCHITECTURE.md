# ARCHITECTURE

## 1. What Chainlink CCIP is

CCIP (Cross-Chain Interoperability Protocol) is Chainlink's transport for
cross-chain messages and token transfers. A contract on chain A calls the local
CCIP **Router** and pays a fee. Chainlink's decentralized network (committing
oracles, the Risk Management Network and executing oracles) validates the message
and calls the destination Router. The destination Router then calls `ccipReceive`
on your contract and moves any tokens to it.

CCIP gives you:

- an authenticated envelope: `messageId`, `sourceChainSelector`, `sender`;
- a fee market with native-token or LINK payment;
- delivery guarantees and a manual-execution path for failed messages.

CCIP does **not** give you:

- application-level authorisation (who may send, what a payload means);
- replay protection inside your own state;
- business rules, accounting or access control.

That is the gap this project fills.

## 2. What "Custom CCIP" means here

The protocol uses CCIP as a transport and adds a custom application layer:

| Layer | Owner |
|---|---|
| Transport, consensus, delivery | Chainlink CCIP |
| Payload schema, meaning, validation | `NexoraCodec`, `CustomCCIPMessageHandler` |
| Who may send and from where | `CustomCCIPReceiver` allowlists, `CustomCCIPManager` |
| Business commands and records | `CustomCCIPMessageHandler` |
| Fees, refunds, token custody | `CustomCCIPSender` |
| Configuration | `CustomCCIPManager` |

## 3. Components

### CustomCCIPSender (source chain)

- Immutables: official `IRouterClient`, manager, LINK token, own CCIP chain selector.
- Per-destination config: `enabled`, `receiver`, `feeToken`, `gasLimit`.
- Builds a `NexoraMessage`, ABI-encodes it, wraps it in `Client.EVM2AnyMessage`.
- Measures the fee with `router.getFee` in the same transaction as `ccipSend`.
- Native lane: requires `msg.value >= fee`, sends exactly `fee`, refunds the rest.
- LINK lane: pulls LINK from the caller, approves the router, clears the allowance.
- Token path: pulls the ERC20 from the caller, approves the router, clears the allowance.
- Tracks every message id and payload hash in `_outboundMessages`.

### CustomCCIPReceiver (destination chain)

- Extends the official `CCIPReceiver`. The only caller of `ccipReceive` is the router.
- Own allowlists: source chain selector and source sender contract.
- Own replay map: message id to `NONE | PROCESSED | FAILED`.
- Delegates payload validation to the handler.
- Forwards received tokens to the recipient returned by the handler.

Two failure modes, on purpose:

| Message | Processing |
|---|---|
| Has tokens | strict: handler or token failure reverts the whole delivery, CCIP keeps it retryable |
| No tokens | lenient: a bad payload is recorded as `FAILED` and emits `MessageRejected` |

### CustomCCIPMessageHandler

- Only callable by the receiver.
- Decodes with `NexoraCodec`, which checks length, protocol id, version, type,
  addresses, amount rules and application-data size.
- Cross-checks the payload chain selector and sender against the authenticated envelope.
- Validates the token list against the payload (token address and exact amount).
- Keeps its own processed-message set (second barrier behind the receiver).
- Supported commands: `PING` and `RECORD(key, value)`.
  No external calls, no arbitrary execution, no delegatecall.

### CustomCCIPManager

Central registry, no funds, no message logic:

- `registerChain(selector, remoteSender, remoteReceiver)`
- `setChainEnabled`, `setRemoteSender`, `setRemoteReceiver`
- `setSupportedToken`, `setRemoteToken`
- `setOperator`

Owners configure security-critical values. Operators can only enable/disable a
chain and add tokens. The sender requires **both** its own destination allowlist
and the manager lane to be enabled.

### CustomCrossChainToken (NXCT)

Capped ERC20 with owner mint, burn, burnFrom and pause. It does not move itself
across chains. CCIP token movement is done by the Router and a token pool that
Chainlink or the issuer registers for the token.

## 4. Trust boundaries

```
 untrusted caller
      |
      | only allowlisted destinations, validated input
      v
 CustomCCIPSender -----> CCIP Router (trusted, immutable address)
                              |
                              | chainlink network
                              v
                        CCIP Router (trusted, immutable address)
                              |
                              | onlyRouter
                              v
                     CustomCCIPReceiver
                        |           |
             onlyReceiver          safeTransfer to validated recipient
                        v
             CustomCCIPMessageHandler
                        |
                        v
                 protocol storage
```

- The router address is immutable in every contract. A wrong router at deployment
  means the protocol cannot work, and it cannot be silently swapped later.
- The handler and receiver references are owner-settable so a broken deployment can
  be repaired. Their setters emit events and are owner-only.
- The manager is authoritative for lanes and tokens; the sender keeps its own copy
  of destination transport data. Both must agree on the remote receiver.

## 5. Data structures

```solidity
struct NexoraMessage {
    bytes4  protocolId;          // "NXRA"
    uint16  protocolVersion;     // 1
    uint8   messageType;         // 1 message, 2 token transfer, 3 command
    uint64  sourceChainSelector; // CCIP selector, not chain id
    address sender;              // sender contract on the source chain
    address recipient;           // receiver contract, or end user for token transfers
    address token;               // address(0) for data-only messages
    uint256 tokenAmount;         // 0 for data-only messages
    bytes   applicationData;     // free data or a command
}
```

Why duplicate `sourceChainSelector` and `sender` in the payload? Because the
receiver must verify that the *application* view matches the *transport* view. If
an attacker can craft a payload with `sender = trusted` but the envelope says
another sender, the handler rejects it. The duplication is a cheap integrity check,
not a trust anchor.

## 6. Configuration invariants

For a working lane A -> B:

1. On B, the receiver allowlists A's chain selector and A's sender contract.
2. On B, the handler's receiver is B's receiver.
3. On A, the sender's destination config points at B's receiver and is enabled.
4. On A, the manager registers B's selector with `remoteSender = A's sender` and
   `remoteReceiver = B's receiver`, and the lane is enabled.
5. `gasLimit` on A is large enough for B's receiver, handler and token transfer.
6. For token transfers, the token is supported in the manager and registered with
   CCIP on both chains.

`forge script script/ConfigureCCIP.s.sol` sets 1-5. Step 6 is an external process.

## 7. Token accounting

The protocol is not a bridge and holds no liquidity.

- On the source chain the sender takes custody of the tokens only for the duration
  of `ccipSend`. The router pulls them in the same transaction.
- CCIP's token pool locks or burns on the source chain and mints or releases on the
  destination chain.
- On the destination chain the receiver forwards the exact `destTokenAmounts` it
  received from CCIP to the recipient named in the validated payload.

Because the handler requires `receivedTokens[0].amount == payload.tokenAmount` and
the same token address, the receiver can never forward a different amount than the
payload declared.

## 8. Extension points

- New command: add a `bytes1` constant, handle it in `_processCommand`, add tests.
- New payload field: bump `PROTOCOL_VERSION`, update `NexoraCodec.validate`, keep
  old receivers failing closed (they reject the new version).
- New chain: register it in the manager, configure the sender, allowlist it in the
  remote receiver.
