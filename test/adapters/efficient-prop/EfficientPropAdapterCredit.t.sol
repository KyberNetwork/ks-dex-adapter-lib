// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'openzeppelin-contracts/contracts/interfaces/IERC20.sol';

import 'src/adapters/efficient-prop/EfficientPropAdapter.sol';

/// @notice Test-only views of the deployed front, with the front's exact signatures.
interface IPropAMMFrontTestViews {
  /// @notice A listing as the front's `doorView` answers it.
  struct DoorView {
    uint256 pairWord;
    address token0;
    address token1;
    address pool;
    uint8 baseIndex;
    uint8 quoteIndex;
    uint8 flags;
    uint32 keyEpoch;
    uint32 desk;
    uint8 wordIndex;
    uint8 scopes;
    uint32 fenceBidPpm;
    uint32 fenceAskPpm;
    uint16 tipCap;
    uint8 confMul;
    uint8 creditMode;
    uint48 bidFillMs;
    uint48 askFillMs;
    uint256 ticket;
    uint256 word;
    uint256[4] depth;
  }

  function doorView(uint24 listing) external view returns (DoorView memory);

  function deskCellOf(uint32 desk) external view returns (address);

  /// @notice What `swapSender` pays now: on the credit route, the pool's own preview.
  function quoteFrom(address tokenIn, address tokenOut, uint256 amountIn, uint24 listing)
    external
    view
    returns (uint256);

  /// @notice With bit 253 of `tip` set, a size the front's plan routes to the pool's own swap
  ///         answers its planned output tagged with bit 255; a size it fills inside the pool's
  ///         custody answers untagged.
  function quoteFrom(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint24 listing,
    uint256 tip,
    address taker
  ) external view returns (uint256);
}

/// @notice Test-only views of a listing's pool and its price feed.
interface ICreditPoolTestViews {
  function priceFeed() external view returns (address);

  function position(uint8 token)
    external
    view
    returns (uint256 held, uint256 supplied, uint256 posted, uint256 owed);
}

interface IUsdFeedTestViews {
  function usd(address token) external view returns (uint256 usdWad, uint48 observedAt);
}

/// @notice Fork tests of a credit listing on Ethereum: listing 1 of the front, wstETH/WETH, whose
///         credit mode sends a fill that the pool's custody cannot pay to the pool's own swap,
///         which borrows the output inside the fill. The front names no pool for such a listing
///         (`payPoolOf` is zero), so the adapter fills it through `swapSender`.
///
/// Ethereum's front is a builder build: a listing fills only in a block in which its maker's update
/// landed, and no block on chain yet holds one for this listing. So each test lands that update
/// itself, in the forked block, as the maker and the price poster would: the desk's pusher
/// (impersonated) pushes the listing's quote through the desk contract, and the listing's depth and
/// controls words and its price source's kept print are written to storage. Everything else is the
/// chain's: the deployed front, pool, desk and price source, the pool's feed, and the lending venue
/// the pool borrows from. Each fill is checked against the front's own quote in the same state, to
/// the wei, and against the balances it moves: the recipient's, the adapter's and the pool's debt.
///
/// The tests are skipped unless both are set:
/// - `RPC_1`: an Ethereum endpoint (an empty value counts as unset);
/// - `EFFICIENT_PROP_CREDIT_BLOCK`: a block at which listing 1 has a credit mode and its pool's
///   credit path is on.
contract EfficientPropAdapterCreditTest is Test {
  using TokenHelper for address;

  /// @dev Ethereum's front and its credit listing.
  IPropAMMFrontTestViews constant FRONT =
    IPropAMMFrontTestViews(0x0000000000403aeB66691063CC2fD42E71d6AcD6);
  uint24 constant LISTING = 1;
  /// @dev The listing's price source, a kept-print source: storage slot 0 holds the kept print,
  ///      [0-47] the base leg's time, ms | [64-111] the quote leg's, ms | [112-127] the pair
  ///      confidence, 0.1 bp | [128-190] the base price | [191-253] the quote price, each 8
  ///      decimals.
  address constant SOURCE = 0x8f8F0f5c14F11024DBa87D3737Dd1c403F7d8D9B;
  /// @dev The front's ERC-7201 namespace and its listing records' index in it; a record's words 3
  ///      to 6 are the bid and ask depth words, word 7 the controls.
  uint256 constant BASE = 0xca023b73b2185d1ba92ba3c09f7870c56c9bdadd91407b68ebb408947da60b00;
  uint256 constant RECORDS = 18;
  uint256 constant PLAN_ONLY = 1 << 253;
  uint256 constant ROUTED = 1 << 255;
  uint256 constant DUST = 12_345;

  EfficientPropAdapter adapter;
  address recipient = makeAddr('recipient');
  address pool;
  address base;
  address quote;

  function setUp() public {
    string memory rpc = vm.envOr('RPC_1', string(''));
    uint256 blockNumber = vm.envOr('EFFICIENT_PROP_CREDIT_BLOCK', uint256(0));
    if (bytes(rpc).length == 0 || blockNumber == 0) {
      vm.skip(true, 'set RPC_1 and EFFICIENT_PROP_CREDIT_BLOCK');
      return;
    }
    vm.createSelectFork(rpc, blockNumber);
    adapter = new EfficientPropAdapter();

    IPropAMMFrontTestViews.DoorView memory v = FRONT.doorView(LISTING);
    assertGt(v.creditMode, 0, 'listing 1 has a credit mode at this block');
    assertEq(
      IPropAMMFront(address(FRONT)).payPoolOf(LISTING), address(0), 'the front names no pool'
    );
    pool = v.pool;
    // the pair's base is token 0 where the pair word's bit 8 is set
    (base, quote) = v.pairWord & (1 << 8) != 0 ? (v.token0, v.token1) : (v.token1, v.token0);
    _land(v);
  }

  /// @dev The base in (wstETH, the pool holding almost no WETH): the front routes the fill to the
  ///      pool's own swap, which borrows the WETH it pays inside the fill.
  function test_credit_routedFill() public {
    (uint256 owedBefore, uint256 heldBefore) = _debt(quote);
    uint256 out = _fill(base, quote, 0.05 ether, true);
    (uint256 owedAfter,) = _debt(quote);
    assertGt(out, heldBefore, "past the pool's custody of the output");
    assertGt(owedAfter, owedBefore, 'the pool borrowed the output inside the fill');
  }

  /// @dev The quote in (WETH, the pool holding wstETH): a size the pool's custody pays fills there,
  ///      through the same allowance entry, with no borrow.
  function test_credit_custodyFill() public {
    (uint256 owedBefore,) = _debt(base);
    _fill(quote, base, 0.05 ether, false);
    (uint256 owedAfter,) = _debt(base);
    assertEq(owedAfter, owedBefore, 'no borrow on a custody fill');
  }

  /// @dev Either direction, a size drawn evenly across nine powers of ten around one whole input
  ///      token: a size the front fills, from custody or by the route, fills through the adapter at
  ///      its quote, and one the front refuses is redrawn (`vm.assume(false)`), as in `test_front`.
  function test_credit_anySize(uint256 amountIn, uint256 exponent, bool baseIn) public {
    (address tokenIn, address tokenOut) = baseIn ? (base, quote) : (quote, base);
    exponent = bound(exponent, 12, 20);
    amountIn = bound(amountIn, 10 ** exponent, 10 ** (exponent + 1) - 1);
    uint256 plan;
    try FRONT.quoteFrom(tokenIn, tokenOut, amountIn, LISTING, PLAN_ONLY, address(adapter)) returns (
      uint256 p
    ) {
      plan = p;
    } catch {
      vm.assume(false);
    }
    uint256 out;
    try FRONT.quoteFrom(tokenIn, tokenOut, amountIn, LISTING) returns (uint256 o) {
      out = o;
    } catch {
      vm.assume(false);
    }
    vm.assume(out != 0 && plan & ~ROUTED != 0);
    _fill(tokenIn, tokenOut, amountIn, plan & ROUTED != 0);
  }

  /// @dev The least call gas that lets a routed fill through the adapter, found by bisection: at it
  ///      the fill pays the quote, and below it the whole call reverts.
  function test_credit_routedFill_leastGas() public {
    uint256 amountIn = 0.05 ether;
    uint256 expectedOut = FRONT.quoteFrom(base, quote, amountIn, LISTING);
    deal(base, address(adapter), amountIn);
    bytes memory call = abi.encodeCall(
      EfficientPropAdapter.executeEfficientProp,
      (abi.encode(address(FRONT), uint256(LISTING)), amountIn, base, quote, recipient)
    );
    uint256 lo = 100_000;
    uint256 hi = 5_000_000;
    (bool ok,) = _try(call, hi);
    assertTrue(ok, 'fills with 5,000,000 gas');
    while (hi - lo > 1) {
      uint256 mid = (lo + hi) / 2;
      (ok,) = _try(call, mid);
      if (ok) hi = mid;
      else lo = mid;
    }
    bytes memory ret;
    (ok, ret) = _try(call, lo);
    assertFalse(ok);
    emit log_named_uint('least call gas of a routed fill through the adapter', hi);
    emit log_named_bytes('revert data one gas below it', ret);
    (, ret) = _try(call, hi);
    (, uint256 out) = abi.decode(ret, (uint256, uint256));
    assertEq(out, expectedOut, 'fill output at the least gas is the quote');
  }

  /// @dev What the quotes the source samples a credit listing with cost: the plan read and the
  ///      quote of a routed size (the pool's own preview) and of a custody size, each asked first
  ///      and again, as a multicall of sizes asks them.
  function test_credit_quoteGas() public {
    uint256[6] memory used;
    for (uint256 i; i < 2; ++i) {
      uint256 g = gasleft();
      FRONT.quoteFrom(base, quote, 0.05 ether, LISTING, PLAN_ONLY, address(adapter));
      used[i] = g - gasleft();
      g = gasleft();
      assertGt(FRONT.quoteFrom(base, quote, 0.05 ether, LISTING), 0);
      used[2 + i] = g - gasleft();
      g = gasleft();
      assertGt(FRONT.quoteFrom(quote, base, 0.05 ether, LISTING), 0);
      used[4 + i] = g - gasleft();
    }
    emit log_named_uint('plan read, routed size, first', used[0]);
    emit log_named_uint('plan read, routed size, again', used[1]);
    emit log_named_uint('quote, routed size (the pool preview), first', used[2]);
    emit log_named_uint('quote, routed size (the pool preview), again', used[3]);
    emit log_named_uint('quote, custody size, first', used[4]);
    emit log_named_uint('quote, custody size, again', used[5]);
  }

  /// @dev Quote `amountIn` at the front, check the plan's route, fill it through the adapter with
  ///      dust of both tokens already in the adapter, and check the fill against the quote and the
  ///      balances it moves.
  function _fill(address tokenIn, address tokenOut, uint256 amountIn, bool routed)
    internal
    returns (uint256 amountOut)
  {
    uint256 plan =
      FRONT.quoteFrom(tokenIn, tokenOut, amountIn, LISTING, PLAN_ONLY, address(adapter));
    assertEq(plan & ROUTED != 0, routed, "the front's plan routes the size as expected");
    uint256 expectedOut = FRONT.quoteFrom(tokenIn, tokenOut, amountIn, LISTING);
    assertGt(expectedOut, 0, 'the front fills the size');
    // a size the plan fills from custody answers the custody fill's output, the quote's own
    if (!routed) assertEq(plan, expectedOut, 'the custody plan is the quote');

    deal(tokenIn, address(adapter), amountIn + DUST);
    deal(tokenOut, address(adapter), DUST);
    uint256 recipientBefore = tokenOut.balanceOf(recipient);

    uint256 g = gasleft();
    uint256 amountUnused;
    (amountUnused, amountOut) = adapter.executeEfficientProp(
      abi.encode(address(FRONT), uint256(LISTING)), amountIn, tokenIn, tokenOut, recipient
    );
    emit log_named_uint('adapter call gas', g - gasleft());

    assertEq(amountOut, expectedOut, 'fill output is the quote');
    assertEq(amountUnused, 0, 'a fill takes the whole input');
    assertEq(tokenOut.balanceOf(recipient) - recipientBefore, amountOut, 'paid to recipient');
    assertEq(tokenIn.balanceOf(address(adapter)), DUST, 'whole input spent, dust stays');
    assertEq(tokenOut.balanceOf(address(adapter)), DUST, 'output dust untouched');
    assertEq(IERC20(tokenIn).allowance(address(adapter), address(FRONT)), 0, 'no allowance left');
  }

  /// @dev One attempt of `call` with `gas`, the state put back after it.
  function _try(bytes memory call, uint256 gas) internal returns (bool ok, bytes memory ret) {
    uint256 snap = vm.snapshotState();
    (ok, ret) = address(adapter).call{gas: gas}(call);
    vm.revertToState(snap);
  }

  /// @dev The pool's debt of `token` and its custody of it.
  function _debt(address token) internal view returns (uint256 owed, uint256 held) {
    IPropAMMFrontTestViews.DoorView memory v = FRONT.doorView(LISTING);
    uint8 i = token == base ? v.baseIndex : v.quoteIndex;
    (,,, owed) = ICreditPoolTestViews(pool).position(i);
    held = token.balanceOf(pool);
  }

  /// @dev The maker's update of listing 1 in this block, as its desk's pusher and the price poster
  ///      land it: the price source's kept print at the pool feed's prices, now; the listing's
  ///      depth (one wide rung each side) and controls; then the desk's quote at that print, pushed
  ///      by the pusher for this block and its coinbase.
  function _land(IPropAMMFrontTestViews.DoorView memory v) internal {
    uint256 nowMs = block.timestamp * 1000;
    IUsdFeedTestViews feed = IUsdFeedTestViews(ICreditPoolTestViews(pool).priceFeed());
    (uint256 baseUsd,) = feed.usd(base);
    (uint256 quoteUsd,) = feed.usd(quote);
    uint256 pa = baseUsd / 1e10;
    uint256 pb = quoteUsd / 1e10;
    vm.store(
      SOURCE,
      bytes32(0),
      bytes32(nowMs | (nowMs << 64) | (uint256(30) << 112) | (pa << 128) | (pb << 191))
    );
    // the front's price of the pair: the cross at 12 decimals, in its unit of 10^24
    uint256 p36 = pa * 1e12 / pb * 1e24;

    uint256 rec = uint256(keccak256(abi.encode(uint256(LISTING), BASE + RECORDS)));
    uint256 epoch8 = v.keyEpoch & 0xff;
    // depth word 0: version 1, the key epoch, a nonce a minute old, 30 days' life, one rung of
    // 65,535 x 10^4 board units at no offset
    uint256 depth = 1 | (epoch8 << 4) | ((nowMs - 60_000) << 12)
      | ((block.timestamp + 30 days) << 60) | (uint256(4) << 112) | (uint256(65_535) << 120);
    vm.store(address(FRONT), bytes32(rec + 3), bytes32(depth));
    vm.store(address(FRONT), bytes32(rec + 4), bytes32(0));
    vm.store(address(FRONT), bytes32(rec + 5), bytes32(depth));
    vm.store(address(FRONT), bytes32(rec + 6), bytes32(0));
    // controls: version 1, the key epoch, nonce 1, both rate caps 10^30 quote base units a second
    // (100,000 x 10^25), a 255 s burst
    uint256 rate = (uint256(25) << 18) | 100_000;
    vm.store(
      address(FRONT),
      bytes32(rec + 7),
      bytes32(
        1 | (epoch8 << 8) | (uint256(1) << 16) | (rate << 80) | (rate << 104)
          | (uint256(255) << 128)
      )
    );

    address desk = FRONT.deskCellOf(v.desk);
    uint256 deskWord = uint256(vm.load(desk, bytes32(uint256(1))));
    uint256 e;
    uint256 m = p36 / 1e24;
    while (m >> e >= 1 << 26) {
      ++e;
    }
    m >>= e;
    if (block.coinbase == address(0)) vm.coinbase(makeAddr('builder'));
    // the quote record: no flags, the pair slot, the desk epoch, version 1, 50 ppm skews, the
    // price, on with a 60 s life, the maker time now, the block's coinbase and number
    bytes memory q = abi.encodePacked(
      uint8(0),
      v.wordIndex,
      uint32((deskWord >> 160) & 0x7fffffff),
      uint16(1),
      uint16(50),
      uint32((e << 26) | m),
      uint16((1 << 10) | 60),
      uint48(nowMs),
      uint16(50),
      block.coinbase,
      uint32(block.number)
    );
    assertEq(q.length, 48);
    vm.prank(address(uint160(deskWord)));
    (bool ok,) = desk.call(q);
    assertTrue(ok);
    // a push never reverts: its pair slot's quote word, stamped with this block, says it landed
    uint256 word = uint256(vm.load(desk, bytes32(0x100 + uint256(v.wordIndex))));
    assertEq(word & 0xffffffff, block.number & 0xffffffff, 'the desk quote landed in this block');
  }
}
