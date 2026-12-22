// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import '../../helpers/ApprovalTokens.sol';
import 'src/adapters/efficient-prop/EfficientPropAdapter.sol';

/// @notice The fee door's paid entry, with the door's exact signature (selector `0x2fe9ed24`).
interface IPropAMMFeeDoorPaidEntry {
  function swapPaidWithExtraFees(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256 extraFeePpm
  ) external returns (uint256 amountOut);
}

/// @notice Minimal front stand-in that mirrors the PropAMMFront surface called by both
///         `EfficientPropAdapter` (front route) and `PropAMMFeeDoor` (door route):
///         - `swapSender` (selector `0x00f79426`) pulls `amountIn` from `msg.sender` and pays
///           configured `grossOut` (or `amountIn` if `grossOut == 0`), reverting `Slippage()`
///           when `out < minAmountOut`.
///         - `swapExactInPaid` refuses a listing with `creditMode != 0` (`NotEnoughDepth()`) unless
///           `namesEveryPool` is set, as `payPoolOf` answers,
///           reverts `Slippage()` when `out < minAmountOut`, and pays `grossOut` to `recipient`.
///         - `doorView` answers the 25-word static layout (`pool` at word 3, `creditMode` at
///           word 15).
contract MockFeeFront {
  using TokenHelper for address;

  error Slippage();
  error NotEnoughDepth();
  error UnexpectedDoorView();

  address public pool;
  uint8 public creditMode;
  uint256 public fixedGrossOut;
  uint8 public lastEntry; // 1 = swapSender, 2 = swapExactInPaid
  bool public revertSwap;
  bool public revertDoorView;
  bool public namesEveryPool;

  function setPool(address p) external {
    pool = p;
  }

  function setCreditMode(uint8 mode) external {
    creditMode = mode;
  }

  function setFixedGrossOut(uint256 grossOut) external {
    fixedGrossOut = grossOut;
  }

  function setRevertSwap(bool shouldRevert) external {
    revertSwap = shouldRevert;
  }

  function setRevertDoorView(bool shouldRevert) external {
    revertDoorView = shouldRevert;
  }

  function setNamesEveryPool(bool names) external {
    namesEveryPool = names;
  }

  function payPoolOf(uint24) external view returns (address) {
    // An older build returns zero on credit listings; a newer one names the pool on every listing.
    return creditMode == 0 || namesEveryPool ? pool : address(0);
  }

  function doorView(uint24) external view returns (bytes memory) {
    if (revertDoorView) revert UnexpectedDoorView();
    bytes memory ret = new bytes(32 * 25);
    (address p, uint256 mode) = (pool, creditMode);
    assembly {
      mstore(add(ret, 128), p)
      mstore(add(ret, 512), mode)
      return(add(ret, 32), mload(ret))
    }
  }

  function _gross(uint256 amountIn) internal view returns (uint256) {
    return fixedGrossOut != 0 ? fixedGrossOut : amountIn;
  }

  function swapSender(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    address recipient,
    uint256,
    uint24
  ) external returns (uint256 out) {
    if (revertSwap) revert NotEnoughDepth();
    lastEntry = 1;
    out = _gross(amountIn);
    if (out < minAmountOut) revert Slippage();
    tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);
    tokenOut.safeTransfer(recipient, out);
  }

  function swapExactInPaid(
    address,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    address recipient,
    uint256,
    uint24
  ) external returns (uint256 out) {
    if (revertSwap || (creditMode != 0 && !namesEveryPool)) {
      revert NotEnoughDepth();
    }
    lastEntry = 2;
    out = _gross(amountIn);
    if (out < minAmountOut) revert Slippage();
    tokenOut.safeTransfer(recipient, out);
  }
}

/// @notice Faithful stand-in for `PropAMMFeeDoor` (exact rules, formula, ceiling, errors, and
///         `ExtraFeeTaken` event of `src/periphery/fee/PropAMMFeeDoor.sol`).
contract MockPropAMMFeeDoor is IPropAMMFeeDoor {
  using TokenHelper for address;

  uint256 public constant PPM = 1_000_000;
  uint256 internal constant FEE_CEILING_PPM = 50_000;

  address public immutable override FRONT;
  uint24 public immutable override LISTING;
  address public immutable override TOKEN0;
  address public immutable override TOKEN1;
  address public immutable override CLAIMANT;

  uint256 public calls;
  /// @dev The calls among `calls` that took the paid entry.
  uint256 public paidCalls;
  uint256 public lastExtraFeePpm;
  uint256 public lastMinAmountOut;

  constructor(address front, uint24 listing, address token0, address token1, address claimant) {
    FRONT = front;
    LISTING = listing;
    TOKEN0 = token0;
    TOKEN1 = token1;
    CLAIMANT = claimant;
  }

  function payPool() external view override returns (address) {
    return MockFeeFront(FRONT).payPoolOf(LISTING);
  }

  function quoteGrossOut(address, address, uint256 amountIn)
    external
    view
    override
    returns (uint256)
  {
    uint256 g = MockFeeFront(FRONT).fixedGrossOut();
    return g != 0 ? g : amountIn;
  }

  function feeOf(uint256 grossOut, uint256 extraFeePpm)
    public
    pure
    override
    returns (uint256 fee, uint256 appliedFeePpm)
  {
    appliedFeePpm = extraFeePpm > FEE_CEILING_PPM ? FEE_CEILING_PPM : extraFeePpm;
    fee = grossOut * appliedFeePpm / PPM;
  }

  function MAX_EXTRA_FEE_PPM() external pure override returns (uint256) {
    return FEE_CEILING_PPM;
  }

  function swapWithExtraFees(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256 extraFeePpm
  ) external payable override returns (uint256 amountOut) {
    if (msg.value != 0) revert BadNative();
    if (!((tokenIn == TOKEN0 && tokenOut == TOKEN1) || (tokenIn == TOKEN1 && tokenOut == TOKEN0))) {
      revert UnsupportedPair();
    }
    if (block.timestamp > expiry) revert Expired();

    ++calls;
    lastExtraFeePpm = extraFeePpm;
    lastMinAmountOut = minAmountOut;

    address pool = MockFeeFront(FRONT).payPoolOf(LISTING);
    if (pool != address(0)) {
      tokenIn.safeTransferFrom(msg.sender, pool, amountIn);
      return _fill(true, tokenIn, tokenOut, amountIn, minAmountOut, expiry, extraFeePpm);
    }

    uint256 held = tokenIn.balanceOf(address(this));
    tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);
    tokenIn.forceApprove(FRONT, amountIn);
    amountOut = _fill(false, tokenIn, tokenOut, amountIn, minAmountOut, expiry, extraFeePpm);
    if (ApprovalTokenBase(tokenIn).allowance(address(this), FRONT) != 0) {
      tokenIn.safeApprove(FRONT, 0);
    }
    if (tokenIn.balanceOf(address(this)) != held) revert BalanceMismatch(tokenIn);
  }

  /// @dev The paid entry: the input is at the pool the front names, and the door moves none.
  function swapPaidWithExtraFees(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256 extraFeePpm
  ) external returns (uint256) {
    if (!((tokenIn == TOKEN0 && tokenOut == TOKEN1) || (tokenIn == TOKEN1 && tokenOut == TOKEN0))) {
      revert UnsupportedPair();
    }
    if (block.timestamp > expiry) revert Expired();

    ++calls;
    ++paidCalls;
    lastExtraFeePpm = extraFeePpm;
    lastMinAmountOut = minAmountOut;

    return _fill(true, tokenIn, tokenOut, amountIn, minAmountOut, expiry, extraFeePpm);
  }

  function _fill(
    bool paid,
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256 extraFeePpm
  ) private returns (uint256 net) {
    if (extraFeePpm == 0) {
      return _front(paid, tokenIn, tokenOut, amountIn, minAmountOut, msg.sender, expiry);
    }
    uint256 held = tokenOut.balanceOf(address(this));
    uint256 gross = _front(paid, tokenIn, tokenOut, amountIn, minAmountOut, address(this), expiry);
    (uint256 fee, uint256 applied) = feeOf(gross, extraFeePpm);
    net = gross - fee;
    if (net < minAmountOut) revert MinAmountOut(net, minAmountOut);
    tokenOut.safeTransfer(msg.sender, net);
    if (tokenOut.balanceOf(address(this)) != held + fee) revert BalanceMismatch(tokenOut);
    emit ExtraFeeTaken(msg.sender, tokenOut, gross, fee, applied);
  }

  function _front(
    bool paid,
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    address to,
    uint256 deadline
  ) private returns (uint256) {
    MockFeeFront f = MockFeeFront(FRONT);
    if (paid) {
      return f.swapExactInPaid(tokenIn, tokenOut, amountIn, minAmountOut, to, deadline, LISTING);
    }
    return f.swapSender(tokenIn, tokenOut, amountIn, minAmountOut, to, deadline, LISTING);
  }
}

/// @notice A door with the pull entry alone and no paid entry: it answers `FRONT()` and
///         `LISTING()`, pulls the input from its caller and fills through the front's `swapSender`,
///         which pays that caller. It takes no fee.
contract PullOnlyFeeDoor {
  using TokenHelper for address;

  address public immutable FRONT;
  uint24 public immutable LISTING;

  constructor(address front, uint24 listing) {
    FRONT = front;
    LISTING = listing;
  }

  function swapWithExtraFees(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256
  ) external payable returns (uint256) {
    MockFeeFront f = MockFeeFront(FRONT);
    tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);
    tokenIn.forceApprove(FRONT, amountIn);
    return f.swapSender(tokenIn, tokenOut, amountIn, minAmountOut, msg.sender, expiry, LISTING);
  }
}

/// @notice Offline unit tests for `EfficientPropAdapter`'s fee-door and front routes (P5), held
///         to the fill rig's exact swap bytes (`relay-entry-with-print.json`: 0.25 wstETH ->
///         312,468,744,624,537,600 WETH wei) and `PropAMMFeeDoor`'s test vectors
///         (`FeeDoorNetAndCap.t.sol`, `FeeDoorListingKinds.t.sol`, `FeeDoorLimits.t.sol`).
contract EfficientPropAdapterFeeDoorTest is Test {
  // Exact fill-rig amounts (`relay-entry-with-print.json`):
  // amountIn = 0.25 wstETH, grossOut = 312,468,744,624,537,600 WETH wei.
  uint24 constant LISTING = 1;
  uint256 constant RIG_AMOUNT_IN = 250_000_000_000_000_000;
  uint256 constant RIG_GROSS_OUT = 312_468_744_624_537_600;
  uint256 constant FEE_500_PPM = 500;
  uint256 constant RIG_FEE_500 = 156_234_372_312_268; // floor(312468744624537600 * 500 / 1e6)
  uint256 constant RIG_NET_500 = 312_312_510_252_225_332;
  uint256 constant CAP_PPM = 50_000;
  uint256 constant RIG_FEE_CAP = 15_623_437_231_226_880; // floor(312468744624537600 * 50000 / 1e6)
  uint256 constant RIG_NET_CAP = 296_845_307_393_310_720;
  uint256 constant DUST = 12_345;

  EfficientPropAdapter adapter;
  MockFeeFront front;
  MockPropAMMFeeDoor feeDoor;
  StandardToken tokenIn;
  StandardToken tokenOut;
  address payPool = makeAddr('pool');
  address claimant = makeAddr('claimant');
  address recipient = makeAddr('recipient');

  function setUp() public {
    adapter = new EfficientPropAdapter();
    front = new MockFeeFront();
    tokenIn = new StandardToken();
    tokenOut = new StandardToken();
    front.setPool(payPool);
    front.setFixedGrossOut(RIG_GROSS_OUT);
    tokenOut.mint(address(front), type(uint128).max);
    // Seed door with 1 unit of each token (matching the deploy seeding row).
    feeDoor = new MockPropAMMFeeDoor(
      address(front), LISTING, address(tokenIn), address(tokenOut), claimant
    );
    tokenIn.mint(address(feeDoor), 1);
    tokenOut.mint(address(feeDoor), 1);
  }

  /// @dev Selectors and event topic match the contracts and fill rig byte for byte.
  function test_interfaceSelectorsAndTopicsMatchRealBytes() public pure {
    assertEq(
      IPropAMMFeeDoor.swapWithExtraFees.selector, bytes4(0x9e51844f), 'swapWithExtraFees selector'
    );
    assertEq(
      IPropAMMFeeDoorPaidEntry.swapPaidWithExtraFees.selector,
      bytes4(0x2fe9ed24),
      'swapPaidWithExtraFees selector'
    );
    assertEq(
      IPropAMMFeeDoor.ExtraFeeTaken.selector,
      bytes32(0xed665031e4fcde2b3bd64646c0471a50a67d44827d133fff5bff723a473cd504),
      'ExtraFeeTaken topic'
    );
    assertEq(
      IPropAMMFront.swapSender.selector,
      bytes4(0x00f79426),
      'swapSender selector matches relay-entry-with-print.json'
    );
  }

  /// @dev Plain listing (`creditMode == 0`) routed through the fee door with exact fill-rig bytes:
  ///      pays the pool the front names, calls `swapPaidWithExtraFees` with exact calldata, makes
  ///      no approval, retains floor fee at door, delivers exact net to recipient, leaves dust
  ///      untouched and zero allowance.
  function test_doorRoute_plainListing_fillRigBytes_exactNetAndEvent() public {
    front.setCreditMode(0);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN + DUST);
    tokenOut.mint(address(adapter), DUST);

    bytes memory expectedCall = abi.encodeCall(
      IPropAMMFeeDoorPaidEntry.swapPaidWithExtraFees,
      (
        address(tokenIn),
        address(tokenOut),
        RIG_AMOUNT_IN,
        RIG_NET_500,
        block.timestamp,
        FEE_500_PPM
      )
    );
    vm.expectCall(address(feeDoor), expectedCall);
    vm.expectCall(
      address(tokenIn), abi.encodeWithSignature('transfer(address,uint256)', payPool, RIG_AMOUNT_IN)
    );
    vm.expectCall(address(tokenIn), abi.encodeWithSelector(StandardToken.approve.selector), 0);
    vm.expectEmit(true, true, false, true, address(feeDoor));
    emit IPropAMMFeeDoor.ExtraFeeTaken(
      address(adapter), address(tokenOut), RIG_GROSS_OUT, RIG_FEE_500, FEE_500_PPM
    );

    bytes memory data =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_NET_500);
    (uint256 amountUnused, uint256 amountOut) = adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );

    assertEq(amountUnused, 0, 'exact-in consumes full input');
    assertEq(amountOut, RIG_NET_500, 'returns exact net output');
    assertEq(tokenOut.balanceOf(recipient), RIG_NET_500, 'recipient receives exact net');
    assertEq(tokenOut.balanceOf(address(feeDoor)), 1 + RIG_FEE_500, 'door keeps exact floor fee');
    assertEq(tokenIn.balanceOf(payPool), RIG_AMOUNT_IN, 'plain listing pays the pool ahead');
    assertEq(tokenIn.balanceOf(address(adapter)), DUST, 'input dust untouched');
    assertEq(tokenOut.balanceOf(address(adapter)), DUST, 'output dust untouched');
    assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0, 'no allowance stands');
    assertEq(front.lastEntry(), 2, 'plain listing used front paid entry via door');
    assertEq(feeDoor.paidCalls(), 1, 'plain listing used the door paid entry');
  }

  /// @dev Credit listing (`creditMode` 1 to 3) on a front that names its pool, as a newer build
  ///      does for every listing: the adapter pays that pool, the door fills through its paid entry
  ///      and no approval is made.
  function test_doorRoute_creditListing_poolNamed_paysAheadAndUsesThePaidEntry() public {
    front.setNamesEveryPool(true);
    bytes memory data =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_NET_500);
    bytes memory expectedCall = abi.encodeCall(
      IPropAMMFeeDoorPaidEntry.swapPaidWithExtraFees,
      (
        address(tokenIn),
        address(tokenOut),
        RIG_AMOUNT_IN,
        RIG_NET_500,
        block.timestamp,
        FEE_500_PPM
      )
    );
    vm.expectCall(address(tokenIn), abi.encodeWithSelector(StandardToken.approve.selector), 0);
    for (uint8 mode = 1; mode <= 3; ++mode) {
      uint256 snap = vm.snapshotState();
      front.setCreditMode(mode);
      assertEq(feeDoor.payPool(), payPool, 'the front names the pool of a credit listing');
      tokenIn.mint(address(adapter), RIG_AMOUNT_IN + DUST);
      tokenOut.mint(address(adapter), DUST);

      vm.expectCall(address(feeDoor), expectedCall);
      (uint256 amountUnused, uint256 amountOut) = adapter.executeEfficientProp(
        data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );

      assertEq(amountUnused, 0, 'exact-in consumes full input');
      assertEq(amountOut, RIG_NET_500, 'returns exact net output');
      assertEq(tokenOut.balanceOf(recipient), RIG_NET_500, 'recipient receives exact net');
      assertEq(tokenOut.balanceOf(address(feeDoor)), 1 + RIG_FEE_500, 'door keeps exact floor fee');
      assertEq(tokenIn.balanceOf(payPool), RIG_AMOUNT_IN, 'credit listing pays the pool ahead');
      assertEq(tokenIn.balanceOf(address(feeDoor)), 1, 'no input passes through the door');
      assertEq(tokenIn.balanceOf(address(adapter)), DUST, 'input dust untouched');
      assertEq(tokenOut.balanceOf(address(adapter)), DUST, 'output dust untouched');
      assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0, 'no allowance stands');
      assertEq(front.lastEntry(), 2, 'credit listing used front paid entry via door');
      assertEq(feeDoor.paidCalls(), 1, 'credit listing used the door paid entry');
      vm.revertToStateAndDelete(snap);
    }
  }

  /// @dev Credit listing (`creditMode == 2`, `payPoolOf == 0` as in `relay-entry-with-print.json`)
  ///      through the fee door: the door handles the pull (`swapSender`), adapter never pushes to
  ///      the pool, and neither adapter nor door retains any allowance.
  function test_doorRoute_creditListing_fillRigBytes_usesPullAndNeverPushes() public {
    front.setCreditMode(2);
    assertEq(feeDoor.payPool(), address(0), 'credit listing names no payPool');
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN + DUST);
    tokenOut.mint(address(adapter), DUST);

    bytes memory data =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_NET_500);
    (uint256 amountUnused, uint256 amountOut) = adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );

    assertEq(amountUnused, 0);
    assertEq(amountOut, RIG_NET_500);
    assertEq(tokenOut.balanceOf(recipient), RIG_NET_500);
    assertEq(tokenOut.balanceOf(address(feeDoor)), 1 + RIG_FEE_500);
    assertEq(tokenIn.balanceOf(payPool), 0, 'credit listing never pays pool ahead of call');
    assertEq(tokenIn.balanceOf(address(front)), RIG_AMOUNT_IN, 'front pulled input from door');
    assertEq(tokenIn.balanceOf(address(feeDoor)), 1, 'door input balance ends where it began');
    assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0);
    assertEq(tokenIn.allowance(address(feeDoor), address(front)), 0);
    assertEq(front.lastEntry(), 1, 'credit listing used front swapSender pull');
  }

  /// @dev On a credit listing refusal, nothing moves and no allowance survives even if a caller
  ///      catches the revert.
  function test_doorRoute_creditListing_revertLeavesNothingMoved() public {
    front.setCreditMode(2);
    front.setRevertSwap(true);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

    bytes memory data =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_NET_500);
    vm.expectRevert(MockFeeFront.NotEnoughDepth.selector);
    adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );

    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'adapter keeps full input');
    assertEq(tokenIn.balanceOf(payPool), 0, 'pool untouched');
    assertEq(tokenIn.balanceOf(address(feeDoor)), 1, 'door untouched');
    assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0, 'no allowance stands');

    // Even when a caller catches the revert, the adapter never pushed ahead of the call.
    bool reverted;
    try adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    ) {
      assertTrue(false, 'expected revert');
    } catch (bytes memory err) {
      reverted = true;
      assertEq(err, abi.encodeWithSelector(MockFeeFront.NotEnoughDepth.selector));
    }
    assertTrue(reverted);
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN);
    assertEq(tokenIn.balanceOf(payPool), 0);
    assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0);
  }

  /// @dev A refusal after the payment on the fee-door route, on each credit mode and on both builds
  ///      of the front: the pool is paid first wherever the front names it, a listing with no
  ///      credit mode on both builds and the three with one on the newer build. The front refuses
  ///      the fill and the whole call is undone: a caller that catches it holds its input, the pool
  ///      holds none and no approval stands. The same where the door itself refuses after the
  ///      front's fill, on its net minimum.
  function test_doorRoute_refusalAfterThePayment_leavesTheInputWhole() public {
    bytes memory data = abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM);
    uint256 frontHolds = tokenOut.balanceOf(address(front));
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    // five payments under the front's refusal and one under the door's
    vm.expectCall(
      address(tokenIn),
      abi.encodeWithSignature('transfer(address,uint256)', payPool, RIG_AMOUNT_IN),
      6
    );

    front.setRevertSwap(true);
    for (uint256 names; names < 2; ++names) {
      front.setNamesEveryPool(names == 1);
      for (uint8 mode; mode <= 3; ++mode) {
        front.setCreditMode(mode);
        try adapter.executeEfficientProp(
          data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
        ) {
          revert('a refused fill must not pass');
        } catch (bytes memory why) {
          assertEq(why, abi.encodePacked(MockFeeFront.NotEnoughDepth.selector), 'front refuses');
        }
        _assertDoorRouteMovedNothing(frontHolds);
      }
    }

    // the door's own refusal, after the front's fill paid it the gross: a minimum above the net
    front.setRevertSwap(false);
    front.setCreditMode(0);
    bytes memory dataAboveNet =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_NET_500 + 1);
    try adapter.executeEfficientProp(
      dataAboveNet, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    ) {
      revert('a fill under its minimum must not pass');
    } catch (bytes memory why) {
      assertEq(
        why,
        abi.encodeWithSelector(IPropAMMFeeDoor.MinAmountOut.selector, RIG_NET_500, RIG_NET_500 + 1),
        'door refuses on the net'
      );
    }
    _assertDoorRouteMovedNothing(frontHolds);
  }

  /// @dev After a refused fill through `feeDoor`: the adapter holds its whole input, the pool and
  ///      the door hold none of it, the front holds the output it held and no approval stands.
  function _assertDoorRouteMovedNothing(uint256 frontHolds) internal view {
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'the input is whole');
    assertEq(tokenIn.balanceOf(payPool), 0, 'the pool keeps none');
    assertEq(tokenIn.balanceOf(address(feeDoor)), 1, 'the door keeps none');
    assertEq(tokenOut.balanceOf(address(front)), frontHolds, 'the front paid nothing');
    assertEq(tokenOut.balanceOf(address(feeDoor)), 1, 'the door kept no fee');
    assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0, 'no allowance stands');
  }

  /// @dev A door without the paid entry. Where the front names a pool, the adapter pays it and the
  ///      door refuses the call it does not have: the whole call is undone, the input whole and the
  ///      pool unpaid, and nothing is approved. Where the front names none, the same door fills by
  ///      its pull.
  function test_doorRoute_doorWithoutThePaidEntry_isRefusedWithTheInputWhole() public {
    PullOnlyFeeDoor pullDoor = new PullOnlyFeeDoor(address(front), LISTING);
    bytes memory data = abi.encode(address(front), uint256(LISTING), address(pullDoor), FEE_500_PPM);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

    // 1. The front names a pool: paid, then refused by the door with no revert data of its own.
    front.setCreditMode(0);
    vm.expectCall(
      address(tokenIn), abi.encodeWithSignature('transfer(address,uint256)', payPool, RIG_AMOUNT_IN)
    );
    try adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    ) {
      revert('a door without the paid entry must not fill a paid input');
    } catch (bytes memory why) {
      assertEq(why.length, 0, 'the door has no such entry');
    }
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'the input is whole');
    assertEq(tokenIn.balanceOf(payPool), 0, 'the pool keeps none');
    assertEq(tokenIn.balanceOf(address(pullDoor)), 0, 'the door keeps none');
    assertEq(tokenOut.balanceOf(recipient), 0, 'nothing is paid');
    assertEq(tokenIn.allowance(address(adapter), address(pullDoor)), 0, 'no allowance stands');

    // 2. The front names none (a credit listing on an older build): the door's pull fills it.
    front.setCreditMode(2);
    (uint256 amountUnused, uint256 amountOut) = adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(amountUnused, 0, 'exact-in consumes full input');
    assertEq(amountOut, RIG_GROSS_OUT, 'the pull fills the whole input');
    assertEq(tokenOut.balanceOf(recipient), RIG_GROSS_OUT, 'recipient is paid');
    assertEq(tokenIn.balanceOf(payPool), 0, 'the pool is not paid ahead');
    assertEq(tokenIn.balanceOf(address(adapter)), 0, 'none is left');
    assertEq(tokenIn.allowance(address(adapter), address(pullDoor)), 0, 'no allowance stands');
    assertEq(front.lastEntry(), 1, 'the pull');
  }

  /// @dev The input's kinds on the paid entry: a standard token, USDT (no return value), one that
  ///      returns nothing and one with a 96-bit allowance each reach the pool by a transfer, and no
  ///      allowance to the door is left.
  function test_doorRoute_paidEntry_tokenKinds_reachThePool() public {
    front.setCreditMode(0);
    _checkPaidDoorToken(ApprovalTokenBase(address(new StandardToken())), 1000e6);
    _checkPaidDoorToken(ApprovalTokenBase(address(new ZeroFirstToken())), 1000e6);
    _checkPaidDoorToken(ApprovalTokenBase(address(new NoReturnToken())), 1000e6);
    _checkPaidDoorToken(ApprovalTokenBase(address(new Uint96Token())), type(uint96).max - 1);
  }

  function _checkPaidDoorToken(ApprovalTokenBase tok, uint256 amt) internal {
    MockPropAMMFeeDoor d =
      new MockPropAMMFeeDoor(address(front), LISTING, address(tok), address(tokenOut), claimant);
    tok.mint(address(adapter), amt);
    bytes memory data = abi.encode(address(front), uint256(LISTING), address(d), FEE_500_PPM);
    (, uint256 outAmt) =
      adapter.executeEfficientProp(data, amt, address(tok), address(tokenOut), recipient);
    assertEq(outAmt, RIG_NET_500);
    assertEq(d.paidCalls(), 1, 'the door paid entry');
    assertEq(tok.balanceOf(payPool), amt, 'the pool is paid the whole input');
    assertEq(tok.balanceOf(address(adapter)), 0, 'none is left');
    assertEq(tok.allowance(address(adapter), address(d)), 0, 'no allowance stands');
  }

  /// @dev Mirrors `FeeDoorNetAndCap.t.sol` `test_minimum_isHeldOnTheNet`: `minOut == net` fills,
  ///      `net + 1` and `gross` revert `MinAmountOut`, and `gross + 1` reverts `Slippage` at front.
  function test_doorRoute_minimumIsHeldOnNet() public {
    front.setCreditMode(2);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

    // 1 wei above net -> door's MinAmountOut
    bytes memory dataAboveNet =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_NET_500 + 1);
    vm.expectRevert(
      abi.encodeWithSelector(IPropAMMFeeDoor.MinAmountOut.selector, RIG_NET_500, RIG_NET_500 + 1)
    );
    adapter.executeEfficientProp(
      dataAboveNet, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );

    // minOut == gross -> still above net -> MinAmountOut
    bytes memory dataGross =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_GROSS_OUT);
    vm.expectRevert(
      abi.encodeWithSelector(IPropAMMFeeDoor.MinAmountOut.selector, RIG_NET_500, RIG_GROSS_OUT)
    );
    adapter.executeEfficientProp(
      dataGross, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );

    // minOut == gross + 1 -> front's own Slippage refusal
    bytes memory dataAboveGross = abi.encode(
      address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_GROSS_OUT + 1
    );
    vm.expectRevert(MockFeeFront.Slippage.selector);
    adapter.executeEfficientProp(
      dataAboveGross, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );

    // Nothing moved after refusals; exact net now succeeds.
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN);
    bytes memory dataExactNet =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, RIG_NET_500);
    (, uint256 amountOut) = adapter.executeEfficientProp(
      dataExactNet, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(amountOut, RIG_NET_500);
  }

  /// @dev Mirrors `FeeDoorNetAndCap.t.sol` `test_cap_trimsAndNeverReverts`: fees above 50,000 ppm
  ///      (5%) are trimmed to 50,000 ppm by the door and fill, never reverting.
  function test_doorRoute_feeAboveCeilingIsTrimmedNeverReverted() public {
    uint256[5] memory asked = [uint256(CAP_PPM), CAP_PPM + 1, 60_000, 1_000_000, type(uint256).max];
    for (uint256 i; i < asked.length; ++i) {
      uint256 snap = vm.snapshotState();
      front.setCreditMode(i % 2 == 0 ? 0 : 2);
      tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

      vm.expectEmit(true, true, false, true, address(feeDoor));
      emit IPropAMMFeeDoor.ExtraFeeTaken(
        address(adapter), address(tokenOut), RIG_GROSS_OUT, RIG_FEE_CAP, CAP_PPM
      );

      bytes memory data =
        abi.encode(address(front), uint256(LISTING), address(feeDoor), asked[i], RIG_NET_CAP);
      (uint256 unused, uint256 amountOut) = adapter.executeEfficientProp(
        data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
      assertEq(unused, 0);
      assertEq(amountOut, RIG_NET_CAP, 'trimmed to 50,000 ppm');
      assertEq(tokenOut.balanceOf(recipient), RIG_NET_CAP);
      assertEq(tokenOut.balanceOf(address(feeDoor)), 1 + RIG_FEE_CAP);
      vm.revertToStateAndDelete(snap);
    }
  }

  /// @dev Floor rounding vectors from `FeeDoorNetAndCap.t.sol` `test_feeOf_floorsAndTrims`.
  function test_doorRoute_feeOfFloorRoundingVectors() public {
    // gross = 1,999,999 at 500 ppm -> fee = 999, net = 1,999,000
    front.setFixedGrossOut(1_999_999);
    tokenIn.mint(address(adapter), 1000);
    bytes memory data1 = abi.encode(
      address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, uint256(1_999_000)
    );
    (, uint256 out1) =
      adapter.executeEfficientProp(data1, 1000, address(tokenIn), address(tokenOut), recipient);
    assertEq(out1, 1_999_000);
    assertEq(tokenOut.balanceOf(address(feeDoor)), 1 + 999);

    // gross = 1,999 at 500 ppm -> fee = 0 (dust), net = 1,999
    front.setFixedGrossOut(1999);
    tokenIn.mint(address(adapter), 1000);
    bytes memory data2 =
      abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM, uint256(1999));
    (, uint256 out2) =
      adapter.executeEfficientProp(data2, 1000, address(tokenIn), address(tokenOut), recipient);
    assertEq(out2, 1999);
    assertEq(tokenOut.balanceOf(address(feeDoor)), 1 + 999, 'dust pays zero fee');
  }

  /// @dev A fee of 0 (3-word or 4-word data) takes the door's plain path and delivers full gross.
  function test_doorRoute_zeroFeeTakesPlainPath() public {
    // 3-word data: (front, listing, feeDoor) -> extraFeePpm defaults to 0, minOut defaults to 1.
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    bytes memory data3 = abi.encode(address(front), uint256(LISTING), address(feeDoor));
    (, uint256 out3) = adapter.executeEfficientProp(
      data3, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(out3, RIG_GROSS_OUT);
    assertEq(tokenOut.balanceOf(recipient), RIG_GROSS_OUT);
    assertEq(tokenOut.balanceOf(address(feeDoor)), 1, 'no fee retained at 0 ppm');

    // 4-word data with explicit 0 ppm.
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    bytes memory data4 = abi.encode(address(front), uint256(LISTING), address(feeDoor), uint256(0));
    (, uint256 out4) = adapter.executeEfficientProp(
      data4, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(out4, RIG_GROSS_OUT);
    assertEq(tokenOut.balanceOf(address(feeDoor)), 1);
  }

  /// @dev When `recipient == address(adapter)`, the net stays in the adapter with no extra send.
  function test_doorRoute_recipientIsAdapter() public {
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    uint256 before = tokenOut.balanceOf(address(adapter));
    bytes memory data = abi.encode(address(front), uint256(LISTING), address(feeDoor), FEE_500_PPM);
    (, uint256 amountOut) = adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), address(adapter)
    );
    assertEq(amountOut, RIG_NET_500);
    assertEq(tokenOut.balanceOf(address(adapter)) - before, RIG_NET_500);
  }

  /// @dev Approval token kinds (USDT zero-first, no-return, uint96) all leave zero allowance on the
  ///      fee door route.
  function test_doorRoute_approvalTokenKinds_leaveNoAllowance() public {
    _checkDoorApprovalToken(ApprovalTokenBase(address(new StandardToken())), 1000e6);
    ZeroFirstToken usdt = new ZeroFirstToken();
    MockPropAMMFeeDoor usdtDoor =
      new MockPropAMMFeeDoor(address(front), LISTING, address(usdt), address(tokenOut), claimant);
    // Standing allowance on USDT before calling adapter: forceApprove clears it first.
    vm.prank(address(adapter));
    usdt.approve(address(usdtDoor), 7);
    usdt.mint(address(usdtDoor), 1);
    tokenOut.mint(address(usdtDoor), 1);
    usdt.mint(address(adapter), 1000e6);
    bytes memory data = abi.encode(address(front), uint256(LISTING), address(usdtDoor), FEE_500_PPM);
    adapter.executeEfficientProp(data, 1000e6, address(usdt), address(tokenOut), recipient);
    assertEq(usdt.allowance(address(adapter), address(usdtDoor)), 0);
    assertEq(usdt.allowance(address(usdtDoor), address(front)), 0);

    _checkDoorApprovalToken(ApprovalTokenBase(address(new NoReturnToken())), 1000e6);
    _checkDoorApprovalToken(ApprovalTokenBase(address(new Uint96Token())), type(uint96).max - 1);
  }

  function _checkDoorApprovalToken(ApprovalTokenBase tok, uint256 amt) internal {
    MockPropAMMFeeDoor d =
      new MockPropAMMFeeDoor(address(front), LISTING, address(tok), address(tokenOut), claimant);
    tok.mint(address(d), 1);
    tokenOut.mint(address(d), 1);
    tok.mint(address(adapter), amt);
    front.setCreditMode(2);
    bytes memory data = abi.encode(address(front), uint256(LISTING), address(d), FEE_500_PPM);
    (, uint256 outAmt) =
      adapter.executeEfficientProp(data, amt, address(tok), address(tokenOut), recipient);
    assertEq(outAmt, RIG_NET_500);
    assertEq(tok.allowance(address(adapter), address(d)), 0);
    assertEq(tok.allowance(address(d), address(front)), 0);
  }

  /// @dev Empty fee door (2-word data, or 3/4/5-word data with `feeDoor == address(0)`) routes
  ///      directly to `front`, paying full gross and never calling any fee door.
  function test_emptyDoorField_routesToFront() public {
    bytes[4] memory payloads = [
      abi.encode(address(front), uint256(LISTING)),
      abi.encode(address(front), uint256(LISTING), address(0)),
      abi.encode(address(front), uint256(LISTING), address(0), FEE_500_PPM),
      abi.encode(address(front), uint256(LISTING), address(0), FEE_500_PPM, RIG_NET_500)
    ];
    for (uint256 i; i < payloads.length; ++i) {
      uint256 snap = vm.snapshotState();
      uint256 expectedMinOut = i == 3 ? RIG_NET_500 : uint256(1);
      // Plain listing -> swapExactInPaid
      front.setCreditMode(0);
      tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
      bytes memory paidCall = abi.encodeCall(
        IPropAMMFront.swapExactInPaid,
        (
          address(tokenIn),
          address(tokenOut),
          RIG_AMOUNT_IN,
          expectedMinOut,
          recipient,
          block.timestamp,
          LISTING
        )
      );
      vm.expectCall(address(front), paidCall);
      (, uint256 outPlain) = adapter.executeEfficientProp(
        payloads[i], RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
      assertEq(outPlain, RIG_GROSS_OUT, 'front route delivers full gross');
      assertEq(front.lastEntry(), 2, 'plain front route uses swapExactInPaid');
      assertEq(feeDoor.calls(), 0, 'fee door never called');
      vm.revertToState(snap);

      // Credit listing -> swapSender (matches relay-entry-with-print.json selector 0x00f79426)
      front.setCreditMode(2);
      tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
      bytes memory senderCall = abi.encodeCall(
        IPropAMMFront.swapSender,
        (
          address(tokenIn),
          address(tokenOut),
          RIG_AMOUNT_IN,
          expectedMinOut,
          recipient,
          block.timestamp,
          LISTING
        )
      );
      vm.expectCall(address(front), senderCall);
      (, uint256 outCredit) = adapter.executeEfficientProp(
        payloads[i], RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
      assertEq(outCredit, RIG_GROSS_OUT, 'credit front route delivers full gross');
      assertEq(front.lastEntry(), 1, 'credit front route uses swapSender');
      assertEq(tokenIn.balanceOf(payPool), 0, 'credit front route never pays pool ahead');
      assertEq(feeDoor.calls(), 0, 'fee door never called');
      vm.revertToStateAndDelete(snap);
    }
  }

  /// @dev A fee door address with no code (EOA or EIP-7702 23-byte delegation) is refused with
  ///      `FeeDoorNoCode` before any approval or transfer occurs.
  function test_doorAddressWithNoCode_revertsBeforeApprovalOrTransfer() public {
    address eoa = makeAddr('codelessDoor');
    assertEq(eoa.code.length, 0);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

    bytes memory dataEoa = abi.encode(address(front), uint256(LISTING), eoa, FEE_500_PPM);
    vm.expectRevert(abi.encodeWithSelector(EfficientPropAdapter.FeeDoorNoCode.selector, eoa));
    adapter.executeEfficientProp(
      dataEoa, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(tokenIn.allowance(address(adapter), eoa), 0, 'no approval granted to codeless door');
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'input untouched');

    // EIP-7702 23-byte delegation (0xef0100 + 20-byte target) is also refused.
    address delegated = makeAddr('delegatedDoor');
    vm.etch(delegated, hex'ef01000000000000000000000000000000000000000001');
    assertEq(delegated.code.length, 23);

    bytes memory dataDel = abi.encode(address(front), uint256(LISTING), delegated, FEE_500_PPM);
    vm.expectRevert(abi.encodeWithSelector(EfficientPropAdapter.FeeDoorNoCode.selector, delegated));
    adapter.executeEfficientProp(
      dataDel, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(tokenIn.allowance(address(adapter), delegated), 0);
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN);
  }

  /// @dev L2: a fee door whose `FRONT()` or `LISTING()` does not match data words 0 and 1 is
  ///      refused with `FeeDoorMismatch` before any approval or swap call.
  function test_doorRoute_mismatchedFrontOrListing_revertsBeforeApproval() public {
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

    // 1. Door serving a different front than word 0.
    MockFeeFront otherFront = new MockFeeFront();
    MockPropAMMFeeDoor wrongFrontDoor = new MockPropAMMFeeDoor(
      address(otherFront), LISTING, address(tokenIn), address(tokenOut), claimant
    );
    bytes memory dataFront =
      abi.encode(address(front), uint256(LISTING), address(wrongFrontDoor), FEE_500_PPM);
    address badFrontAddr = address(wrongFrontDoor);
    vm.expectRevert(
      abi.encodeWithSelector(EfficientPropAdapter.FeeDoorMismatch.selector, badFrontAddr)
    );
    adapter.executeEfficientProp(
      dataFront, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(tokenIn.allowance(address(adapter), badFrontAddr), 0, 'no approval');
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'input untouched');
    assertEq(wrongFrontDoor.calls(), 0, 'door never called');

    // 2. Door serving a different listing id than word 1.
    MockPropAMMFeeDoor wrongListingDoor = new MockPropAMMFeeDoor(
      address(front), LISTING + 1, address(tokenIn), address(tokenOut), claimant
    );
    bytes memory dataList =
      abi.encode(address(front), uint256(LISTING), address(wrongListingDoor), FEE_500_PPM);
    address badListAddr = address(wrongListingDoor);
    vm.expectRevert(
      abi.encodeWithSelector(EfficientPropAdapter.FeeDoorMismatch.selector, badListAddr)
    );
    adapter.executeEfficientProp(
      dataList, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(tokenIn.allowance(address(adapter), badListAddr), 0);
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN);
    assertEq(wrongListingDoor.calls(), 0);

    // 3. Word 1 carries dirty upper bits above uint24 -> refused with InvalidListing before any
    //    door calls.
    uint256 dirtyListing = uint256(LISTING) | (uint256(1) << 24);
    bytes memory dataDirty = abi.encode(address(front), dirtyListing, address(feeDoor), FEE_500_PPM);
    vm.expectRevert(EfficientPropAdapter.InvalidListing.selector);
    adapter.executeEfficientProp(
      dataDirty, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0);
    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN);
    assertEq(feeDoor.calls(), 0);
  }

  /// @dev Listing id 0 or above `type(uint24).max` reverts `InvalidListing` on both front and
  ///      fee-door routes before any transfer, approval, or external call.
  function test_invalidListing_revertsOnFrontAndDoorRoutes() public {
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

    uint256 overflowOne = uint256(type(uint24).max) + 1;
    uint256 dirtyListing = uint256(LISTING) | (uint256(1) << 24);
    bytes[6] memory bad = [
      abi.encode(address(front), uint256(0)),
      abi.encode(address(front), overflowOne),
      abi.encode(address(front), dirtyListing),
      abi.encode(address(front), type(uint256).max, address(0), uint256(0), uint256(1)),
      abi.encode(address(front), uint256(0), address(feeDoor), FEE_500_PPM),
      abi.encode(address(front), overflowOne, address(feeDoor), FEE_500_PPM)
    ];

    for (uint256 i; i < bad.length; ++i) {
      vm.expectRevert(EfficientPropAdapter.InvalidListing.selector);
      adapter.executeEfficientProp(
        bad[i], RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
    }

    assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'input untouched');
    assertEq(tokenIn.balanceOf(payPool), 0, 'pool untouched');
    assertEq(tokenIn.allowance(address(adapter), address(front)), 0, 'no front approval');
    assertEq(tokenIn.allowance(address(adapter), address(feeDoor)), 0, 'no door approval');
    assertEq(feeDoor.calls(), 0, 'fee door never called');
  }

  /// @dev The largest valid listing id (`type(uint24).max`) is accepted on both front and
  ///      fee-door routes without truncation or revert.
  function test_maxUint24Listing_acceptedOnFrontAndDoorRoutes() public {
    uint24 maxListing = type(uint24).max;
    uint256 snap = vm.snapshotState();

    // 1. Front route: custody listing at `type(uint24).max`.
    front.setCreditMode(0);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    bytes memory frontData = abi.encode(address(front), uint256(maxListing));
    // two calls, one on each route
    vm.expectCall(address(front), abi.encodeCall(MockFeeFront.payPoolOf, (maxListing)), 2);
    (uint256 frontUnused, uint256 frontOut) = adapter.executeEfficientProp(
      frontData, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(frontUnused, 0, 'front max uint24 consumes full input');
    assertEq(frontOut, RIG_GROSS_OUT, 'front max uint24 returns gross output');
    assertEq(front.lastEntry(), 2, 'front max uint24 uses swapExactInPaid');
    vm.revertToState(snap);

    // 2. Fee-door route: door pinned to `type(uint24).max`.
    MockPropAMMFeeDoor maxDoor = new MockPropAMMFeeDoor(
      address(front), maxListing, address(tokenIn), address(tokenOut), claimant
    );
    tokenIn.mint(address(maxDoor), 1);
    tokenOut.mint(address(maxDoor), 1);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    bytes memory doorData =
      abi.encode(address(front), uint256(maxListing), address(maxDoor), FEE_500_PPM, RIG_NET_500);
    (uint256 doorUnused, uint256 doorOut) = adapter.executeEfficientProp(
      doorData, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(doorUnused, 0, 'door max uint24 consumes full input');
    assertEq(doorOut, RIG_NET_500, 'door max uint24 returns net output');
    assertEq(maxDoor.calls(), 1, 'door max uint24 called once');
    vm.revertToStateAndDelete(snap);
  }

  /// @dev 5-word `minAmountOut` is enforced on both custody and credit front routes, reverting
  ///      when output is below `minAmountOut`, passing exact `minAmountOut` when met, and
  ///      defaulting to 1 when word 4 is 0.
  function test_frontRoute_fiveWordMinAmountOut_enforcedOnCustodyAndCredit() public {
    uint8[2] memory modes = [uint8(0), uint8(2)];
    for (uint256 i; i < modes.length; ++i) {
      uint256 snap = vm.snapshotState();
      front.setCreditMode(modes[i]);
      tokenIn.mint(address(adapter), RIG_AMOUNT_IN);

      // Output < minAmountOut -> front reverts Slippage.
      bytes memory dataTooHigh =
        abi.encode(address(front), uint256(LISTING), address(0), uint256(0), RIG_GROSS_OUT + 1);
      vm.expectRevert(MockFeeFront.Slippage.selector);
      adapter.executeEfficientProp(
        dataTooHigh, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
      assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'input untouched after revert');
      assertEq(tokenIn.balanceOf(payPool), 0, 'pool untouched after revert');
      assertEq(tokenIn.allowance(address(adapter), address(front)), 0, 'no allowance after revert');

      // Output == minAmountOut -> succeeds with exact minAmountOut forwarded.
      bytes memory dataExact =
        abi.encode(address(front), uint256(LISTING), address(0), uint256(0), RIG_GROSS_OUT);
      bytes memory expectedCall = modes[i] == 0
        ? abi.encodeCall(
          IPropAMMFront.swapExactInPaid,
          (
            address(tokenIn),
            address(tokenOut),
            RIG_AMOUNT_IN,
            RIG_GROSS_OUT,
            recipient,
            block.timestamp,
            LISTING
          )
        )
        : abi.encodeCall(
          IPropAMMFront.swapSender,
          (
            address(tokenIn),
            address(tokenOut),
            RIG_AMOUNT_IN,
            RIG_GROSS_OUT,
            recipient,
            block.timestamp,
            LISTING
          )
        );
      vm.expectCall(address(front), expectedCall);
      (, uint256 amountOut) = adapter.executeEfficientProp(
        dataExact, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
      assertEq(amountOut, RIG_GROSS_OUT, 'exact minAmountOut succeeds');
      assertEq(front.lastEntry(), modes[i] == 0 ? 2 : 1, 'expected front entry');
      vm.revertToState(snap);

      // Explicit minAmountOut == 0 in word 4 defaults to 1.
      front.setCreditMode(modes[i]);
      tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
      bytes memory dataZeroMin =
        abi.encode(address(front), uint256(LISTING), address(0), uint256(0), uint256(0));
      bytes memory defaultCall = modes[i] == 0
        ? abi.encodeCall(
          IPropAMMFront.swapExactInPaid,
          (
            address(tokenIn),
            address(tokenOut),
            RIG_AMOUNT_IN,
            uint256(1),
            recipient,
            block.timestamp,
            LISTING
          )
        )
        : abi.encodeCall(
          IPropAMMFront.swapSender,
          (
            address(tokenIn),
            address(tokenOut),
            RIG_AMOUNT_IN,
            uint256(1),
            recipient,
            block.timestamp,
            LISTING
          )
        );
      vm.expectCall(address(front), defaultCall);
      (, uint256 amountOutZeroMin) = adapter.executeEfficientProp(
        dataZeroMin, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
      assertEq(amountOutZeroMin, RIG_GROSS_OUT, 'zero minAmountOut defaults to 1');
      vm.revertToStateAndDelete(snap);
    }
  }

  /// @dev Front route takes the pool, and with it the entry, from `payPoolOf(listing)` alone and
  ///      never reads `doorView`.
  function test_frontRoute_asksPayPoolOfWithoutReadingDoorView() public {
    front.setRevertDoorView(true);
    bytes memory data = abi.encode(address(front), uint256(LISTING));

    // 1. Custody listing (`creditMode == 0`, nonzero `pool`): pushes to that pool, no `doorView`.
    uint256 snap = vm.snapshotState();
    front.setCreditMode(0);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    vm.expectCall(address(front), abi.encodeCall(MockFeeFront.payPoolOf, (LISTING)));
    (, uint256 outCustody) = adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(outCustody, RIG_GROSS_OUT, 'custody fill succeeds without doorView');
    assertEq(tokenIn.balanceOf(payPool), RIG_AMOUNT_IN, 'paid directly to the named pool');
    assertEq(front.lastEntry(), 2, 'custody listing uses swapExactInPaid');
    vm.revertToState(snap);

    // 2. Credit listing the front names no pool for: pulls via `swapSender`,
    //    never reads `doorView`.
    front.setCreditMode(2);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    vm.expectCall(address(front), abi.encodeCall(MockFeeFront.payPoolOf, (LISTING)));
    (, uint256 outCredit) = adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(outCredit, RIG_GROSS_OUT, 'credit fill succeeds without doorView');
    assertEq(tokenIn.balanceOf(payPool), 0, 'credit listing never pays pool ahead');
    assertEq(tokenIn.allowance(address(adapter), address(front)), 0, 'no allowance stands');
    assertEq(front.lastEntry(), 1, 'credit listing uses swapSender');
    vm.revertToState(snap);

    // 3. Unbound listing (`creditMode == 0`, `pool == address(0)`): pulls via `swapSender`, no
    //    `doorView`.
    front.setCreditMode(0);
    front.setPool(address(0));
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    vm.expectCall(address(front), abi.encodeCall(MockFeeFront.payPoolOf, (LISTING)));
    (, uint256 outUnbound) = adapter.executeEfficientProp(
      data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
    );
    assertEq(outUnbound, RIG_GROSS_OUT, 'unbound fallback succeeds without doorView');
    assertEq(front.lastEntry(), 1, 'zero pool falls back to swapSender');
    vm.revertToStateAndDelete(snap);
  }

  /// @dev A refusal after the payment, on each credit mode and on both builds of the front: the
  ///      whole call is undone, so a caller that catches it holds its input, the pool holds none
  ///      and no approval stands. The pool is paid first wherever the front names it: a listing
  ///      with no credit mode on both builds, and the three with one on the newer build.
  function test_frontRoute_refusalAfterThePayment_leavesTheInputWhole() public {
    bytes memory data = abi.encode(address(front), uint256(LISTING));
    front.setRevertSwap(true);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    vm.expectCall(
      address(tokenIn),
      abi.encodeWithSignature('transfer(address,uint256)', payPool, RIG_AMOUNT_IN),
      5
    );
    for (uint256 names; names < 2; ++names) {
      front.setNamesEveryPool(names == 1);
      for (uint8 mode; mode <= 3; ++mode) {
        front.setCreditMode(mode);
        try adapter.executeEfficientProp(
          data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
        ) {
          revert('a refused fill must not pass');
        } catch (bytes memory why) {
          assertEq(why, abi.encodePacked(MockFeeFront.NotEnoughDepth.selector), 'front refuses');
        }
        assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'the input is whole');
        assertEq(tokenIn.balanceOf(payPool), 0, 'the pool keeps none');
        assertEq(tokenIn.allowance(address(adapter), address(front)), 0, 'no allowance stands');
      }
    }
  }

  /// @dev A listing never reserved, on both builds: the front names no pool for it, and its
  ///      allowance entry refuses the fill, the input left whole.
  function test_frontRoute_unreservedListing_isRefusedByThePull() public {
    bytes memory data = abi.encode(address(front), uint256(LISTING));
    front.setPool(address(0));
    front.setRevertSwap(true);
    tokenIn.mint(address(adapter), RIG_AMOUNT_IN);
    vm.expectCall(address(front), abi.encodeWithSelector(IPropAMMFront.swapSender.selector), 2);
    for (uint256 names; names < 2; ++names) {
      front.setNamesEveryPool(names == 1);
      try adapter.executeEfficientProp(
        data, RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      ) {
        revert('a refused fill must not pass');
      } catch (bytes memory why) {
        assertEq(why, abi.encodePacked(MockFeeFront.NotEnoughDepth.selector), 'the front refuses');
      }
      assertEq(tokenIn.balanceOf(address(adapter)), RIG_AMOUNT_IN, 'the input is whole');
    }
  }

  /// @dev Malformed calldata lengths revert `InvalidDataLength`.
  function test_invalidDataLength_reverts() public {
    bytes[4] memory bad = [new bytes(0), abi.encode(address(front)), new bytes(95), new bytes(192)];
    for (uint256 i; i < bad.length; ++i) {
      vm.expectRevert(EfficientPropAdapter.InvalidDataLength.selector);
      adapter.executeEfficientProp(
        bad[i], RIG_AMOUNT_IN, address(tokenIn), address(tokenOut), recipient
      );
    }
  }
}
