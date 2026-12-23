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
    uint8 stepPpm;
  }

  function doorView(uint24 listing) external view returns (DoorView memory);

  function payPoolOf(uint24 listing) external view returns (address);

  function deskCellOf(uint32 desk) external view returns (address);

  /// @notice What `swapSender` pays now. Reverts where the listing does not fill `amountIn`.
  function quoteFrom(address tokenIn, address tokenOut, uint256 amountIn, uint24 listing)
    external
    view
    returns (uint256);
}

interface ICreditPoolTestViews {
  /// @notice A token as an earlier pool's `tokenConfig` answers it.
  struct TokenConfig {
    address token;
    uint8 decimals;
    uint64 swapPriceBandWad;
    uint64 feeFloorWad;
    uint256 maxSwapNotional;
    uint256 reserveTarget;
    uint256 minSupplyBatch;
    uint256 held;
    uint8 partner;
    uint8 pairId;
    bool debtFree;
  }

  function priceFeed() external view returns (address);

  function poolCodeVersion() external view returns (uint32);

  /// @notice An earlier pool's tracked custody is `held`.
  function tokenConfig(uint8 t) external view returns (TokenConfig memory);

  /// @notice The `poolCodeVersion() == 5` pool's tracked custody.
  function custodyOf(uint8 t) external view returns (uint128 custody, uint128 idleFloor);
}

interface IUsdFeedTestViews {
  function usd(address token) external view returns (uint256 usdWad, uint48 observedAt);
}

interface IPrintSourceTestViews {
  function MAX_GAP_MS() external view returns (uint256);
}

/// @notice Test-only entries of the deployed fee-door factory, with its exact signatures.
interface IPropAMMFeeDoorsTestViews {
  /// @notice `listing`'s fee door, created where it does not exist yet.
  function open(uint24 listing) external returns (address door);

  /// @notice `listing`'s fee door address, created or not.
  function doorOf(uint24 listing) external view returns (address);
}

/// @notice The fee door's paid entry, with the door's exact signature.
interface IPropAMMFeeDoorTestEntries {
  function swapPaidWithExtraFees(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256 extraFeePpm
  ) external returns (uint256 amountOut);
}

/// @notice Fork test of the adapter against an Ethereum front: four fuzzed cases, two per listing
///         (custody and credit), each through the entry the front names (`payPoolOf`), and two
///         more through the credit listing's fee door, one the deployed factory creates.
///
///         `_land` seeds version-2 controls (full 32-bit key epoch in bits 136-167 and a fresh
///         consent nonce) and pushes a signed 55-byte `PropAMMDesk` quote record carrying the
///         128-bit quote high half. `setUp()` skips the fork suite when `FRONT` or `BLOCK` is unset.
///         The credit cases log what they run: the signed word, the price source or none, and the
///         pool's store.
///
///         RPC: reads `RPC_1` and falls back to `PUBLIC_RPC` where unset or empty.
contract EfficientPropAdapterTest is Test {
  using TokenHelper for address;

  IPropAMMFrontTestViews constant FRONT = IPropAMMFrontTestViews(address(0));
  uint24 constant CUSTODY = 0;
  uint24 constant CREDIT = 0;
  uint256 constant BLOCK = 0;
  /// @dev Set with `FRONT` and `BLOCK`, from the build's source and never from the front's answer:
  ///      the code hash of the implementation behind `FRONT`, and whether that build's paid entry
  ///      takes a listing with a credit mode.
  bytes32 constant BUILD_CODEHASH = bytes32(0);
  bool constant BUILD_PAYS_CREDIT_AHEAD = false;
  /// @dev ERC-1967: the slot that holds a proxy's implementation.
  bytes32 constant IMPLEMENTATION =
    0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
  address constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
  address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
  address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
  /// @dev A public endpoint that keeps archive state and takes no key.
  string constant PUBLIC_RPC = 'https://eth-mainnet.public.blastapi.io';
  /// @dev The front's ERC-7201 namespace and its listing records' index in it; word 7 is the
  ///      version-2 controls word, words 8 and 9 are `boardBid` and `boardAsk`, word 10 is
  ///      `sourceIds`. Version-2 listings never read legacy depth words 3-6.
  uint256 constant STORE = 0xca023b73b2185d1ba92ba3c09f7870c56c9bdadd91407b68ebb408947da60b00;
  uint256 constant RECORDS = 18;
  /// @dev The `poolCodeVersion() == 5` pool's ERC-7201 namespace (`FLAMMStore.LOCATION`,
  ///      `src/protocol/libraries/FLAMMStore.sol:415-417` at deployed core `3757f34c24`):
  ///      `Word 5: uint128 custody0 [0..127] | uint128 custody1 [128..255]` (`POOL_STORE + 5`).
  uint256 constant POOL_STORE = 0x66e1aa94c25031b00d0e35deb1238fde21f1c28224922a560b8447ef3547a900;
  /// @dev An earlier pool's namespace: the same custody word is at `EARLIER_POOL_STORE + 3`.
  uint256 constant EARLIER_POOL_STORE =
    0x5b7e76949cacd5346234367c3806fe494a22f183af782d834d5fc4ee5b0f4500;
  uint256 constant DUST = 12_345;
  /// @dev The fee-door factory deployed on Ethereum: the fee-door cases fill through the door it
  ///      creates for the credit listing, opened in the fork where the chain holds none yet.
  IPropAMMFeeDoorsTestViews constant FEE_DOORS =
    IPropAMMFeeDoorsTestViews(0x85eCC0d5747c76d928AB50AC7697D3B8d99120A4);
  /// @dev The fee the fee-door cases ask, in parts per million of the gross output.
  uint256 constant EXTRA_FEE_PPM = 1000;

  EfficientPropAdapter adapter;
  address recipient = makeAddr('recipient');

  function setUp() public {
    if (address(FRONT) == address(0) || BLOCK == 0) vm.skip(true);
    string memory rpc = vm.envOr('RPC_1', string(''));
    if (bytes(rpc).length == 0) rpc = PUBLIC_RPC;
    vm.createSelectFork(rpc, BLOCK);
    adapter = new EfficientPropAdapter();
  }

  /// @dev Custody listing, wstETH in, USDC out.
  function test_custodyMode_wstETHToUSDC(uint256 amountIn) public {
    _fuzzFill(CUSTODY, WSTETH, USDC, bound(amountIn, 0.006 ether, 0.02 ether));
  }

  /// @dev Custody listing, USDC in, wstETH out.
  function test_custodyMode_USDCToWstETH(uint256 amountIn) public {
    _fuzzFill(CUSTODY, USDC, WSTETH, bound(amountIn, 11e6, 40e6));
  }

  /// @dev Credit listing, WETH in, wstETH out.
  function test_creditMode_WETHToWstETH(uint256 amountIn) public {
    _prepareCredit();
    _fuzzFill(CREDIT, WETH, WSTETH, bound(amountIn, 0.02 ether, 0.4 ether));
  }

  /// @dev Credit listing, wstETH in, WETH out, paid from the WETH the test funds.
  function test_creditMode_wstETHToWETH(uint256 amountIn) public {
    _prepareCredit();
    _fuzzFill(CREDIT, WSTETH, WETH, bound(amountIn, 0.01 ether, 0.7 ether));
  }

  /// @dev Credit listing through its fee door, WETH in, wstETH out.
  function test_creditMode_feeDoor_WETHToWstETH(uint256 amountIn) public {
    _prepareCredit();
    _fuzzDoorFill(WETH, WSTETH, bound(amountIn, 0.02 ether, 0.4 ether));
  }

  /// @dev Credit listing through its fee door, wstETH in, WETH out.
  function test_creditMode_feeDoor_wstETHToWETH(uint256 amountIn) public {
    _prepareCredit();
    _fuzzDoorFill(WSTETH, WETH, bound(amountIn, 0.01 ether, 0.7 ether));
  }

  /// @dev Reject a draw the quote refuses (a return would pass and leave the adapter unexercised),
  ///      else fill it.
  function _fuzzFill(uint24 listing, address tokenIn, address tokenOut, uint256 amountIn) internal {
    if (listing == 0) vm.skip(true);
    try FRONT.quoteFrom(tokenIn, tokenOut, amountIn, listing) returns (uint256 out) {
      vm.assume(out != 0);
    } catch {
      vm.assume(false);
    }
    _fill(tokenIn, tokenOut, amountIn, listing);
  }

  /// @dev As `_fuzzFill`, on the credit listing through its fee door.
  function _fuzzDoorFill(address tokenIn, address tokenOut, uint256 amountIn) internal {
    try FRONT.quoteFrom(tokenIn, tokenOut, amountIn, CREDIT) returns (uint256 out) {
      vm.assume(out != 0);
    } catch {
      vm.assume(false);
    }
    _doorFill(tokenIn, tokenOut, amountIn);
  }

  /// @dev What the credit listing needs at this block: the maker's update landed in the fork, and
  ///      100 WETH more in the pool's custody for the WETH it pays.
  function _prepareCredit() internal {
    if (CREDIT == 0) vm.skip(true);
    _land(CREDIT);
    _fundWeth(FRONT.doorView(CREDIT).pool, 100 ether);
  }

  /// @dev Add `amount` WETH to the pool's custody: the tokens, and the custody word that the front's
  ///      room check reads (the pool's own record, not its token balance). `poolCodeVersion()` says
  ///      which store holds that word, and the pool's own view of its custody checks the pick, before
  ///      the write and after it.
  function _fundWeth(address pool, uint256 amount) internal {
    uint32 version = ICreditPoolTestViews(pool).poolCodeVersion();
    if (version == 5) emit log_named_uint('pool store: word 5, code version', version);
    else emit log_named_uint('pool store: word 3, code version', version);
    bytes32 slot = bytes32(version == 5 ? POOL_STORE + 5 : EARLIER_POOL_STORE + 3);
    uint256 word = uint256(vm.load(pool, slot));
    assertEq(word & type(uint128).max, _custodyOf(pool, version, 0), 'custody word, token 0');
    assertEq(word >> 128, _custodyOf(pool, version, 1), 'custody word, token 1');

    deal(WETH, pool, WETH.balanceOf(pool) + amount);
    uint256 held1 = (word >> 128) + amount;
    vm.store(pool, slot, bytes32((held1 << 128) | (word & type(uint128).max)));
    assertEq(_custodyOf(pool, version, 1), held1, 'the pool reads the funded custody');
  }

  /// @dev The custody of token `t` as the pool's own view answers it, by the pool's code version.
  function _custodyOf(address pool, uint32 version, uint8 t) internal view returns (uint256) {
    if (version != 5) return ICreditPoolTestViews(pool).tokenConfig(t).held;
    (uint128 custody,) = ICreditPoolTestViews(pool).custodyOf(t);
    return custody;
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

    // the entry: the paid one where the front names a pool for the listing, else the pull
    bool credit = FRONT.doorView(listing).creditMode != 0;
    assertEq(credit, listing == CREDIT, 'the listing reads its credit mode');
    if (credit) {
      address build = address(uint160(uint256(vm.load(address(FRONT), IMPLEMENTATION))));
      assertEq(build.codehash, BUILD_CODEHASH, 'the build the entry is stated for');
      assertEq(
        FRONT.payPoolOf(listing) != address(0), BUILD_PAYS_CREDIT_AHEAD, 'the entry of this build'
      );
    }
    if (FRONT.payPoolOf(listing) == address(0)) {
      vm.expectCall(
        address(FRONT),
        abi.encodeCall(
          IPropAMMFront.swapSender,
          (tokenIn, tokenOut, amountIn, uint256(1), recipient, block.timestamp, listing)
        )
      );
    } else {
      vm.expectCall(
        address(FRONT),
        abi.encodeCall(
          IPropAMMFront.swapExactInPaid,
          (tokenIn, tokenOut, amountIn, uint256(1), recipient, block.timestamp, listing)
        )
      );
    }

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

  /// @dev The credit listing's fee door, as the deployed factory creates it: the one on chain, or
  ///      opened in the fork through the factory where the chain holds none yet.
  function _feeDoor() internal returns (IPropAMMFeeDoor door) {
    address at = FEE_DOORS.doorOf(CREDIT);
    if (at.code.length == 0) {
      emit log_string('fee door: opened in the fork');
      assertEq(FEE_DOORS.open(CREDIT), at, 'the factory opens the door at its address');
    } else {
      emit log_string('fee door: on chain');
    }
    door = IPropAMMFeeDoor(at);
    assertEq(door.FRONT(), address(FRONT), 'the door fills through the front');
    assertEq(uint256(door.LISTING()), uint256(CREDIT), 'the door fills the credit listing');
  }

  /// @dev Fill `amountIn` of the credit listing through its fee door at `EXTRA_FEE_PPM`, with dust
  ///      of both tokens already in the adapter. First under a minimum one above the net, which the
  ///      door refuses after the front's fill, and after the pool's payment where the front names
  ///      the pool: the whole input comes back with the revert. Then at the front's quote less the
  ///      door's fee, through the door's paid entry where the front names the pool, else its pull.
  function _doorFill(address tokenIn, address tokenOut, uint256 amountIn) internal {
    IPropAMMFeeDoor door = _feeDoor();
    uint256 gross = FRONT.quoteFrom(tokenIn, tokenOut, amountIn, CREDIT);
    (uint256 fee,) = door.feeOf(gross, EXTRA_FEE_PPM);
    uint256 net = gross - fee;
    address pool = FRONT.doorView(CREDIT).pool;
    bool paid = FRONT.payPoolOf(CREDIT) != address(0);
    assertEq(paid, BUILD_PAYS_CREDIT_AHEAD, 'the entry of this build');
    bytes memory payment = abi.encodeWithSignature('transfer(address,uint256)', pool, amountIn);

    deal(tokenIn, address(adapter), amountIn + DUST);
    deal(tokenOut, address(adapter), DUST);
    uint256 recipientBefore = tokenOut.balanceOf(recipient);
    uint256 doorBefore = tokenOut.balanceOf(address(door));
    uint256 poolBefore = tokenIn.balanceOf(pool);

    if (paid) vm.expectCall(tokenIn, payment);
    bytes memory aboveNet =
      abi.encode(address(FRONT), uint256(CREDIT), address(door), EXTRA_FEE_PPM, net + 1);
    try adapter.executeEfficientProp(aboveNet, amountIn, tokenIn, tokenOut, recipient) {
      revert('a fill under its minimum must not pass');
    } catch (bytes memory why) {
      assertEq(bytes4(why), IPropAMMFeeDoor.MinAmountOut.selector, 'the door refuses on the net');
    }
    assertEq(tokenIn.balanceOf(address(adapter)), amountIn + DUST, 'the input is whole');
    assertEq(tokenIn.balanceOf(pool), poolBefore, 'the pool keeps none');
    assertEq(tokenOut.balanceOf(address(door)), doorBefore, 'the door kept no fee');
    assertEq(tokenOut.balanceOf(recipient), recipientBefore, 'nothing is paid');

    if (paid) {
      vm.expectCall(tokenIn, payment);
      vm.expectCall(
        address(door),
        abi.encodeCall(
          IPropAMMFeeDoorTestEntries.swapPaidWithExtraFees,
          (tokenIn, tokenOut, amountIn, uint256(1), block.timestamp, EXTRA_FEE_PPM)
        )
      );
    } else {
      vm.expectCall(
        address(door),
        abi.encodeCall(
          IPropAMMFeeDoor.swapWithExtraFees,
          (tokenIn, tokenOut, amountIn, uint256(1), block.timestamp, EXTRA_FEE_PPM)
        )
      );
    }

    bytes memory data = abi.encode(address(FRONT), uint256(CREDIT), address(door), EXTRA_FEE_PPM);
    (uint256 amountUnused, uint256 amountOut) =
      adapter.executeEfficientProp(data, amountIn, tokenIn, tokenOut, recipient);

    assertEq(amountOut, net, 'fill output is the quote less the fee');
    assertEq(amountUnused, 0, 'a fill takes the whole input');
    assertEq(tokenOut.balanceOf(recipient) - recipientBefore, amountOut, 'paid to recipient');
    assertEq(tokenOut.balanceOf(address(door)) - doorBefore, fee, 'the door keeps the fee');
    assertEq(tokenIn.balanceOf(address(adapter)), DUST, 'whole input spent, dust stays');
    assertEq(tokenOut.balanceOf(address(adapter)), DUST, 'output dust untouched');
    assertEq(IERC20(tokenIn).allowance(address(adapter), address(door)), 0, 'no allowance stands');
  }

  /// @dev Write `source`'s kept print at the two prices, now. Its storage slot 0 holds it:
  ///      - `StorkPrintSource` (`MAX_GAP_MS() == 0`, overrides `_keptPrint`):
  ///        [0-63] message time in us | [64-126] base price | [127-189] quote price, each 8 decimals.
  ///      - `PrintSourceBase` two-leg sources (`MAX_GAP_MS() > 0`):
  ///        [0-47] base time, ms | [48-95] quote time, ms | [96-111] base conf | [112-127] quote conf
  ///        | [128-190] base price | [191-253] quote price, each 8 decimals.
  function _keepPrint(address source, uint256 nowMs, uint256 pa, uint256 pb) internal {
    uint256 kept = IPrintSourceTestViews(source).MAX_GAP_MS() == 0
      ? (nowMs * 1000) | (pa << 64) | (pb << 127)
      : nowMs | (nowMs << 48) | (pa << 128) | (pb << 191);
    vm.store(source, bytes32(0), bytes32(kept));
  }

  /// @dev `q` signed by the desk's word key, as `r`, `s`, `v` after the record: a listing fenced by
  ///      the word fills on no other, an unfenced one takes it too. A test key is stored as the word
  ///      key, in the low 160 bits of the desk's storage slot 3.
  function _signed(address desk, bytes memory q) internal returns (bytes memory) {
    (address key, uint256 pk) = makeAddrAndKey('word key');
    uint256 held = uint256(vm.load(desk, bytes32(uint256(3)))) >> 160 << 160;
    vm.store(desk, bytes32(uint256(3)), bytes32(held | uint160(key)));
    (uint8 v, bytes32 r, bytes32 s) =
      vm.sign(pk, keccak256(abi.encodePacked(hex'1900', desk, block.chainid, q)));
    return abi.encodePacked(q, r, s, v);
  }

  /// @dev The maker's update of `listing` in this block, as its desk's pusher and the price poster
  ///      land it: where the listing names a price source, its kept print at the pool feed's prices,
  ///      now; version-2 controls with the full 32-bit key epoch and a fresh consent nonce (no legacy
  ///      depth words); then the desk's 55-byte quote record carrying the 64-bit high half of the
  ///      128-bit quote, signed and pushed by the pusher for this block and its coinbase.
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
    // the listing's price source at the CREATE3 address of its id (record word 10, bits 0-31) off
    // the front; an id of 0 names none, and there is no print to write.
    uint256 rec = uint256(keccak256(abi.encode(uint256(listing), STORE + RECORDS)));
    uint256 sourceId = uint256(vm.load(address(FRONT), bytes32(rec + 10))) & 0xffffffff;
    if (sourceId == 0) {
      emit log_string('price source: none');
    } else {
      emit log_named_uint('price source: id', sourceId);
      address source = CREATE3.predictDeterministicAddress(bytes32(sourceId), address(FRONT));
      _keepPrint(source, nowMs, pa, pb);
    }
    // the front's price of the pair: the cross at 12 decimals, in its unit of 10^24
    uint256 p36 = pa * 1e12 / pb * 1e24;

    // version-2 controls (`PropAMMWords`, `PropAMMLandingCore._refused`): version 2 [0-7], epoch
    // low byte [8-15], consent nonce [16-63] within 14 days of `nowMs`, flags/curve [64-79] = 0,
    // both rate caps 10^30 base units/s [80-127], 255 s burst [128-135], full 32-bit key epoch
    // [136-167], reserved [168-207] = 0, stored pause-state nonce 1 [208-255]. No version-1 depth
    // words are written (the deploy commit reads sizes from the quote high half alone).
    uint256 ctlNonce = nowMs > 60_000 ? nowMs - 60_000 : 1;
    uint256 rate = (uint256(25) << 18) | 100_000;
    vm.store(
      address(FRONT),
      bytes32(rec + 7),
      bytes32(
        uint256(2) | ((uint256(v.keyEpoch) & 0xff) << 8) | (ctlNonce << 16) | (rate << 80)
          | (rate << 104) | (uint256(255) << 128) | (uint256(v.keyEpoch) << 136)
          | (uint256(1) << 208)
      )
    );

    // 64-bit quote high half (`PropAMMWords.hTotal`/`hLadder`/`hRef`) aligned to `boardBid` and
    // `boardAsk` (record words 8 and 9, `filled` at bits 52-91): total = 511 * 4^10 board units
    // (reference unit U = 2^23), 1 flat tier covering the whole total on both sides.
    uint256 bidFilled = (uint256(vm.load(address(FRONT), bytes32(rec + 8))) >> 52) & 0xffffffffff;
    uint256 askFilled = (uint256(vm.load(address(FRONT), bytes32(rec + 9))) >> 52) & 0xffffffffff;
    uint256 sideTot = (uint256(10) << 9) | 511;
    uint256 sideLad = 7;
    uint256 bidRef = (bidFilled >> 23) & 0x7f;
    uint256 askRef = (askFilled >> 23) & 0x7f;
    uint64 highHalf = uint64(
      sideTot | (sideTot << 13) | (sideLad << 26) | (sideLad << 38) | (bidRef << 50)
        | (askRef << 57)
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
    // 55-byte `PropAMMDesk` quote record Q: flags 1 (bit 0: the record is signed), pair slot, desk
    // epoch, version 1, 16-byte quote (high half, price, 50 ppm bid/ask offsets), maker time ms,
    // life code 7 (30 s), coinbase, and target block low 32 bits.
    bytes memory q = abi.encodePacked(
      uint8(1),
      v.wordIndex,
      uint32((deskWord >> 160) & 0x7fffffff),
      uint16(1),
      highHalf,
      uint32((e << 26) | m),
      uint16(50),
      uint16(50),
      uint48(nowMs),
      uint8(7 << 2),
      block.coinbase,
      uint32(block.number)
    );
    assertEq(q.length, 55);
    emit log_string('signed word: test word key');
    q = _signed(desk, q);
    vm.prank(address(uint160(deskWord)));
    (bool ok,) = desk.call(q);
    assertTrue(ok);
    // a push never reverts: its pair slot's quote word, stamped with this block, says it landed
    uint256 word = uint256(vm.load(desk, bytes32(0x100 + uint256(v.wordIndex))));
    assertEq(word & 0xffffffff, block.number & 0xffffffff, 'the desk quote landed in this block');
  }
}
