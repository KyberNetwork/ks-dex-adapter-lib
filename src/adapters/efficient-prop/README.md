# Efficient PropAMM listing adapter

Executes exact-input trades of an Efficient PropAMM listing, using input already held by the adapter, through the front the listing trades on, either direction of the listing's pair. Output is paid directly to the supplied recipient; unused input is zero on success, since every route fills the whole input or reverts. A chain's native coin is unsupported.

A listing's door sits at a CREATE2 address its door factory derives from the listing id (`doorOf(listing)`). The companion `efficient-prop` source lists one pool per door, with the listing's door as the pool address, and carries the front and the listing in the pool's data. It lists a listing only where its maker's desk contract is in its config's `approvedDesks`, which is empty by default.

The front and its door factory have one address on every chain, each chain's own build behind it. The adapter holds no address and no chain-specific rule, so the same code is deployed on each chain, one deployment a chain:

| Contract | Address | Ethereum | Base | BNB Chain |
|---|---|---|---|---|
| Front (proxy) | `0x0000000000403aeB66691063CC2fD42E71d6AcD6` | [deployed](https://etherscan.io/address/0x0000000000403aeB66691063CC2fD42E71d6AcD6) | [deployed](https://basescan.org/address/0x0000000000403aeB66691063CC2fD42E71d6AcD6) | [deployed](https://bscscan.com/address/0x0000000000403aeB66691063CC2fD42E71d6AcD6) |
| Listing-door factory | `0x39eD9993449C96503f6a629cCD2BB5F132D7cc93` | [deployed](https://etherscan.io/address/0x39eD9993449C96503f6a629cCD2BB5F132D7cc93) | [deployed](https://basescan.org/address/0x39eD9993449C96503f6a629cCD2BB5F132D7cc93) | [deployed](https://bscscan.com/address/0x39eD9993449C96503f6a629cCD2BB5F132D7cc93) |

Ethereum and BNB Chain run the builder build, where a maker's update lands only in a block a builder builds with it. Base runs the storage build, where a maker's word stands in storage until it ends.

## Data and fill

Encode `data = abi.encode(front, listing)`: two words, the listing a 24-bit id. The data is the companion source's own, so the adapter decodes its words as they are and validates none of them. The adapter never calls the door.

The adapter reads `front.payPoolOf(listing)`. The read stays on chain, not in `data`: the front's answer for a listing changes when the listing's operator sets or clears its credit mode (`setCreditMode`), and the paid entry refuses a listing whose credit mode was set after the answer, so a route built on an earlier answer would revert whole.
- Where it names a pool (a listing with no credit mode), the adapter transfers `amountIn` to that pool and calls the paid entry, `swapExactInPaid(tokenIn, tokenOut, amountIn, 1, recipient, block.timestamp, listing)`, in the same frame with no call between. No approval is given. The front proves the payment by the pool's balance, so a fee-on-transfer input, which lands short, reverts the hop unless the pool holds untracked balance that covers the fee.
- Where it is zero, the adapter approves the front for exactly `amountIn` and calls the named entry, `swapSender`, with the same arguments. The front pulls exactly that amount, so the approval ends at zero.
- On a listing with a credit mode the front fills from the pool's custody where that pays the whole output, and otherwise sends the input to the pool's own swap (its credit route), which may borrow the output inside the fill and pays `recipient` itself. The front puts no gas cap on that call and the adapter forwards all of its gas; a call too short of gas for the route reverts with the front's `GasShort()`, the caller's limit, as the credit fork test below meets one gas under the least call gas that passes.

The door is not used: it is a forwarder to the front's own two entries and adds gas, and a fill through the front meets the same fence and price checks. An executor that approves only immutable contracts gains nothing from the door, which max-approves the front itself.

The front validates the pair and refuse a size the listing does not fill now with the listing's own error, which reverts the whole route; the adapter neither catches nor rewrites it. The enclosing Kyber router must enforce its overall minimum output and deadline: the adapter passes a minimum output of 1 and this block's timestamp. The adapter reads neither token symbols nor decimals, and does not support fee-on-transfer or rebasing tokens.

## Limits

- **The block.** On Ethereum and BNB Chain a listing fills only in a block in which its maker's update landed ahead of the fill; a builder places it there. In any other block the door quotes no size (`NoFill`) and a fill reverts with the front's `NoWord()` (or, the block after a quote that carries, `StalePull()` or `AnchorExpired()`), and the taker pays the gas used up to the revert. The companion source quotes a listing for its next block alone. On BNB Chain the builder that places a desk's update (48 Club) places it ahead of bundles alone, so a route through these listings goes to it as a bundle, never to the public mempool; the companion source quotes a BNB Chain front only where its config states that (`bundleOnly`). On Base a listing fills in any block while its maker's word stands.
- **The tip cap.** A listing may cap the priority fee per gas it fills at, and a fill above the cap reverts with `TipCapped()`. On Ethereum and BNB Chain a cap of 0 means no cap; on Base it fills nothing. The companion source carries each listing's cap in the pool's meta (`tipCapWei`) and leaves out a listing whose nonzero cap is under its config's `minTipCapWei` (by default 2 gwei on Ethereum and 0.1 gwei on BNB Chain). A route sent with a tip above a listed cap still reverts.
- **Price sources and tokens.** A listing may read a price source, a contract its operator binds, whose code runs inside the quote and again inside the fill and can tell the two apart. The companion source serves such a listing only where every source it reads is on its config's approved list, which is empty by default. The same holds for a listing's two tokens, which neither the adapter nor the source screens: route through a listing only where its tokens' code cannot change and moves exactly the amounts asked.
- **Gas limits.** The least gas limit that let a fill through this adapter was 21% to 29% above the gas its receipt reports, since each call down to the pool and its lending venue forwards at most 63/64 of the gas left. Set a route's limit at 1.3 times its expected gas or more. A credit route costs several times a custody fill: on the credit fork tests below, 942,791 gas in the adapter's call against 190,226, measured in the test's own frame (slots the test touched first count as warm), and the least call gas that let the route through was 1,055,324.

On Ethereum and BNB Chain each settled fill logs one `Swapped` at the listing's quote contract, with the front's caller as `sender` (the adapter's caller frame). On Base a fill logs the front's `PoolFill` alone.

## Tests

One fuzzed fork test (`test_front`) over both directions of a listing's pair. A test draws a door and a size, asks the door's own `quote` on the state it executes against, fills that size through the adapter and checks that the fill pays exactly the quote, takes the whole input and pays the recipient, with dust of both tokens held by the adapter beforehand left untouched. A size the quote refuses is redrawn (`vm.assume(false)`). With two doors or more, `test_front_coversBothEntries` checks that the set holds a listing the front names a pool for and one it names none for (a listing with a credit mode).

The tests are skipped unless `RPC_1`, `EFFICIENT_PROP_DOOR` (one door or several separated by commas) and `EFFICIENT_PROP_BLOCK` are set, the last a block in which the listings' maker's update landed (on Base, one in which their words stand). `RPC_1` is only the endpoint the tests fork: they check no chain id, so a Base or BNB Chain endpoint forks that chain. With no public block to pin they skip in CI. On Ethereum no block a public node serves holds a maker's update yet, so there `test_front` refuses every size it draws and fails for want of one, and `test_front_coversBothEntries` passes on the four listings' doors (block 26,524,756). The earlier two-mode form passed on a local fork of Ethereum holding the deployed build with four listings (wstETH/WETH with a credit mode, wstETH/USDC, wstETH/USDT and USDT/USDC). Neither has been run on a fork of Base or BNB Chain.

```sh
RPC_1=<Ethereum RPC> EFFICIENT_PROP_DOOR=<door>[,<door>] EFFICIENT_PROP_BLOCK=<block> \
  forge test --match-path 'test/adapters/efficient-prop/EfficientPropAdapter.t.sol' -vv
```

`EfficientPropAdapterCredit.t.sol` fills a credit listing on Ethereum: listing 1, wstETH/WETH, whose pool borrows WETH inside a fill that its custody cannot pay. No block on chain holds that listing's update, so each test lands one in the forked block itself, as its maker and price poster would: the desk's pusher (impersonated) pushes the quote through the desk contract, and the listing's depth and controls words and its price source's kept print are written to storage. The front, the pool, the desk, the source and the lending venue are the chain's. `test_credit_routedFill` fills 0.05 wstETH, past the pool's WETH, which the front routes to the pool's own swap, and checks that the pool's WETH debt rose; `test_credit_custodyFill` fills 0.05 WETH from the pool's wstETH with no borrow; `test_credit_anySize` draws sizes and directions as `test_front` does. Each fill pays exactly the front's quote, takes the whole input, pays the recipient, leaves the adapter's dust of both tokens untouched and leaves no allowance. `test_credit_routedFill_leastGas` finds the least call gas a routed fill passes with, below which the front reverts `GasShort()`, and `test_credit_quoteGas` logs what the quotes the companion source samples cost. They are skipped unless `RPC_1` and `EFFICIENT_PROP_CREDIT_BLOCK` are set, the last a block at which listing 1 has a credit mode and its pool's credit path is on; a node that keeps only recent state takes a recent block. All five pass on a public node at block 26,524,955 (30 Nov 2026), `test_credit_anySize` over 32 runs.

```sh
RPC_1=<Ethereum RPC> EFFICIENT_PROP_CREDIT_BLOCK=<block> \
  forge test --match-path 'test/adapters/efficient-prop/EfficientPropAdapterCredit.t.sol' -vv
```
