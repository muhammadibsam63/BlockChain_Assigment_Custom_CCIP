# DEPLOYMENT

Two verified CCIP test networks: **Ethereum Sepolia** and **Arbitrum Sepolia**.
All values are from the official Chainlink CCIP directory, checked December 2026.
Re-check <https://docs.chain.link/ccip/directory/testnet> before every deployment.

| | Ethereum Sepolia | Arbitrum Sepolia |
|---|---|---|
| Chain id | 11155111 | 421614 |
| CCIP chain selector | `16015286601757825753` | `3478487238524512106` |
| CCIP Router | `0x0BF3dE8c5D3e8A2B34D2BEeB17ABfCeBaf363A59` | `0x2a9C5afB0d0e4BAb2BCdaE109EC4c0c4Be15a165` |
| LINK | `0x779877A7B0D9E8603169DdbD7836e478b4624789` | `0xb1D4538B4571d411F07960EF2838Ce337FE1E80E` |
| Faucet | <https://faucets.chain.link/sepolia> | <https://faucets.chain.link/arbitrum-sepolia> |

## 1. Prerequisites

- Foundry installed (`forge --version`).
- A fresh test-only private key. Fund it with test ETH on both chains.
- LINK on the chain that will pay LINK fees (not needed for native fees).
- The official CCIP interfaces installed as described in `README.md`.

```bash
cp .env.example .env
# edit .env: PRIVATE_KEY, RPC URLs, explorer keys
source .env
```

## 2. Deploy side A (Ethereum Sepolia)

Set the deploy variables for Sepolia in `.env`:

```bash
CCIP_ROUTER=0x0BF3dE8c5D3e8A2B34D2BEeB17ABfCeBaf363A59
CCIP_LINK=0x779877A7B0D9E8603169DdbD7836e478b4624789
CCIP_CHAIN_SELECTOR=16015286601757825753
```

```bash
forge script script/DeployCustomCCIP.s.sol \
  --rpc-url $SEPOLIA_RPC_URL \
  --broadcast --verify
```

The script deploys, in order:

1. `CustomCCIPManager`
2. `CustomCrossChainToken` (NXCT)
3. `CustomCCIPMessageHandler`
4. `CustomCCIPReceiver` (with the official router)
5. `CustomCCIPSender` (with the official router, LINK and chain selector)

and calls `handler.setReceiver(receiver)`.

Record the five addresses. They are printed at the end of the run.

## 3. Deploy side B (Arbitrum Sepolia)

Change `.env` to the Arbitrum Sepolia block:

```bash
CCIP_ROUTER=0x2a9C5afB0d0e4BAb2BCdaE109EC4c0c4Be15a165
CCIP_LINK=0xb1D4538B4571d411F07960EF2838Ce337FE1E80E
CCIP_CHAIN_SELECTOR=3478487238524512106
```

```bash
forge script script/DeployCustomCCIP.s.sol \
  --rpc-url $ARBITRUM_SEPOLIA_RPC_URL \
  --broadcast --verify
```

## 4. Configure the lane, both directions

### On Sepolia (source = Sepolia, destination = Arbitrum Sepolia)

```bash
MANAGER_ADDRESS=<sepolia manager>
SENDER_ADDRESS=<sepolia sender>
RECEIVER_ADDRESS=<sepolia receiver>
REMOTE_CHAIN_SELECTOR=3478487238524512106
REMOTE_SENDER=<arbitrum sender>
REMOTE_RECEIVER=<arbitrum receiver>
CCIP_GAS_LIMIT=250000
USE_LINK_FEE=false

forge script script/ConfigureCCIP.s.sol --rpc-url $SEPOLIA_RPC_URL --broadcast
```

This does:

| Contract | Call | Purpose |
|---|---|---|
| manager | `registerChain(remoteSelector, remoteSender, remoteReceiver)` | registers the lane |
| sender | `setDestinationReceiver(remoteSelector, remoteReceiver)` | where messages must arrive |
| sender | `setDestinationGasLimit(remoteSelector, 250000)` | execution budget |
| sender | `setDestinationChain(remoteSelector, true)` | enable the destination |
| sender | `setDestinationFeeToken(remoteSelector, 0 or LINK)` | choose the fee asset |
| receiver | `allowlistSourceChain(remoteSelector, true)` | accept the source chain |
| receiver | `allowlistSender(remoteSelector, remoteSender, true)` | accept the source sender |

### On Arbitrum Sepolia (source = Arbitrum Sepolia -> Sepolia)

Run the same script with the mirrored addresses:

```bash
MANAGER_ADDRESS=<arbitrum manager>
SENDER_ADDRESS=<arbitrum sender>
RECEIVER_ADDRESS=<arbitrum receiver>
REMOTE_CHAIN_SELECTOR=16015286601757825753
REMOTE_SENDER=<sepolia sender>
REMOTE_RECEIVER=<sepolia receiver>

forge script script/ConfigureCCIP.s.sol --rpc-url $ARBITRUM_SEPOLIA_RPC_URL --broadcast
```

The script is idempotent. It checks the manager before registering a chain again.

## 5. Send the first message

```bash
# 1. Quote the fee
cast call <sender> "getFee(uint64,bytes)(uint256)" \
  3478487238524512106 0x68656c6c6f --rpc-url $SEPOLIA_RPC_URL

# 2. Send, paying slightly more than the quote; the excess is refunded
cast send <sender> "sendMessage(uint64,bytes)" \
  3478487238524512106 0x68656c6c6f \
  --value 0.05ether --private-key $PRIVATE_KEY --rpc-url $SEPOLIA_RPC_URL

# 3. Read the message id from the MessageSent event, then wait for delivery
cast logs --address <sender> "MessageSent(bytes32,uint64,address,uint8,address,uint256,address,uint256,bytes32)" \
  --rpc-url $SEPOLIA_RPC_URL

# 4. On the destination, check the status
cast call <receiver> "getMessageStatus(bytes32)(uint8,(uint64,address,address,uint8,uint256,bytes32))" \
  <messageId> --rpc-url $ARBITRUM_SEPOLIA_RPC_URL
```

Status `1` is `PROCESSED`, status `2` is `FAILED`, status `0` means not delivered yet.

## 6. LINK fees

LINK fees need two things: the lane must be set to LINK and the caller must approve
the sender.

```bash
# One-time per lane
cast send <sender> "setDestinationFeeToken(uint64,address)" \
  3478487238524512106 0x779877A7B0D9E8603169DdbD7836e478b4624789 \
  --private-key $PRIVATE_KEY --rpc-url $SEPOLIA_RPC_URL

# Per send: approve, then send with a cap
cast send 0x779877A7B0D9E8603169DdbD7836e478b4624789 "approve(address,uint256)" \
  <sender> 1000000000000000000 --private-key $PRIVATE_KEY --rpc-url $SEPOLIA_RPC_URL

cast send <sender> "sendMessageWithLink(uint64,bytes,uint256)" \
  3478487238524512106 0x68656c6c6f 1000000000000000000 \
  --private-key $PRIVATE_KEY --rpc-url $SEPOLIA_RPC_URL
```

While a lane is set to LINK, `sendMessage` (native) reverts with `WrongFeeToken`.
Switch the lane back with `setDestinationFeeToken(selector, address(0))`.

## 7. Token transfers

`sendToken` works only for a token that CCIP can bridge on **both** chains. That
requires:

1. the token deployed on both chains,
2. the token registered in the CCIP Token Admin Registry on both chains,
3. a token pool (lock-and-mint or burn-and-mint) attached to each lane,
4. `manager.setSupportedToken(token, true)` and
   `manager.setRemoteToken(token, remoteSelector, remoteTokenAddress)`.

NXCT is not registered with CCIP. Deploying NXCT and calling `sendToken` with it
will be rejected by the real router. Use a CCIP-supported test token, or complete
the registry and pool process first, then run:

```bash
TOKEN_ADDRESS=<local token> REMOTE_TOKEN_ADDRESS=<remote token> \
forge script script/ConfigureCCIP.s.sol --rpc-url $RPC --broadcast
```

## 8. Verify

```bash
forge script script/DeployCustomCCIP.s.sol --rpc-url $RPC --resume --verify
```

or verify each address:

```bash
forge verify-contract <address> src/CustomCCIPSender.sol:CustomCCIPSender \
  --chain sepolia --constructor-args $(cast abi-encode \
  "constructor(address,address,address,uint64,address)" \
  <router> <manager> <link> <selector> <owner>)
```

## 9. Troubleshooting

| Symptom | Likely cause |
|---|---|
| `DestinationNotAllowed` | sender destination disabled, or manager lane disabled |
| `DestinationReceiverNotSet` | sender receiver differs from the manager's remote receiver |
| `WrongFeeToken` | lane fee token does not match the function used |
| `InsufficientFee` | `msg.value` below the live quote (fees change with gas price) |
| `FeeExceedsMax` | LINK fee above your cap; raise the cap or wait |
| `SenderNotAllowed` | remote receiver has not allowlisted your sender contract |
| `SourceChainNotAllowed` | chain selector mismatch; compare with the CCIP directory |
| `MessageAlreadyProcessed` | this message id was already delivered |
| Delivery reverts on the destination | check the destination gas limit; the handler needs gas for validation and token forwarding |
| Token message reverts | token not supported, wrong amount in payload, or pool fee |

## 10. Local verification report

Reproduce with:

```bash
forge fmt --check
forge build
forge test -vvv
```

The actual output of these commands in this workspace is reported in the final
delivery message. No live testnet transaction was executed: no funded key was
available in the build environment.
