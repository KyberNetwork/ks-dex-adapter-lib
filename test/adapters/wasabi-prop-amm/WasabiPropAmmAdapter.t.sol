// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'src/adapters/wasabi-prop-amm/WasabiPropAmmAdapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

interface ITestPropPoolFactory {
  function getPropPool(address token) external view returns (address);
  function checkRole(uint64 roleId, address account) external view;
}

interface ITestPropPool {
  function getBaseToken() external view returns (address);
  function getQuoteToken() external view returns (address);
  function getPriceOracle() external view returns (address);
}

interface ITestPriceOracle {
  struct PriceData {
    uint256 price;
    uint8 precision;
    uint16 volatilityPips;
    uint256 lastUpdated;
  }

  function getUSDPrice(address token) external view returns (PriceData memory);
}

contract WasabiPropAmmAdapterTest is AdapterTestBase {
  using TokenHelper for address;
  WasabiPropAmmAdapter adapter;

  address constant FACTORY = 0x851fC799C9F1443A2c1e6B966605A80f8A1b1BF2;
  address constant BASE_WETH = 0x4200000000000000000000000000000000000006;
  address constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
  uint64 constant AUTHORIZED_SWAPPER_ROLE = 100;

  uint256 constant BLOCK_NUMBER = 42_026_331;

  address pool;

  function setUp() public {
    _fork(8453, 'https://mainnet.base.org', BLOCK_NUMBER);

    adapter = new WasabiPropAmmAdapter();
    pool = ITestPropPoolFactory(FACTORY).getPropPool(BASE_WETH);

    // Grant the swapper role to the executor, which is the pool's caller under delegatecall
    vm.mockCall(
      FACTORY,
      abi.encodeWithSelector(
        ITestPropPoolFactory.checkRole.selector, AUTHORIZED_SWAPPER_ROLE, address(executor)
      ),
      bytes('')
    );
  }

  function _warpToFreshOracle() internal {
    address oracle = ITestPropPool(pool).getPriceOracle();
    address baseToken = ITestPropPool(pool).getBaseToken();
    ITestPriceOracle.PriceData memory priceData = ITestPriceOracle(oracle).getUSDPrice(baseToken);
    vm.warp(priceData.lastUpdated + 1);
  }

  function test_executeWasabiPropAmm(uint256 amountIn, bool tokenToUSDC) public {
    vm.assume(pool != address(0));
    _warpToFreshOracle();

    address tokenIn;
    address tokenOut;
    if (tokenToUSDC) {
      tokenIn = BASE_WETH;
      tokenOut = BASE_USDC;
      amountIn = bound(amountIn, 1e15, 1e18);
    } else {
      tokenIn = BASE_USDC;
      tokenOut = BASE_WETH;
      amountIn = bound(amountIn, 1e6, 3000e6);
    }

    (uint256 amountUnused, uint256 amountOut) = _swap(
      address(adapter),
      WasabiPropAmmAdapter.executeWasabiPropAmm.selector,
      abi.encode(pool),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );

    assertEq(amountUnused, 0);
    assertGt(amountOut, 0);
    assertEq(tokenOut.balanceOf(alice), 0, 'the pool pays its caller, so the output stays');
  }
}
