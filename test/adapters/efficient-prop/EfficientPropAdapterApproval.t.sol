// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import '../../helpers/ApprovalTokens.sol';
import 'src/adapters/efficient-prop/EfficientPropAdapter.sol';

/// @notice A front that fills one for one: `swapSender` pulls the whole input from its caller,
///         `swapExactInPaid` takes the input already paid to the pool it names, and each pays the
///         output from its own balance. `doorView` answers the listing's credit mode and pool in
///         the front's own layout, 25 words, or the earlier build's 24 (`setViewWords`); `entry`
///         is the entry the last fill took (1 `swapSender`, 2 `swapExactInPaid`).
contract MockPropAMMFront {
  using TokenHelper for address;

  address public pool;
  uint8 public creditMode;
  uint256 public viewWords = 25;
  /// @dev The front names its pool for every listing, as a newer build does; unset, it names none
  ///      for a listing with a credit mode, as an older build does.
  bool public namesEveryPool;
  uint8 public entry;

  function setPool(address p) external {
    pool = p;
  }

  function setCreditMode(uint8 mode) external {
    creditMode = mode;
  }

  function setViewWords(uint256 words) external {
    viewWords = words;
  }

  function setNamesEveryPool(bool names) external {
    namesEveryPool = names;
  }

  /// @dev The pool a payer sends a fill's input to before the paid entry: zero, the pull.
  function payPoolOf(uint24) external view returns (address) {
    return creditMode == 0 || namesEveryPool ? pool : address(0);
  }

  /// @dev The view's words: the pool at word 3, the credit mode at word 15, the rest zero.
  function doorView(uint24) external view returns (bytes memory) {
    bytes memory ret = new bytes(32 * viewWords);
    (address p, uint256 mode) = (pool, creditMode);
    assembly {
      mstore(add(ret, 128), p)
      mstore(add(ret, 512), mode)
      return(add(ret, 32), mload(ret))
    }
  }

  function swapSender(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256,
    address recipient,
    uint256,
    uint24
  ) external returns (uint256) {
    entry = 1;
    tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);
    tokenOut.safeTransfer(recipient, amountIn);
    return amountIn;
  }

  function swapExactInPaid(
    address,
    address tokenOut,
    uint256 amountIn,
    uint256,
    address recipient,
    uint256,
    uint24
  ) external returns (uint256) {
    entry = 2;
    tokenOut.safeTransfer(recipient, amountIn);
    return amountIn;
  }
}

/// @notice The adapter's entries and approvals, against a mock front and one token of each kind an
///         approval meets. The front picks the entry by the pool it names (`payPoolOf`): where it
///         names none, as an older build does for a credit listing, the fill goes through the
///         allowance entry and the pool is paid nothing. That fill approves the front for exactly
///         the input, which the front pulls whole, so no allowance outlives the call, for a
///         standard token, a token that refuses a nonzero-to-nonzero approval and returns nothing
///         (USDT), one that returns nothing, and one with a 96-bit allowance (UNI, COMP).
contract EfficientPropAdapterApprovalTest is Test {
  uint24 constant LISTING = 7;
  uint256 constant AMOUNT = 1000e6;

  EfficientPropAdapter adapter;
  MockPropAMMFront front;
  StandardToken out;
  address recipient = makeAddr('recipient');

  address payPool = makeAddr('pool');

  function setUp() public {
    adapter = new EfficientPropAdapter();
    front = new MockPropAMMFront();
    out = new StandardToken();
    out.mint(address(front), type(uint128).max);
    // a credit listing on an older build, which names no pool for it
    front.setCreditMode(1);
    front.setPool(payPool);
  }

  /// @dev A credit-mode fill of a standard token leaves no allowance to the front.
  function test_creditFill_standardToken_leavesNoAllowance() public {
    _creditFill(ApprovalTokenBase(address(new StandardToken())), AMOUNT);
  }

  /// @dev USDT's approve: two credit fills in a row both pass, each from a zero allowance.
  function test_creditFill_zeroFirstToken_twoFillsInARow() public {
    ApprovalTokenBase token = ApprovalTokenBase(address(new ZeroFirstToken()));
    _creditFill(token, AMOUNT);
    _creditFill(token, AMOUNT / 3);
  }

  /// @dev USDT's approve over an allowance some earlier call left standing: `forceApprove` sets it
  ///      to zero first, and the fill passes and leaves none.
  function test_creditFill_zeroFirstToken_overAStandingAllowance() public {
    ZeroFirstToken token = new ZeroFirstToken();
    vm.prank(address(adapter));
    token.approve(address(front), 5);
    _creditFill(ApprovalTokenBase(address(token)), AMOUNT);
  }

  /// @dev A token whose entries return nothing.
  function test_creditFill_noReturnToken_leavesNoAllowance() public {
    _creditFill(ApprovalTokenBase(address(new NoReturnToken())), AMOUNT);
  }

  /// @dev A 96-bit allowance: the exact approval of the largest input it holds passes.
  function test_creditFill_uint96Token_largestInput() public {
    _creditFill(ApprovalTokenBase(address(new Uint96Token())), type(uint96).max - 1);
  }

  /// @dev Each credit mode, on a front that names no pool for a credit listing: the pull, and
  ///      nothing paid to the pool.
  function test_creditListing_takesThePull_whenPayPoolOfNamesNone() public {
    for (uint8 mode = 1; mode <= 3; ++mode) {
      front.setCreditMode(mode);
      _creditFill(ApprovalTokenBase(address(new StandardToken())), AMOUNT);
    }
  }

  /// @dev Each credit mode, on a front that names its pool for every listing: the pool is paid and
  ///      the paid entry fills, as on a listing with no credit mode.
  function test_creditListing_isPaidAhead_whenPayPoolOfNamesAPool() public {
    front.setNamesEveryPool(true);
    for (uint8 mode = 1; mode <= 3; ++mode) {
      _paidFill(mode);
    }
  }

  /// @dev A listing with no credit mode the front names no pool for (one never reserved): the
  ///      pull, which a front refuses for such a listing.
  function test_noCreditNoPool_takesThePull() public {
    front.setCreditMode(0);
    front.setPool(address(0));
    _creditFill(ApprovalTokenBase(address(new StandardToken())), AMOUNT);
  }

  /// @dev A listing with no credit mode the front names a pool for pays the pool and approves
  ///      nothing, on either build's view.
  function test_paidFill_approvesNothing() public {
    for (uint256 words = 24; words <= 25; ++words) {
      front.setViewWords(words);
      _paidFill(0);
    }
  }

  function _paidFill(uint8 mode) internal {
    front.setCreditMode(mode);
    address pool = payPool;
    StandardToken token = new StandardToken();
    token.mint(address(adapter), AMOUNT);

    (uint256 amountUnused, uint256 amountOut) = adapter.executeEfficientProp(
      abi.encode(address(front), uint256(LISTING)), AMOUNT, address(token), address(out), recipient
    );

    assertEq(amountUnused, 0, 'a fill takes the whole input');
    assertEq(amountOut, AMOUNT, 'the front pays one for one');
    assertEq(token.balanceOf(pool), AMOUNT, 'the input paid to the pool the front names');
    assertEq(token.allowance(address(adapter), address(front)), 0, 'no approval on the paid entry');
    assertEq(front.entry(), 2, 'the paid entry');
  }

  /// @dev Fund the adapter with `amountIn`, fill it through the allowance entry, and check that
  ///      the front pulled the whole input, the pool was paid none and no allowance remains.
  function _creditFill(ApprovalTokenBase token, uint256 amountIn) internal {
    token.mint(address(adapter), amountIn);
    uint256 recipientBefore = out.balanceOf(recipient);
    uint256 frontBefore = token.balanceOf(address(front));

    bytes memory data = abi.encode(address(front), uint256(LISTING));
    (uint256 amountUnused, uint256 amountOut) =
      adapter.executeEfficientProp(data, amountIn, address(token), address(out), recipient);

    assertEq(amountUnused, 0, 'a fill takes the whole input');
    assertEq(amountOut, amountIn, 'the front pays one for one');
    assertEq(out.balanceOf(recipient) - recipientBefore, amountIn, 'paid to recipient');
    assertEq(token.balanceOf(address(adapter)), 0, 'the front pulled the whole input');
    assertEq(token.balanceOf(address(front)) - frontBefore, amountIn, 'into the front, by its pull');
    assertEq(token.balanceOf(payPool), 0, 'the pool paid nothing ahead of the call');
    assertEq(token.allowance(address(adapter), address(front)), 0, 'no allowance stands');
    assertEq(front.entry(), 1, 'the allowance entry');
  }
}
