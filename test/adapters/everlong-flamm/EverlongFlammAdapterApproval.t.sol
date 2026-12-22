// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import '../../helpers/ApprovalTokens.sol';
import 'src/adapters/everlong-flamm/EverlongFlammAdapter.sol';

/// @notice A FLAMM pool that fills one for one up to a cap: each entry pulls exactly what it uses
///         from its caller, as the pool does, and pays the same amount of the output. `entered`
///         names the last entry called: 1 swap, 2 lever-up, 3 lever-down.
contract MockFlammPool {
  using TokenHelper for address;

  uint256 public cap = type(uint256).max;
  uint8 public entered;
  address public asset;
  address public loan;
  /// @dev The pool already holds the input past its custody, sent to it ahead of the fill: it takes
  ///      that, pulls nothing from its caller and reports the input used, as the pool does.
  bool public holdsInput;

  constructor(address asset_, address loan_) {
    (asset, loan) = (asset_, loan_);
  }

  function setCap(uint256 c) external {
    cap = c;
  }

  function setHoldsInput(bool holds) external {
    holdsInput = holds;
  }

  function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256, address to, uint256)
    external
    returns (uint256 used, uint256 out)
  {
    entered = 1;
    (used, out) = _fill(tokenIn, tokenOut, amountIn, to);
  }

  function leverUp(uint256 amountIn, uint256, address to, uint256)
    external
    returns (uint256 used, uint256 out)
  {
    entered = 2;
    (used, out) = _fill(asset, loan, amountIn, to);
  }

  function leverDown(uint256 amountIn, uint256, address to, uint256)
    external
    returns (uint256 used, uint256 out)
  {
    entered = 3;
    (used, out) = _fill(loan, asset, amountIn, to);
  }

  function _fill(address tokenIn, address tokenOut, uint256 amountIn, address to)
    internal
    returns (uint256 used, uint256 out)
  {
    used = amountIn < cap ? amountIn : cap;
    if (!holdsInput) tokenIn.safeTransferFrom(msg.sender, address(this), used);
    out = used;
    tokenOut.safeTransfer(to, out);
  }
}

/// @notice The adapter's approvals and kinds, against a mock pool and one token of each kind an
///         approval meets: the pool is approved for exactly the input and pulls only what it
///         uses, and the adapter clears what a clipped fill leaves, so no allowance to the pool
///         outlives the hop, for a standard token, a token that refuses a nonzero-to-nonzero
///         approval and returns nothing (USDT), one that returns nothing, and one with a 96-bit
///         allowance (UNI, COMP).
contract EverlongFlammAdapterApprovalTest is Test {
  uint256 constant AMOUNT = 1000e6;
  uint256 constant CLIP = 400e6;

  EverlongFlammAdapter adapter;
  StandardToken out;
  address recipient = makeAddr('recipient');

  function setUp() public {
    adapter = new EverlongFlammAdapter();
    out = new StandardToken();
  }

  /// @dev A fill the pool takes whole leaves no allowance, as before.
  function test_wholeSwap_standardToken_leavesNoAllowance() public {
    _swap(_token(new StandardToken()), AMOUNT, type(uint256).max);
  }

  /// @dev A clipped fill of a standard token: the rest of the input stays in the frame and the
  ///      rest of the approval is cleared.
  function test_clippedSwap_standardToken_clearsAllowance() public {
    _swap(_token(new StandardToken()), AMOUNT, CLIP);
  }

  /// @dev USDT's approve: a clipped fill clears its allowance, so the next fill of the token
  ///      approves from zero in one write (before, it needed `forceApprove`'s zero-first retry).
  function test_clippedSwap_zeroFirstToken_thenWholeSwap() public {
    (MockFlammPool pool, ApprovalTokenBase token) =
      _swap(_token(new ZeroFirstToken()), AMOUNT, CLIP);
    pool.setCap(type(uint256).max);
    _swapOn(pool, token, AMOUNT);
  }

  /// @dev A token whose entries return nothing.
  function test_clippedSwap_noReturnToken_clearsAllowance() public {
    _swap(_token(new NoReturnToken()), AMOUNT, CLIP);
  }

  /// @dev A 96-bit allowance: the exact approval and the clear both pass.
  function test_clippedSwap_uint96Token_clearsAllowance() public {
    _swap(_token(new Uint96Token()), type(uint96).max - 1, CLIP);
  }

  /// @dev A token that refuses the clear keeps the swap: the clear is a try, and the allowance the
  ///      clipped fill left stands, as it did before the clear.
  function test_clippedSwap_clearRefused_keepsTheSwap() public {
    ApprovalTokenBase token = _token(new ApproveZeroRevertsToken());
    MockFlammPool pool = new MockFlammPool(address(token), address(out));
    pool.setCap(CLIP);
    out.mint(address(pool), AMOUNT);
    token.mint(address(adapter), AMOUNT);

    (uint256 amountUnused, uint256 amountOut) = adapter.executeEverlongFlamm(
      abi.encode(address(pool), uint256(0)), AMOUNT, address(token), address(out), recipient
    );

    assertEq(amountOut, CLIP, 'the clipped fill is paid');
    assertEq(amountUnused, AMOUNT - CLIP, 'the rest is unused');
    assertEq(token.allowance(address(adapter), address(pool)), AMOUNT - CLIP, 'clear refused');
  }

  /// @dev A pool that already holds the input, sent to it ahead of the fill, pulls nothing and
  ///      reports the whole input used: the input stays in the frame, and the approval that nothing
  ///      spent is cleared, for a standard token and for USDT's approve.
  function test_inputAlreadyAtThePool_clearsAllowance() public {
    _swapHeld(_token(new StandardToken()));
    _swapHeld(_token(new ZeroFirstToken()));
  }

  /// @dev A new pool of `token` that holds `AMOUNT` of it ahead of the fill, and one swap of
  ///      `AMOUNT`: paid whole, nothing pulled, and no allowance to the pool left.
  function _swapHeld(ApprovalTokenBase token) internal {
    MockFlammPool pool = new MockFlammPool(address(token), address(out));
    pool.setHoldsInput(true);
    token.mint(address(pool), AMOUNT);
    out.mint(address(pool), AMOUNT);
    token.mint(address(adapter), AMOUNT);

    (uint256 amountUnused, uint256 amountOut) = adapter.executeEverlongFlamm(
      abi.encode(address(pool), uint256(0)), AMOUNT, address(token), address(out), recipient
    );

    assertEq(amountOut, AMOUNT, 'the fill is paid whole');
    assertEq(amountUnused, 0, 'the pool reports the whole input used');
    assertEq(token.balanceOf(address(adapter)), AMOUNT, 'the pool pulled nothing');
    assertEq(token.allowance(address(adapter), address(pool)), 0, 'no allowance outlives the hop');
  }

  /// @dev A kind above 2 reverts, where it used to fall through to lever-down.
  function test_unknownKind_reverts() public {
    ApprovalTokenBase token = _token(new StandardToken());
    MockFlammPool pool = new MockFlammPool(address(token), address(out));
    token.mint(address(adapter), AMOUNT);

    vm.expectRevert(abi.encodeWithSelector(EverlongFlammAdapter.UnknownKind.selector, uint256(3)));
    adapter.executeEverlongFlamm(
      abi.encode(address(pool), uint256(3)), AMOUNT, address(token), address(out), recipient
    );
  }

  /// @dev Kinds 1 and 2 still reach the live generation's lever-up and lever-down entries.
  function test_leverKinds_reachTheirEntries() public {
    StandardToken asset = new StandardToken();
    StandardToken loan = new StandardToken();
    MockFlammPool pool = new MockFlammPool(address(asset), address(loan));
    asset.mint(address(pool), AMOUNT);
    loan.mint(address(pool), AMOUNT);

    asset.mint(address(adapter), AMOUNT);
    adapter.executeEverlongFlamm(
      abi.encode(address(pool), uint256(1)), AMOUNT, address(asset), address(loan), recipient
    );
    assertEq(pool.entered(), 2, 'kind 1 is lever-up');

    loan.mint(address(adapter), AMOUNT);
    adapter.executeEverlongFlamm(
      abi.encode(address(pool), uint256(2)), AMOUNT, address(loan), address(asset), recipient
    );
    assertEq(pool.entered(), 3, 'kind 2 is lever-down');
  }

  function _token(ApprovalTokenBase t) internal pure returns (ApprovalTokenBase) {
    return t;
  }

  /// @dev A new pool of `token` against the output, capped at `cap`, and one swap of `amountIn`.
  function _swap(ApprovalTokenBase token, uint256 amountIn, uint256 cap)
    internal
    returns (MockFlammPool pool, ApprovalTokenBase)
  {
    pool = new MockFlammPool(address(token), address(out));
    pool.setCap(cap);
    _swapOn(pool, token, amountIn);
    return (pool, token);
  }

  /// @dev Fund the adapter with `amountIn`, swap it on `pool`, and check what the pool took, what
  ///      stays in the frame and that no allowance to the pool remains.
  function _swapOn(MockFlammPool pool, ApprovalTokenBase token, uint256 amountIn) internal {
    out.mint(address(pool), amountIn);
    uint256 frameBefore = token.balanceOf(address(adapter));
    token.mint(address(adapter), amountIn);
    uint256 used = amountIn < pool.cap() ? amountIn : pool.cap();

    (uint256 amountUnused, uint256 amountOut) = adapter.executeEverlongFlamm(
      abi.encode(address(pool), uint256(0)), amountIn, address(token), address(out), recipient
    );

    assertEq(pool.entered(), 1, 'kind 0 is the swap');
    assertEq(amountOut, used, 'the pool pays what it used');
    assertEq(amountUnused, amountIn - used, 'the rest is unused');
    assertEq(token.balanceOf(address(adapter)) - frameBefore, amountUnused, 'the rest stays');
    assertEq(token.allowance(address(adapter), address(pool)), 0, 'no allowance outlives the hop');
  }
}
