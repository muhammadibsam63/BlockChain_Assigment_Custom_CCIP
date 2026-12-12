# MESSAGE FLOW

## 1. End-to-end sequence

```
Chain A (source)                                        Chain B (destination)
┌──────────────────────────────┐                       ┌──────────────────────────────┐
│ User                         │                       │                              │
│  │ sendMessage{value: fee}  │                       │                              │
│  ▼                           │                       │                              │
│ CustomCCIPSender             │                       │                              │
│  1 validate destination      │                       │                              │
│  2 build NexoraMessage       │                       │                              │
│  3 getFee()                  │                       │                              │
│  4 pay fee (native or LINK)  │                       │                              │
│  5 ccipSend() ───────────────┼──► CCIP network ─────►│ Official CCIP Router         │
│                              │                       │  │ ccipReceive()            │
│                              │                       │  ▼                           │
│                              │                       │ CustomCCIPReceiver           │
│                              │                       │  6 router-only check         │
│                              │                       │  7 source chain allowlist    │
│                              │                       │  8 sender allowlist          │
│                              │                       │  9 replay check              │
│                              │                       │ 10 handler.processMessage()  │
│                              │                       │ 11 forward tokens            │
│                              │                       │ 12 record id + status        │
└──────────────────────────────┘                       └──────────────────────────────┘
```

## 2. Step detail

### Step 1: destination validation

`sender._requireDestination` reverts unless:

- the sender's own destination entry is enabled
- its receiver is a non-zero contract address
- the gas limit is non-zero
- the manager lane is enabled
- `router.isChainSupported(selector)` is true
- when the manager knows a remote receiver, it equals the sender's receiver

### Step 2: payload construction

```solidity
NexoraStructs.NexoraMessage({
    protocolId: 0x4e585241,          // "NXRA"
    protocolVersion: 1,
    messageType: 1,                  // message | 2 token transfer | 3 command
    sourceChainSelector: iSourceChainSelector,
    sender: address(this),
    recipient: receiver_,
    token: token_,
    tokenAmount: amount_,
    applicationData: data_
})
```

The payload is ABI-encoded as one struct. `ccipMessage.receiver = abi.encode(receiver)`.

### Step 3: fee estimation

```solidity
uint256 fee = router.getFee(destinationChainSelector, ccipMessage);
```

The same call and the same message object are used for the quote and the send, so
the fee cannot drift between estimation and payment inside one transaction.

### Step 4: fee payment

| Lane fee token | Behaviour |
|---|---|
| `address(0)` (native) | `msg.value >= fee` required, router receives exactly `fee`, the rest is refunded |
| LINK | LINK is pulled from the caller, `fee <= maxFee` required, router allowance set then cleared |

### Step 5: `ccipSend`

The router returns the CCIP `messageId`. The sender stores it with:

```solidity
OutboundMessage {
    destinationChainSelector, receiver, messageType, token, tokenAmount,
    feePaid, feeToken, timestamp, payloadHash, exists
}
```

and emits `MessageSent`.

### Steps 6-9: receiver authentication

`ccipReceive` is inherited from `CCIPReceiver` and is `onlyRouter`.
`_ccipReceive` then checks, in this order:

1. `messageId != 0`
2. handler configured
3. `message.sender.length == 32` and decodes to a non-zero address
4. source chain allowlisted
5. source sender allowlisted for that chain
6. status is `NONE` (not processed before)

Any failure here reverts. Nothing is recorded, so a legitimate retry is still
possible and a forged message cannot consume a message id.

### Step 10: handler validation

`CustomCCIPMessageHandler.processMessage`:

1. `msg.sender == receiver`
2. not paused
3. message id not processed by the handler
4. `NexoraCodec.decode` (length, id, version, type, addresses, amount rules, data size)
5. `payload.sourceChainSelector == envelope.sourceChainSelector`
6. `payload.sender == envelope.sender`
7. recipient rules: non-zero; for message and command types it must be the receiver
8. token rules: see the table below
9. record the message, execute the command, emit `MessageProcessed`

Token rules:

| Payload | Required `destTokenAmounts` |
|---|---|
| `token == 0`, `amount == 0` | length 0 |
| `token != 0`, `amount > 0`, type 2 | exactly one entry, same token, same amount |
| token not supported by the manager | revert |

### Steps 11-12: token forwarding and recording

The receiver forwards each `destTokenAmounts` entry with `SafeERC20.safeTransfer`
to the handler-returned recipient, then stores:

```solidity
status = PROCESSED
InboundRecord { sourceChainSelector, sender, recipient, messageType, timestamp, payloadHash }
```

and emits `MessageReceived`.

## 3. Failure handling matrix

| Failure | Result | Why |
|---|---|---|
| not the router | revert | forged transport call |
| source chain or sender not allowlisted | revert | unauthenticated origin |
| duplicate message id | revert | replay attempt |
| token message, bad payload or token mismatch | revert, delivery retryable | tokens cannot be split from state |
| data-only message, bad payload | `FAILED` + `MessageRejected` | no value at risk, message is not retried forever |
| receiver or handler paused | revert | emergency stop |

## 4. Replay protection, concretely

Two independent maps:

- `CustomCCIPReceiver._messageStatus[messageId]` must be `NONE`;
- `CustomCCIPMessageHandler._processed[messageId]` must be false.

Both are set in the same transaction that processes the message. A message id can
therefore never be executed twice, even if the router or an attacker calls again.
CCIP itself also guarantees unique message ids; this protocol does not rely on
that guarantee alone.

## 5. Fee flows in practice

```
Native lane
  user --msg.value = 1 ETH--> sender
  sender --fee = 0.01 ETH--> router
  sender --refund 0.99 ETH--> user

LINK lane
  user --approve(sender, fee)--> LINK
  sender --transferFrom(fee)--> sender
  sender --approve(router, fee)--> router
  router --transferFrom(fee)--> router
  sender --approve(router, 0)
```

## 6. Commands

A command message has `messageType = 3` and
`applicationData = abi.encode(bytes1 commandId, bytes commandData)`.

| Command | id | `commandData` | Effect |
|---|---|---|---|
| `PING` | `0x01` | empty | records processing, emits `CommandProcessed` |
| `RECORD` | `0x02` | `abi.encode(bytes32 key, bytes32 value)`, `key != 0` | stores value under `(sourceChain, sender, key)` |

There is no generic `call`, no arbitrary target and no value transfer from a
command. A malicious payload can only write protocol storage it is entitled to.
