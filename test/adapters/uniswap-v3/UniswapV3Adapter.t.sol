// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import './TickMath.sol';
import 'src/adapters/uniswap-v3/UniswapV3Adapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

contract UniswapV3AdapterTest is AdapterTestBase {
  using TokenHelper for address;

  UniswapV3Adapter adapter;

  address constant USDC_WETH = 0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640;
  address constant WBTC_CBBTC = 0xe8f7c89C5eFa061e340f2d2F206EC78FD8f7e124;
  address[] pools = [USDC_WETH, WBTC_CBBTC];

  uint256 constant BLOCK_NUMBER = 24_425_629;

  function setUp() public {
    _fork(1, 'https://mainnet.gateway.tenderly.co', BLOCK_NUMBER);
    adapter = new UniswapV3Adapter();
  }

  /// @dev The price limit sits 1 to 50 ticks past the current one, so large fuzzed inputs stop at
  ///      the limit and leave part of amountIn unused. The pool calls uniswapV3SwapCallback on the
  ///      executor, which forwards it to the adapter.
  function test_executeUniswapV3(
    uint256 poolIndex,
    uint256 amountIn,
    bool zeroForOne,
    uint256 sqrtPriceLimitX96
  ) public {
    address pool = pools[bound(poolIndex, 0, pools.length - 1)];
    (address tokenIn, address tokenOut) = zeroForOne
      ? (IUniswapV3Pool(pool).token0(), IUniswapV3Pool(pool).token1())
      : (IUniswapV3Pool(pool).token1(), IUniswapV3Pool(pool).token0());
    amountIn = bound(amountIn, tokenIn.balanceOf(pool) / 10_000, tokenIn.balanceOf(pool) / 10);

    (, int24 tick,,,,,) = IUniswapV3Pool(pool).slot0();
    sqrtPriceLimitX96 = zeroForOne
      ? bound(
        sqrtPriceLimitX96,
        TickMath.getSqrtRatioAtTick(tick - 50),
        TickMath.getSqrtRatioAtTick(tick - 1)
      )
      : bound(
        sqrtPriceLimitX96,
        TickMath.getSqrtRatioAtTick(tick + 1),
        TickMath.getSqrtRatioAtTick(tick + 50)
      );

    (uint256 amountUnused, uint256 amountOut) = _swap(
      address(adapter),
      UniswapV3Adapter.executeUniswapV3.selector,
      abi.encode(pool, sqrtPriceLimitX96),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );

    assertLe(amountUnused, amountIn);
    assertGt(amountOut, 0);
  }
}
