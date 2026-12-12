# NEXORA CUSTOM CCIP PROTOCOL

A custom cross-chain messaging and token-transfer protocol built on **official Chainlink CCIP**.
Solidity + Foundry only. No frontend, no backend, no dashboard.

> **Educational code.** This is not an audited bridge and not production ready.
> It does not replace Chainlink infrastructure. CCIP moves the bytes; this protocol
> decides what those bytes mean, who may send them and what happens after delivery.

---

## 1. Contents

```
src/
  CustomCCIPSender.sol          source-chain entry point, router integration, fees, tracking
  CustomCCIPReceiver.sol        router-only callback, source/sender allowlists, replay guard
  CustomCrossChainToken.sol     NXCT ERC20 (capped, mintable, burnable, pausable)
  CustomCCIPManager.sol         central chain, token and operator registry
  CustomCCIPMessageHandler.sol  payload validation, commands, processing records
  interfaces/                   ICustomCCIPManager, ICustomCCIPMessageHandler
  libraries/                    NexoraCodec, NexoraConstants
  structs/                      NexoraStructs
test/
  CustomCCIPSender.t.sol
  CustomCCIPReceiver.t.sol
  CustomCrossChainToken.t.sol   includes a supply-cap invariant test
  CustomCCIPManager.t.sol
  CustomCCIPMessageHandler.t.sol
  mocks/                        MockCCIPRouter, MockERC20, NexoraTestBase
script/
  DeployCustomCCIP.s.sol
  ConfigureCCIP.s.sol
docs/
  ARCHITECTURE.md  MESSAGE_FLOW.md  SECURITY.md  DEPLOYMENT.md
foundry.toml  remappings.txt  .env.example  .gitignore
```

## 2. Install and build

```bash
# Foundry
curl -L https://foundry.paradigm.xyz | bash
foundryup

# Dependencies (versions used by this project)
forge install foundry-rs/forge-std
forge install OpenZeppelin/openzeppelin-contracts@v5.1.0

# Official Chainlink CCIP interfaces, application contracts and Client library.
# The npm tarball is used because the git repository has no release tag for 1.5.0.
mkdir -p lib/chainlink-ccip && cd lib/chainlink-ccip
npm pack @chainlink/contracts-ccip@1.5.0
tar -xzf chainlink-contracts-ccip-1.5.0.tgz --strip-components=1
cd ../..

cp .env.example .env    # then edit .env
forge build
forge test -vvv
```

`remappings.txt` maps `@chainlink/contracts-ccip/` to `lib/chainlink-ccip/`, so the
official import paths work unchanged:

```solidity
import {IRouterClient} from "@chainlink/contracts-ccip/src/v0.8/ccip/interfaces/IRouterClient.sol";
import {CCIPReceiver} from "@chainlink/contracts-ccip/src/v0.8/ccip/applications/CCIPReceiver.sol";
import {Client} from "@chainlink/contracts-ccip/src/v0.8/ccip/libraries/Client.sol";
```

## 3. What the protocol does

| Feature | Where |
|---|---|
| Cross-chain application messages | `CustomCCIPSender.sendMessage`, `sendCommand` |
| Cross-chain token transfers | `CustomCCIPSender.sendToken`, `sendTokenWithLink` |
| Native fee and LINK fee | `setDestinationFeeToken` + `sendMessage` / `sendMessageWithLink` |
| Fee estimation | `getFee`, `getTokenFee` |
| Message tracking | `getOutboundMessage` (source), `getMessageStatus` (destination) |
| Replay protection | receiver status map + handler processed map |
| Source chain and sender validation | `allowlistSourceChain`, `allowlistSender` |
| Configurable chains and tokens | `CustomCCIPManager` |
| Emergency pause | `pause` / `unpause` on sender, receiver, handler and token |

## 4. Five-minute architecture

```
User
 |  sendMessage / sendToken / sendCommand
 v
CustomCCIPSender  -- builds NexoraMessage, pays fee -->  Official CCIP Router
                                                              |
                                                    Chainlink CCIP network
                                                              |
Destination chain:                                  Official CCIP Router
                                                              |
                                                    CustomCCIPReceiver
                                                       |            |
                                        CustomCCIPMessageHandler   token transfer to recipient
```

The receiver trusts exactly one router address (the one given at deployment) and
exactly the source chains and source contracts that the owner allowlisted.

## 5. Two test networks

Both values below come from the official CCIP directory (checked December 2026).

| | Ethereum Sepolia | Arbitrum Sepolia |
|---|---|---|
| Router | `0x0BF3dE8c5D3e8A2B34D2BEeB17ABfCeBaf363A59` | `0x2a9C5afB0d0e4BAb2BCdaE109EC4c0c4Be15a165` |
| Chain selector | `16015286601757825753` | `3478487238524512106` |
| LINK | `0x779877A7B0D9E8603169DdbD7836e478b4624789` | `0xb1D4538B4571d411F07960EF2838Ce337FE1E80E` |

Full steps: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

## 6. Security notes

- The receiver callback is router-only through Chainlink's `CCIPReceiver`.
- Payload fields are cross-checked against the authenticated CCIP envelope
  (chain selector and sender), so a payload cannot claim another origin.
- Every CCIP message id is single use.
- No arbitrary external calls: commands only write protocol storage.
- Tokens are forwarded to the recipient that the handler validated.
- Native fee overpayment is refunded; LINK fees require a caller-set cap.

Details and known limits: [docs/SECURITY.md](docs/SECURITY.md).

## 7. Honest limitations

1. **NXCT is not a CCIP-registered token.** CCIP token transfers need a token pool
   registered in the CCIP Token Admin Registry on both chains. This repository
   deploys NXCT and supports the token-transfer code path, but it cannot register a
   new token with Chainlink. The tests use a mock token and a mock router.
2. **No live testnet transaction was made from this workspace.** No funded key was
   available. Build and tests are local and reproducible.
3. **Ownership is a single EOA.** There is no multisig or timelock.
4. **The mock router is not CCIP.** It checks encoding, fees and authentication; it
   does not test Chainlink's real OffRamp, RMN or token pools.
5. **Message order is not enforced.** Each message is independent; CCIP v1.5 may
   deliver in any order.

## 8. Verified results

Run `forge fmt --check`, `forge build` and `forge test -vvv` to reproduce the
verification. This repository ships with the dependencies in `lib/` so the build
works immediately after unzipping. The measured result in this workspace:

- `forge fmt --check`: no changes needed
- `forge build`: compiler run successful, no warnings
- `forge test`: 113 tests passed, 0 failed (6 suites, 128 invariant runs)
