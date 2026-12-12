# SECURITY

> This is an educational protocol. It has not been audited. Do not use it with real
> funds. Read the limitations at the end before you deploy anything.

## 1. Assets and trust assumptions

| Asset | Where | Risk if compromised |
|---|---|---|
| User tokens in flight | sender (one transaction), CCIP pool, receiver, handler | loss of bridged tokens |
| Fees | sender (native or LINK, one transaction) | loss of fee, stuck refund |
| Protocol configuration | manager, sender, receiver, handler | forged messages, blocked or misrouted traffic |
| Message records | receiver, handler | false status, replay |

Trusted:

- the official CCIP Router address given at deployment (immutable),
- Chainlink's CCIP network and its token pools,
- the owner key of manager, sender, receiver, handler and token,
- the allowlisted source chains and source contracts.

Not trusted:

- arbitrary callers of `ccipReceive`,
- payload contents,
- arbitrary ERC20 behaviour (mitigated with `SafeERC20`),
- users of the sender.

## 2. Controls

### Router-only receiver callback

`CustomCCIPReceiver` inherits Chainlink's `CCIPReceiver`. `ccipReceive` carries
`onlyRouter`, which compares `msg.sender` with the immutable router. Even if an
attacker sends a perfect payload, the call reverts with `InvalidRouter`.

### Source chain and sender allowlisting

The receiver keeps two maps. A message must pass both:

```solidity
_allowedSourceChains[sourceChainSelector] &&
_allowedSenders[sourceChainSelector][sourceSender]
```

The payload repeats both values and the handler requires equality with the
authenticated envelope. A payload can never "claim" to come from a trusted sender.

### Replay protection

Two independent sets of state, both keyed by the CCIP message id:

```solidity
receiver._messageStatus[messageId] != NONE  // revert
handler._processed[messageId]               // revert
```

The receiver records status in the same transaction as the effect. There is no
window in which an external call can re-enter before the record is written
(checks-effects-interactions plus `nonReentrant`).

### Access control

- `Ownable` on manager, sender, receiver, handler and token.
- Manager: owner sets remote contracts and operators; operators may only toggle
  chain enablement and token support.
- Handler accepts messages only from `receiver`.
- Sender/receiver configuration is owner-only.

### Reentrancy

- Sender: `nonReentrant` on `_send`. Token movement and the router call happen
  inside one guarded frame; the refund uses `call` after all state is written, and
  a failed refund reverts the transaction.
- Receiver: `nonReentrant` on `_ccipReceive`. Token forwarding happens after the
  handler returns and after status can no longer be changed to success twice.

### Safe ERC20 handling

`SafeERC20.safeTransfer`, `safeTransferFrom` and `forceApprove` are used for all
token movement. Allowances to the router are set to the exact amount and cleared
after the call.

### Strict payload validation

`NexoraCodec.validate` enforces:

- minimum ABI length,
- protocol id `NXRA`,
- protocol version `1`,
- message type in `{1, 2, 3}`,
- non-zero sender and recipient,
- `token == 0 <=> tokenAmount == 0`,
- token transfers must carry a token,
- application data at most 4096 bytes.

The handler adds envelope binding, recipient rules, token-list equality and command
format checks.

### Fee validation

- `router.getFee` is called immediately before `ccipSend` with the exact message.
- Native: `msg.value >= fee`, only `fee` is forwarded, the rest is refunded.
- LINK: `fee <= maxFee` from the caller, so a fee spike cannot drain more than the
  caller allowed.
- A fee token that does not match the lane reverts instead of silently changing
  payment method.

### Safe external calls

- External calls go to: the immutable router, the configured handler, the token
  contract, the caller (refund only).
- No `delegatecall`, no arbitrary target, no user-supplied calldata forwarding.
- Commands only write protocol storage.

### Emergency pause

`Pausable` on sender, receiver, handler and NXCT. Pausing the receiver stops all
deliveries, including token deliveries. Pausing the handler stops processing. Both
are owner-only and emit no silent state change.

### Token accounting

The handler requires the payload amount and token to equal the delivered
`destTokenAmounts` entry. The receiver forwards exactly what CCIP delivered. There
is no internal balance ledger that can drift.

## 3. Threat catalogue

| Threat | Control | Residual risk |
|---|---|---|
| Forged `ccipReceive` call | router-only | none if the router address is correct |
| Message from an unknown chain | chain allowlist | owner configures the wrong chain selector |
| Message from an unknown sender contract | sender allowlist | owner allowlists the wrong address |
| Replay of a valid message | two message-id maps | none |
| Payload claims another sender/chain | envelope cross-check | none |
| Malicious token contract | `SafeERC20`, manager allowlist | a malicious allowlisted token can still misbehave |
| Fee griefing / fee spike | quote and send in one tx, `maxFee` for LINK | native lane user can still pay a high fee if they send it |
| Reentrancy through a token | `nonReentrant`, CEI | a callback can still observe intermediate balances, but state is final |
| Owner key compromise | none | **full control of configuration and minting** |
| Wrong router at deployment | immutable router, fail closed | redeploy required |
| Stuck message after a strict token revert | CCIP manual execution after fixing config | requires operator action |
| Out-of-order delivery | per-message idempotency | application order is not guaranteed |

## 4. Known limitations

1. **Single owner, no multisig, no timelock.** In production, ownership should move
   to a multisig with a timelock, and the receiver should have a guardian that can
   pause without being able to reconfigure.
2. **No rate limits.** A compromised sender key can push unlimited messages and
   tokens through the lane, bounded only by balances and fees. Add per-lane and
   per-token caps.
3. **No accounting of failed token deliveries.** A strict revert leaves the message
   in CCIP's FAILED state. There is no rescue function, by design: adding one would
   create a new privilege. Fix the configuration and use CCIP manual execution.
4. **`message.sender.length == 32`** assumes EVM source chains. Non-EVM senders are
   rejected.
5. **Token equality assumes a zero-fee pool.** If the destination pool takes a fee
   on transfer, `receivedTokens[0].amount != payload.tokenAmount` and the message
   reverts. This is deliberate and must be revisited for fee-taking pools.
6. **NXCT is not registered with CCIP.** Token bridging only works for tokens that
   have a CCIP token pool on both lanes.
7. **Mock tests are not a Chainlink test.** The mock router verifies our encoding
   and state machine, not the real OffRamp, RMN or token pool behaviour.
8. **No formal verification, no fuzzing of cross-contract invariants beyond the
   token supply cap.** Invariant coverage is intentionally small.
9. **Front-running of configuration.** Config changes are visible in the mempool;
   a timelock is the usual mitigation.

## 5. Pre-production checklist

- [ ] Move ownership to a multisig; add a timelock for configuration changes.
- [ ] Add a pauser role that cannot reconfigure.
- [ ] Add per-lane, per-token and per-sender rate limits.
- [ ] Verify the router, chain selector and LINK addresses against the official
      CCIP directory immediately before deployment.
- [ ] Simulate both lanes on a fork or with `@chainlink/local` before mainnet.
- [ ] Get an independent audit of the payload codec and the receiver.
- [ ] Add monitoring for `MessageRejected`, failed CCIP executions and fee balance.
- [ ] Test pause and recovery procedures on testnet with the real router.
- [ ] Confirm the token pool fee model matches the strict amount check.
