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

/// @notice Fork test of the adapter against Ethereum's front at block 26,503,412: four fuzzed
///         cases, two per listing. Listing 2 (wstETH/USDC) fills from the pool's custody, and the
///         adapter takes it through the paid entry. Listing 1 (wstETH/WETH) has a credit mode, and
///         the adapter takes it through `swapSender` under the standing approval.
///
/// Ethereum's front is a builder build: a listing fills only in a block in which its maker's
/// update landed. At this block the maker's quote for listing 2 stands in both directions, so the
/// custody cases read the chain as it is. Listing 1 has no quote at this block: its cases land the
/// maker's update in the fork (`_land`) and fund the pool's WETH custody (`_fundWeth`), which
/// opens both directions.
///
/// Each fill is checked against the front's own quote in the same state, to the wei, never against
/// a tolerance. A listing fills only a band of sizes, so each case bounds `amountIn` to a band the
/// quote fills in this block, and a draw the quote still refuses is rejected with `vm.assume(false)`:
/// a state that refuses everything fails the run for too many rejects instead of passing.
///
/// RPC: the block is old, so the endpoint must keep archive state. The suite reads `RPC_1` and
/// falls back to a public archive endpoint where it is unset or empty, as
/// `EverlongFlammAdapter.t.sol` does for `RPC_8453`: an unavailable secret renders as the empty string on a pull request from a
/// fork, so `vm.envOr`'s default alone is never reached there.
contract EfficientPropAdapterTest is Test {
  using TokenHelper for address;

  IPropAMMFrontTestViews constant FRONT =
    IPropAMMFrontTestViews(0x0000000000403aeB66691063CC2fD42E71d6AcD6);
  uint24 constant CUSTODY = 2;
  uint24 constant CREDIT = 1;
  uint256 constant BLOCK = 26_503_412;
  address constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
  address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
  address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
  /// @dev A public endpoint that keeps archive state and takes no key.
  string constant PUBLIC_RPC = 'https://eth-mainnet.public.blastapi.io';
  /// @dev The front's ERC-7201 namespace and its listing records' index in it; a record's words 3
  ///      to 6 are the bid and ask depth words, word 7 the controls.
  uint256 constant STORE = 0xca023b73b2185d1ba92ba3c09f7870c56c9bdadd91407b68ebb408947da60b00;
  uint256 constant RECORDS = 18;
  /// @dev The pool's ERC-7201 namespace (`FLAMMStore.LOCATION`); its word 3 is the custody word,
  ///      the pool asset's held custody in the low 128 bits and token 1's above.
  uint256 constant POOL_STORE = 0x5b7e76949cacd5346234367c3806fe494a22f183af782d834d5fc4ee5b0f4500;
  uint256 constant DUST = 12_345;

  EfficientPropAdapter adapter;
  address recipient = makeAddr('recipient');

  function setUp() public {
    string memory rpc = vm.envOr('RPC_1', string(''));
    if (bytes(rpc).length == 0) rpc = PUBLIC_RPC;
    vm.createSelectFork(rpc, BLOCK);
    adapter = new EfficientPropAdapter();
  }

  /// @dev Custody listing, wstETH in, USDC out. The quote at this block fills from 0.0052 to
  ///      0.022 wstETH.
  function test_custodyMode_wstETHToUSDC(uint256 amountIn) public {
    _fuzzFill(CUSTODY, WSTETH, USDC, bound(amountIn, 0.006 ether, 0.02 ether));
  }

  /// @dev Custody listing, USDC in, wstETH out. The quote at this block fills from 10 to 43 USDC.
  function test_custodyMode_USDCToWstETH(uint256 amountIn) public {
    _fuzzFill(CUSTODY, USDC, WSTETH, bound(amountIn, 11e6, 40e6));
  }

  /// @dev Credit listing, WETH in, wstETH out. The pool's wstETH custody (0.38) caps the size.
  function test_creditMode_WETHToWstETH(uint256 amountIn) public {
    _prepareCredit();
    _fuzzFill(CREDIT, WETH, WSTETH, bound(amountIn, 0.02 ether, 0.4 ether));
  }

  /// @dev Credit listing, wstETH in, WETH out, paid from the WETH the test funds.
  function test_creditMode_wstETHToWETH(uint256 amountIn) public {
    _prepareCredit();
    _fuzzFill(CREDIT, WSTETH, WETH, bound(amountIn, 0.01 ether, 0.7 ether));
  }

  /// @dev Reject a draw the quote refuses (a return would pass and leave the adapter unexercised),
  ///      else fill it.
  function _fuzzFill(uint24 listing, address tokenIn, address tokenOut, uint256 amountIn) internal {
    try FRONT.quoteFrom(tokenIn, tokenOut, amountIn, listing) returns (uint256 out) {
      vm.assume(out != 0);
    } catch {
      vm.assume(false);
    }
    _fill(tokenIn, tokenOut, amountIn, listing);
  }

  /// @dev What the credit listing needs at this block: the maker's update landed in the fork, and
  ///      100 WETH more in the pool's custody for the WETH it pays.
  function _prepareCredit() internal {
    _land(CREDIT);
    _fundWeth(FRONT.doorView(CREDIT).pool, 100 ether);
  }

  /// @dev Add `amount` WETH to the pool's custody: the tokens, and the custody word that the front's
  ///      room check reads (the pool's own record, not its token balance).
  function _fundWeth(address pool, uint256 amount) internal {
    deal(WETH, pool, WETH.balanceOf(pool) + amount);
    bytes32 slot = bytes32(POOL_STORE + 3);
    uint256 word = uint256(vm.load(pool, slot));
    uint256 held1 = (word >> 128) + amount;
    vm.store(pool, slot, bytes32((held1 << 128) | (word & type(uint128).max)));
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
