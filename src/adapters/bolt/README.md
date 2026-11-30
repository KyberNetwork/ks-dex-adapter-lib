# Bolt EVM Outpost adapter

`executeBolt` buys a pool’s base token with an exact amount of one of its listed quote tokens. The executor supplies the input before the swap. The pool sends the base token directly to `recipient`. On success the adapter returns `(0, amountOut)`, where `amountOut` is the pool’s output in raw base-token units.

## Deployment and execution

Deploy `new BoltAdapter()` on a chain with transient storage support (EIP-1153). There are no constructor arguments, and nothing in the adapter is chain-specific, so the same contract works on every chain that has Bolt pools. The input ERC-20 must already be held by the contract that runs `executeBolt`, which is the adapter for a direct call or the executor for a delegatecall. The pool calls `swapCallback` on that same contract.

## Building a route

Encode the pool address as `data = abi.encode(pool)`. Set `tokenIn` to a token in `pool.getQuoteTokens()`. The executor must validate `tokenOut` against `pool.getConfig().baseToken` when authorizing the route. An incorrect `tokenOut` can give later hops an amount denominated in the wrong asset.

Route standard ERC-20s only. Wrap native ETH as WETH before the Bolt leg. Fee-on-transfer and rebasing tokens are unsupported. The pool rejects a short input payment, but the reported output comes from its pricing calculation. An output transfer fee can reduce the recipient’s actual balance increase.

Call `pool.simulateSwap(tokenIn, amountIn, recipient)` to quote. Its first return value is the output after fees. Use the actual payout recipient because fee discounts depend on it. The quote also depends on the oracle bid or ask, base reserves, and the pool’s exposure-dependent fee. A missing or expired oracle price makes the pool unavailable for that quote. During execution the pool also checks its blacklist against `tx.origin`, its caller, and the recipient.

The adapter passes zero for the pool’s `minBaseOut`. The enclosing router must enforce the user’s deadline and minimum output using the expected asset delivered to the recipient.

## Tests

The local tests exercise the callback checks. The fork tests compare fills with `simulateSwap` and check both the spending and receiving balances. They fork Arbitrum One at block 528909000 and read `RPC_42161`, falling back to a public archive endpoint when it is unset. Run from the repository root.

```sh
forge test --match-path 'test/adapters/bolt/*' -vv
```
