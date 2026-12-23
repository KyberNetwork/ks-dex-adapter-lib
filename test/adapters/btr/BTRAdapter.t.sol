// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'src/adapters/btr/BTRAdapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

/// @notice Fork tests against BTR's v2 core pool on Monad, checked against the pool's own quote.
contract BTRAdapterTest is AdapterTestBase {
  using TokenHelper for address;

  address constant POOL = 0xbbbbbbbd7060b1CED79c381eAD40d73FcB9Ae0C6;
  address constant USDC = 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;
  address constant WMON = 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;
  address constant NATIVE = TokenHelper.NATIVE_ADDRESS;

  // BTR has disabled swaps on this pool since block 127,849,183
  uint256 constant FORK_BLOCK_NUMBER = 127_379_221;

  BTRAdapter adapter;

  function setUp() public {
    try vm.createSelectFork(_rpcUrl(143, 'https://rpc.monad.xyz'), FORK_BLOCK_NUMBER) {}
    catch {
      vm.skip(true, 'Monad fork needs the Monad EVM: run with FOUNDRY_NETWORK=monad');
    }
    _deployExecutor();
    adapter = new BTRAdapter();
  }

  function test_erc20ToErc20(uint256 amountIn) public {
    _assertSwap(WMON, USDC, bound(amountIn, 1 ether, 10_000 ether));
  }

  function test_nativeToErc20(uint256 amountIn) public {
    _assertSwap(NATIVE, USDC, bound(amountIn, 1 ether, 10_000 ether));
  }

  function test_erc20ToNative(uint256 amountIn) public {
    _assertSwap(USDC, NATIVE, bound(amountIn, 0.01e6, 100e6));
  }

  /// @dev Swaps through the executor, which checks its balance changes against the amounts the
  ///      adapter reports
  function _assertSwap(address tokenIn, address tokenOut, uint256 amountIn) internal {
    uint256 expected = IBTRPool(POOL).getSwapQuote(tokenIn, tokenOut, amountIn).amountOut;

    (uint256 amountUnused, uint256 amountOut) = _swap(
      address(adapter),
      BTRAdapter.executeBTR.selector,
      abi.encode(POOL),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );

    assertGt(amountOut, 0);
    assertEq(amountOut, expected);
    assertEq(amountUnused, 0);
    assertEq(tokenOut.balanceOf(alice), amountOut, 'paid to the recipient');
  }
}
