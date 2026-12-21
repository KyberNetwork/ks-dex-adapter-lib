# Efficient PropAMM listing adapter

Executes exact-input trades of an Efficient PropAMM listing, using input already held by the adapter, through the front the listing trades on, either direction of the listing's pair. Output is paid directly to the supplied recipient; unused input is zero on success, since every route fills the whole input or reverts. A chain's native coin is unsupported.

A listing's door sits at a CREATE2 address its door factory derives from the listing id (`doorOf(listing)`). The companion `efficient-prop` source lists one pool per door, with the listing's door as the pool address, and carries the front and the listing in the pool's data. It lists a listing only where its maker's desk contract is in its config's `approvedDesks`, which is empty by default.

The front proxy and core protocol contracts hold deterministic addresses across the five production chains, with each chain's own build behind the front proxy; the fee-door factory is deployed per chain. The adapter holds no address and no chain-specific rule, so the same code is deployed on each chain, one deployment a chain:

| Contract | Address | Ethereum (`1`) | Base (`8453`) | BNB Chain (`56`) | Arbitrum One (`42161`) | Robinhood Chain (`4663`) |
|---|---|---|---|---|---|---|
| `PropAMMFront` (deterministic cross-chain proxy) | `0x0000000000aA12e24c43369A03A4b916D3Cd7CED` | [deployed](https://etherscan.io/address/0x0000000000aA12e24c43369A03A4b916D3Cd7CED) | not yet deployed | [deployed](https://bscscan.com/address/0x0000000000aA12e24c43369A03A4b916D3Cd7CED) | not yet deployed | not yet deployed |
| `ListingDoors` (door factory) | `0x96aff8335B2Ad024557885e76338A519DE788e95` | [deployed](https://etherscan.io/address/0x96aff8335B2Ad024557885e76338A519DE788e95) | not yet deployed | [deployed](https://bscscan.com/address/0x96aff8335B2Ad024557885e76338A519DE788e95) | not yet deployed | not yet deployed |
| `PropAMMSwapDoor` | `0x2602b4eCe95f2c2Eb39b11012Bd9E90320280cb1` | [deployed](https://etherscan.io/address/0x2602b4eCe95f2c2Eb39b11012Bd9E90320280cb1) | not yet deployed | [deployed](https://bscscan.com/address/0x2602b4eCe95f2c2Eb39b11012Bd9E90320280cb1) | not yet deployed | not yet deployed |
| `PropAMMFeeDoors` (fee-door factory) | `0xe58e2a94d84ad2366964e4aACa917fc375fd4C1f` | [deployed](https://etherscan.io/address/0xe58e2a94d84ad2366964e4aACa917fc375fd4C1f) | not yet deployed | not yet deployed | not yet deployed | not yet deployed |

Core protocol contracts live on all five chains (`1`, `8453`, `56`, `42161`, `4663`):
- `FLAMMFactory`: `0x3a3c16fc371CE630Dd4E672b7fDEC632DAD7Ea69`
- `PropAMMLauncher`: `0x2E95bEe8dC99C8d3B39960b18692F618de3becc9`
- `MMRouter`: `0x45B01A518de2742F21f7083ef6A8cd90622f249b`
- `PriceFeed`: `0x45f0A880759A4F8dc15e3d7840A44C07Afa82dC6`

BNB Chain (`56`) BAP-710 block door:
- `PropAMMBlockDoor`: `0x5c763d9c322ab8E6e5EF550d4B9793aE67b9E93d` (live on BNB Chain)

The current `FLAMMFactory` (`0x3a3c16fc371CE630Dd4E672b7fDEC632DAD7Ea69`) and `PropAMMSwapDoor` (`0x2602b4eCe95f2c2Eb39b11012Bd9E90320280cb1`) are deployed on Ethereum; credit-mode listings on `poolCodeVersion() == 5` pools use this same adapter. No per-listing fee door is opened on chain yet, so fee-door routing stays off until a listing's fee door is deployed and verified.

The adapter holds no hardcoded front or factory address and fills listings of either front build with the same code.

Ethereum (`1`, `laneKind=0`, `clockMode=0`, 12 s blocks) and BNB Chain (`56`, `laneKind=2`, `clockMode=3`, 450 ms blocks; reads whole seconds until BEP-706 is active on-chain) run the builder build (desk code hash `0x531dbe74…9e07`), where a maker's update lands only in a block a builder builds with it. Base (`8453`, `laneKind=1`, `clockMode=2`, 200 ms blocks via `BaseTime`), Arbitrum One (`42161`, `laneKind=1`, `clockMode=0`, sub-second blocks (varies with activity, whole-second timestamp)), and Robinhood Chain (`4663`, `laneKind=1`, `clockMode=0`, sub-second blocks (varies with activity, whole-second timestamp)) target the storage build (provisional packed-desk code hash `0xade6bed4…aef0`, to be confirmed on-chain once the L2 storage fronts deploy), where a maker's word stands in storage until it ends.

## Data and fill

Encode `data` as 2, 3, 4, or 5 ABI words (any other length reverts `InvalidDataLength`; a listing id of 0 or above `type(uint24).max` reverts `InvalidListing`):
- 2 words (64 bytes): `abi.encode(front, listing)` — direct front route.
- 3 to 5 words (96, 128, or 160 bytes): `abi.encode(front, listing, feeDoor[, extraFeePpm[, minAmountOut]])`.

When `feeDoor != address(0)`, the adapter takes the **fee door route**:
- Verifies `feeDoor` holds contract bytecode and is not an EIP-7702 delegation (`FeeDoorNoCode(feeDoor)`), and that `feeDoor.FRONT()` and `feeDoor.LISTING()` match data words 0 and 1 (`FeeDoorMismatch(feeDoor)`), before any approval or transfer.
- Approves `feeDoor` for exactly `amountIn` (`forceApprove`) and calls `IPropAMMFeeDoor(feeDoor).swapWithExtraFees(tokenIn, tokenOut, amountIn, minOut, block.timestamp, extraFeePpm)`, where word 3 (0-indexed; 4th word, bytes 96..127: `extraFeePpm`, written per swap by the router's encoder; omitted defaults to `0`) is the alpha fee and omitted or zero `minAmountOut` defaults to `1`.
- The door enforces `minAmountOut` on the net output (`gross - floor(gross * min(extraFeePpm, 50_000) / 1_000_000)`) and trims any `extraFeePpm` above 50,000 ppm (5%) rather than reverting. On a credit listing the door's own path is the pull, so the adapter never pushes input ahead of the call.
- Because `swapWithExtraFees` pays the net to `msg.sender`, the adapter forwards `amountOut` to `recipient` when `recipient != address(this)`.

When `data` is 2 words or `feeDoor == address(0)`, the adapter takes the **front route**:

The adapter reads the listing's `creditMode` and `pool` in a single `doorView(listing)` call. That read stays on chain, not in `data`: the listing's operator sets or clears its credit mode (`setCreditMode`), so a route built on an earlier answer could take the wrong entry. The adapter declares only the view's leading fields, through `creditMode`, so it decodes the view of each front build.
- On a listing with a credit mode (1 to 3), the adapter always fills through the front's allowance entry, `swapSender(tokenIn, tokenOut, amountIn, minOut, recipient, block.timestamp, listing)`, even when `doorView(listing).pool` is nonzero. The front moves the input inside its own call, so a refusal reverts the transfer with it, whatever a caller above the adapter does with the revert.
- On a listing with no credit mode where `doorView(listing).pool` is nonzero, the adapter transfers `amountIn` to that pool and calls the front's paid entry, `swapExactInPaid`, with the same arguments and nothing between the two.
- Where `doorView(listing).pool` is zero (a listing never reserved), the adapter takes the allowance entry, which refuses it.
- On both entries, `minOut` is decoded from word 4 when `data` is 5 words and defaults to `1` when omitted or zero.

On the allowance entry the adapter approves the front for exactly `amountIn` (`forceApprove`, which sets a token that refuses a nonzero-to-nonzero approval to zero first). The entry pulls the whole input or reverts, so no allowance to the front outlives the call. The adapter keeps no standing approval: it runs in the executor's frame, which holds tokens between calls, and the front it approves is named by `data`, which the adapter does not check, so a standing approval would outlive the call to whatever contract a route named.
- On a listing with a credit mode the front fills from the pool's custody where that pays the whole output, and otherwise sends the input to the pool's own swap (its credit route), which may borrow the output inside the fill and pays `recipient` itself. The front puts no gas cap on that call and the adapter forwards all of its gas; a call too short of gas for the route reverts with the front's `GasShort()`, the caller's limit.

The door is not used: it is a forwarder to the front's entries and adds gas, and a fill through the front meets the same fence and price checks. The front is a proxy: an executor that approves only immutable contracts gains nothing from the door, which max-approves the front itself.

The front validates the pair and refuses a size the listing does not fill now with the listing's own error, which reverts the whole route; the adapter neither catches nor rewrites it. The enclosing Kyber router must enforce its overall minimum output and deadline: when word 4 is omitted or zero the adapter passes a minimum output of 1, and it passes this block's timestamp. The adapter reads neither token symbols nor decimals, and does not support fee-on-transfer or rebasing tokens.

## Limits

- **The block.** On Ethereum and BNB Chain a listing fills only in a block in which its maker's update landed ahead of the fill; a builder places it there. In any other block the door quotes no size (`NoFill`) and a fill reverts with the front's `NoWord()` (or, on a carry-enabled listing in the block after a carried quote, `StalePull()` or `AnchorExpired()`; Ethereum listing 1 has carry off), and the taker pays the gas used up to the revert. The companion source quotes a listing for its next block alone. On BNB Chain the block builder that places a desk's update places it ahead of bundles alone, so a route through these listings goes to it as a bundle, never to the public mempool; the companion source quotes a BNB Chain front only where its config states that (`bundleOnly`). On the storage chains (Base, Arbitrum One, Robinhood Chain) a listing fills in any block while its maker's word stands.
- **The tip cap.** A listing may cap the priority fee per gas it fills at, and a fill above the cap reverts with `TipCapped()`. On Ethereum and BNB Chain a cap of 0 means no cap; on the storage chains (Base, Arbitrum One, Robinhood Chain) it fills nothing. The companion source carries each listing's cap in the pool's meta (`tipCapWei`) and leaves out a listing whose nonzero cap is under its config's `minTipCapWei` (by default 2 gwei on Ethereum and 0.1 gwei on BNB Chain). A route sent with a tip above a listed cap still reverts.
- **Price sources and tokens.** A listing may read a price source, a contract its operator binds, whose code runs inside the quote and again inside the fill and can tell the two apart. The companion source serves such a listing only where every source it reads is on its config's approved list, which is empty by default. The same holds for a listing's two tokens, which neither the adapter nor the source screens: route through a listing only where its tokens' code cannot change and moves exactly the amounts asked.
- **Gas limits.** The least gas limit that let a fill through this adapter was 21% to 29% above the gas its receipt reports, since each call down to the pool and its lending venue forwards at most 63/64 of the gas left. Set a route's limit at 1.3 times its expected gas or more. A credit route costs several times a custody fill, so set its limit from a simulation of the route.

On Ethereum and BNB Chain each settled fill logs one `Swapped` at the listing's quote contract, with the front's caller as `sender` (the adapter's caller frame). On the storage chains (Base, Arbitrum One, Robinhood Chain) a fill logs the front's `PoolFill` alone.

## Tests

`EfficientPropAdapter.t.sol` holds four fuzzed Ethereum fork cases (`test_custodyMode_wstETHToUSDC`, `test_custodyMode_USDCToWstETH`, `test_creditMode_WETHToWstETH`, `test_creditMode_wstETHToWETH`). Its `FRONT`, `CUSTODY`, `CREDIT`, and `BLOCK` constants default to zero (skipping the fork suite when unset). Its `_land` helper seeds version-2 controls (full 32-bit key epoch in bits 136-167 and a fresh consent nonce), writes the listing's kept price print in `StorkPrintSource` or `PrintSourceBase` layout, and pushes a 55-byte `PropAMMDesk` quote record carrying the 64-bit high half of the 128-bit quote against the 25-word `DoorView`. Each case checks the listing's credit mode and entry (`swapSender` for credit, `swapExactInPaid` for custody), quotes via `front.quoteFrom`, and asserts exact wei output, zero unused input, and untouched adapter dust.

The suite forks through `RPC_1`, and where that is unset or empty (a pull request from a fork gets no secrets) through a public archive endpoint that takes no key.

```sh
RPC_1=<Ethereum RPC> forge test --match-path 'test/adapters/efficient-prop/EfficientPropAdapter.t.sol' -vv
```

`EfficientPropAdapterApproval.t.sol` runs without a fork, against a mock front that names the pool for every listing: a listing with each credit mode takes the allowance entry and pays its pool nothing, on the view of either front build (24 or 25 words); a listing with none takes the paid entry; and each allowance-entry fill leaves no allowance, for a standard token, a USDT-style token, one that returns nothing and one with a 96-bit allowance.

`EfficientPropAdapterFeeDoor.t.sol` runs without a fork against a mock front and faithful `PropAMMFeeDoor` stand-in, pinned to the fill rig's swap bytes and the fee door's net/cap/rounding vectors: plain and credit listings through `swapWithExtraFees`, credit-listing pull and caught-revert isolation, minimum held on net, ceiling trim at 50,000 ppm without reverting, zero-fee plain path, `recipient == address(adapter)`, approval token kinds, empty `feeDoor` routing to the front, codeless / EIP-7702 fee door refusal (`FeeDoorNoCode`), mismatched `FRONT()` / `LISTING()` refusal (`FeeDoorMismatch`), `InvalidListing` bounds checks on front and door routes (including `type(uint24).max` acceptance), 5-word `minAmountOut` enforcement on custody and credit front routes (note: 5-word `data` with `feeDoor == address(0)` and `minAmountOut > output` previously ignored word 4 and now reverts as intended), and single `doorView` pool resolution without calling `payPoolOf`.
