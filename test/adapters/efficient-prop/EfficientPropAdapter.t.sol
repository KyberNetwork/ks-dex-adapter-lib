// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'openzeppelin-contracts/contracts/interfaces/IERC20.sol';
import 'openzeppelin-contracts/contracts/interfaces/IERC20Metadata.sol';
import 'solady/utils/CREATE3.sol';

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

  /// @notice What `swapSender` pays now. Reverts where the listing does not fill `amountIn`.
  function quoteFrom(address tokenIn, address tokenOut, uint256 amountIn, uint24 listing)
    external
    view
    returns (uint256);
}

interface ICreditPoolTestViews {
  function priceFeed() external view returns (address);
}

interface IUsdFeedTestViews {
  function usd(address token) external view returns (uint256 usdWad, uint48 observedAt);
}

/// @notice Fork test of the adapter against Ethereum's front, one fuzzed test over both
///         directions of two listings: 2 (wstETH/USDC, filled from the pool's custody) and 1
///         (wstETH/WETH, a credit listing). The adapter fills the custody listing through the paid entry
///         and the credit listing through `swapSender`.
///
/// Ethereum's front is a builder build: a listing fills only in a block in which its maker's
/// update landed. The test lands that update itself, in the forked block, as the maker and the
/// price poster would: the desk's pusher (impersonated) pushes the listing's quote through the desk
/// contract, and the listing's depth and controls words and its price source's kept print are
/// written to storage. Everything else is the chain's. Each fill is checked against the front's own
/// quote in the same state, to the wei, never against a tolerance.
///
/// The quote is both the oracle and the feasibility filter: a size the listing refuses is redrawn
/// (`vm.assume(false)`). `test_front_fillsKnownSizes` fails unless the front fills a fixed size in
/// every direction, so a state in which every size is refused cannot pass.
///
/// The test is skipped unless `RPC_1`, an Ethereum endpoint, is set (an empty value counts as
/// unset). `BLOCK` is a block constant: a node that keeps only recent state needs it set to a
/// recent block (`EFFICIENT_PROP_BLOCK` overrides it).
contract EfficientPropAdapterTest is Test {
  using TokenHelper for address;

  IPropAMMFrontTestViews constant FRONT =
    IPropAMMFrontTestViews(0x0000000000403aeB66691063CC2fD42E71d6AcD6);
  uint24 constant CUSTODY = 2;
  uint24 constant CREDIT = 1;
  uint256 constant BLOCK = 26_556_555;
  /// @dev The front's ERC-7201 namespace and its listing records' index in it; a record's words 3
  ///      to 6 are the bid and ask depth words, word 7 the controls.
  uint256 constant STORE = 0xca023b73b2185d1ba92ba3c09f7870c56c9bdadd91407b68ebb408947da60b00;
  uint256 constant RECORDS = 18;
  uint256 constant DUST = 12_345;

  EfficientPropAdapter adapter;
  address recipient = makeAddr('recipient');

  function setUp() public {
    string memory rpc = vm.envOr('RPC_1', string(''));
    if (bytes(rpc).length == 0) {
      vm.skip(true, 'set RPC_1');
      return;
    }
    vm.createSelectFork(rpc, vm.envOr('EFFICIENT_PROP_BLOCK', BLOCK));
    adapter = new EfficientPropAdapter();
    _land(CUSTODY);
    _land(CREDIT);
  }

  /// @dev Either direction of either listing, a size drawn evenly across nine powers of ten around
  ///      one whole input token, since a listing fills a narrow band of sizes that an even draw
  ///      over the whole range would rarely reach.
  function test_front(uint256 amountIn, uint256 exponent, bool token0In, bool credit) public {
    uint24 listing = credit ? CREDIT : CUSTODY;
    IPropAMMFrontTestViews.DoorView memory v = FRONT.doorView(listing);
    (address tokenIn, address tokenOut) = token0In ? (v.token0, v.token1) : (v.token1, v.token0);
    uint256 decimals = IERC20Metadata(tokenIn).decimals();
    exponent = bound(exponent, decimals > 6 ? decimals - 6 : 0, decimals + 2);
    amountIn = bound(amountIn, 10 ** exponent, 10 ** (exponent + 1) - 1);
    try FRONT.quoteFrom(tokenIn, tokenOut, amountIn, listing) returns (uint256 out) {
      if (out == 0) vm.assume(false);
    } catch {
      // The listing refuses this size, so there is no fill to reproduce. Reject the seed: a
      // return would pass and leave the adapter unexercised.
      vm.assume(false);
    }
    _fill(tokenIn, tokenOut, amountIn, listing);
  }

  /// @dev Every direction of both listings fills at one of a few fixed sizes (a hundredth of
  ///      a whole input token up to a hundred), so the fuzz above cannot pass on a state
  ///      that refuses everything.
  function test_front_fillsKnownSizes() public {
    bool creditFilled;
    uint256[7] memory hundredths = [uint256(1), 5, 20, 100, 500, 2000, 10_000];
    for (uint24 listing = CREDIT; listing <= CUSTODY; ++listing) {
      IPropAMMFrontTestViews.DoorView memory v = FRONT.doorView(listing);
      for (uint256 d; d < 2; ++d) {
        (address tokenIn, address tokenOut) = d == 0 ? (v.token0, v.token1) : (v.token1, v.token0);
        uint256 out;
        for (uint256 i; i < 7 && out == 0; ++i) {
          uint256 amountIn = hundredths[i] * 10 ** IERC20Metadata(tokenIn).decimals() / 100;
          try FRONT.quoteFrom(tokenIn, tokenOut, amountIn, listing) returns (uint256 q) {
            if (q != 0) out = _fill(tokenIn, tokenOut, amountIn, listing);
          } catch {}
        }
        // the credit listing's pool borrows its output, which its lending venue may not cover now
        if (listing == CUSTODY) assertGt(out, 0, 'a known size fills the custody listing');
        else if (out != 0) creditFilled = true;
      }
    }
    assertTrue(creditFilled, 'a known size fills the credit listing in some direction');
  }

  /// @dev Both entries of the adapter are exercised at the forked block: the custody listing's
  ///      `payPoolOf` names its pool (the paid entry) and the credit listing's names none (the
  ///      allowance entry, `swapSender`).
  function test_front_bothEntries() public view {
    IPropAMMFront front = IPropAMMFront(address(FRONT));
    assertTrue(front.payPoolOf(CUSTODY) != address(0), 'custody: paid entry');
    assertEq(front.payPoolOf(CREDIT), address(0), 'credit: allowance entry');
  }

  /// @dev Quote `amountIn` at the front, fill it through the adapter with dust of both tokens
  ///      already in the adapter, and check the fill against the quote and the balances it moves.
  function _fill(address tokenIn, address tokenOut, uint256 amountIn, uint24 listing)
    internal
    returns (uint256 amountOut)
  {
    uint256 expectedOut = FRONT.quoteFrom(tokenIn, tokenOut, amountIn, listing);
    assertGt(expectedOut, 0, 'the front fills the size');

    deal(tokenIn, address(adapter), amountIn + DUST);
    deal(tokenOut, address(adapter), DUST);
    uint256 recipientBefore = tokenOut.balanceOf(recipient);

    uint256 amountUnused;
    (amountUnused, amountOut) = adapter.executeEfficientProp(
      abi.encode(address(FRONT), uint256(listing)), amountIn, tokenIn, tokenOut, recipient
    );

    assertEq(amountOut, expectedOut, 'fill output is the quote');
    assertEq(amountUnused, 0, 'a fill takes the whole input');
    assertEq(tokenOut.balanceOf(recipient) - recipientBefore, amountOut, 'paid to recipient');
    assertEq(tokenIn.balanceOf(address(adapter)), DUST, 'whole input spent, dust stays');
    assertEq(tokenOut.balanceOf(address(adapter)), DUST, 'output dust untouched');
  }

  /// @dev The maker's update of `listing` in this block, as its desk's pusher and the price poster
  ///      land it: the price source's kept print at the pool feed's prices, now; the listing's
  ///      depth (one wide rung each side) and controls; then the desk's quote at that print, pushed
  ///      by the pusher for this block and its coinbase.
  function _land(uint24 listing) internal {
    IPropAMMFrontTestViews.DoorView memory v = FRONT.doorView(listing);
    // the pair's base is token 0 where the pair word's bit 8 is set
    (address base, address quote) =
      v.pairWord & (1 << 8) != 0 ? (v.token0, v.token1) : (v.token1, v.token0);
    uint256 nowMs = block.timestamp * 1000;
    IUsdFeedTestViews feed = IUsdFeedTestViews(ICreditPoolTestViews(v.pool).priceFeed());
    (uint256 baseUsd,) = feed.usd(base);
    (uint256 quoteUsd,) = feed.usd(quote);
    uint256 pa = baseUsd / 1e10;
    uint256 pb = quoteUsd / 1e10;
    // the listing's price source, a kept-print source at the CREATE3 address of its id (record word
    // 10, bits 0-31) off the front: storage slot 0 holds the kept print, [0-47] the base leg's
    // time, ms | [64-111] the quote leg's, ms | [112-127] the pair confidence, 0.1 bp | [128-190]
    // the base price | [191-253] the quote price, each 8 decimals
    uint256 rec = uint256(keccak256(abi.encode(uint256(listing), STORE + RECORDS)));
    address source = CREATE3.predictDeterministicAddress(
      bytes32(uint256(vm.load(address(FRONT), bytes32(rec + 10))) & 0xffffffff), address(FRONT)
    );
    vm.store(
      source,
      bytes32(0),
      bytes32(nowMs | (nowMs << 64) | (uint256(30) << 112) | (pa << 128) | (pb << 191))
    );
    // the front's price of the pair: the cross at 12 decimals, in its unit of 10^24
    uint256 p36 = pa * 1e12 / pb * 1e24;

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
