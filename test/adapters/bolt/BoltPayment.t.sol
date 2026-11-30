// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'openzeppelin-contracts/contracts/mocks/token/ERC20Mock.sol';

import 'src/adapters/bolt/BoltAdapter.sol';

/// @dev This fixture acts as both the caller and the pool so it can check the adapter at each
/// stage of a swap.
contract BoltPaymentTest is Test {
  uint256 constant INPUT = 100;
  address otherPool = makeAddr('other pool');
  address recipient = makeAddr('recipient');
  ERC20Mock quote;
  ERC20Mock base;
  BoltAdapter adapter;

  function setUp() public {
    quote = new ObservedQuote();
    base = new ERC20Mock();
    adapter = new BoltAdapter();
    quote.mint(address(adapter), INPUT + 1);
    base.mint(address(this), INPUT);
  }

  function test_paymentAuthorization() public {
    (uint256 unused, uint256 out) = _execute(address(quote));

    assertEq(unused, 0);
    assertEq(out, INPUT);
    assertEq(quote.balanceOf(address(adapter)), 1);
    assertEq(quote.balanceOf(address(this)), INPUT);
    assertEq(base.balanceOf(recipient), out);
  }

  function test_revert_callbackOutsideSwap() public {
    vm.expectRevert(BoltAdapter.UnexpectedCallback.selector);
    adapter.swapCallback(address(quote), INPUT, INPUT, '');
  }

  function test_revert_missingCallback() public {
    vm.mockCall(address(this), IBoltPool.swap.selector, abi.encode(INPUT, 0, 0, 0));
    vm.expectRevert(BoltAdapter.MissingCallback.selector);
    _execute(address(quote));
  }

  function test_revert_invalidDataLength() public {
    vm.expectRevert(BoltAdapter.InvalidDataLength.selector);
    adapter.executeBolt('', INPUT, address(quote), address(base), recipient);
    vm.expectRevert(BoltAdapter.InvalidDataLength.selector);
    adapter.executeBolt(new bytes(31), INPUT, address(quote), address(base), recipient);
    vm.expectRevert(BoltAdapter.InvalidDataLength.selector);
    adapter.executeBolt(
      abi.encode(address(this), 0), INPUT, address(quote), address(base), recipient
    );
  }

  function test_revert_nativeInput() public {
    vm.expectRevert(BoltAdapter.UnsupportedNativeInput.selector);
    _execute(address(0));
    vm.expectRevert(BoltAdapter.UnsupportedNativeInput.selector);
    _execute(TokenHelper.NATIVE_ADDRESS);
  }

  function _execute(address tokenIn) private returns (uint256, uint256) {
    return adapter.executeBolt(abi.encode(address(this)), INPUT, tokenIn, address(base), recipient);
  }

  function swap(address tokenIn, uint256 amountIn, uint256, address to, bytes calldata data)
    external
    returns (uint256, uint256, uint256, uint256)
  {
    vm.expectRevert(BoltAdapter.UnexpectedCallback.selector);
    vm.prank(otherPool);
    adapter.swapCallback(tokenIn, amountIn, INPUT, data);
    vm.expectRevert(BoltAdapter.UnexpectedCallback.selector);
    adapter.swapCallback(address(base), amountIn, INPUT, data);
    vm.expectRevert(BoltAdapter.UnexpectedCallback.selector);
    adapter.swapCallback(tokenIn, amountIn - 1, INPUT, data);
    vm.expectRevert(BoltAdapter.UnexpectedCallback.selector);
    adapter.swapCallback(tokenIn, amountIn + 1, INPUT, data);

    vm.expectRevert(BoltAdapter.SwapInProgress.selector);
    _execute(tokenIn);

    base.transfer(to, INPUT);
    adapter.swapCallback(tokenIn, amountIn, INPUT, data);

    assertPaymentConsumed();
    return (INPUT, 0, 0, 0);
  }

  /// @dev Called during the quote transfer and once more after the callback returns to the pool.
  function assertPaymentConsumed() public {
    vm.expectRevert(BoltAdapter.UnexpectedCallback.selector);
    adapter.swapCallback(address(quote), INPUT, INPUT, '');
    vm.expectRevert(BoltAdapter.SwapInProgress.selector);
    _execute(address(quote));
  }
}

contract ObservedQuote is ERC20Mock {
  function transfer(address to, uint256 amount) public override returns (bool) {
    BoltPaymentTest(to).assertPaymentConsumed();
    return super.transfer(to, amount);
  }
}
