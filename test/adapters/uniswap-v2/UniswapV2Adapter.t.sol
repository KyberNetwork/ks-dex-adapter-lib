// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'src/adapters/uniswap-v2/UniswapV2Adapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

contract UniswapV2AdapterTest is AdapterTestBase {
  using TokenHelper for address;

  UniswapV2Adapter adapter;

  address constant WETH_FLOKI = 0xca7c2771D248dCBe09EABE0CE57A62e18dA178c0;
  address constant WETH_USDT = 0x0d4a11d5EEaaC28EC3F61d100daF4d40471f1852;
  address[] pools = [WETH_FLOKI, WETH_USDT];

  uint256 constant BLOCK_NUMBER = 24_425_629;

  function setUp() public {
    _fork(1, 'https://mainnet.gateway.tenderly.co', BLOCK_NUMBER);
    adapter = new UniswapV2Adapter();
  }

  /// @dev FLOKI taxes transfers, so the adapter measures what the pool and recipient actually
  ///      receive; the base checks the recipient got the returned amountOut
  function test_executeUniswapV2(uint256 poolIndex, uint256 amountIn, bool zeroForOne) public {
    address pool = pools[bound(poolIndex, 0, pools.length - 1)];
    (address tokenIn, address tokenOut) = zeroForOne
      ? (IUniswapV2Pair(pool).token0(), IUniswapV2Pair(pool).token1())
      : (IUniswapV2Pair(pool).token1(), IUniswapV2Pair(pool).token0());
    amountIn = bound(amountIn, tokenIn.balanceOf(pool) / 10_000, tokenIn.balanceOf(pool) / 10);

    (uint256 amountUnused, uint256 amountOut) = _swap(
      address(adapter),
      UniswapV2Adapter.executeUniswapV2.selector,
      abi.encode(pool, 3, 1000),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );

    assertEq(amountUnused, 0);
    assertGt(amountOut, 0);
  }
}
