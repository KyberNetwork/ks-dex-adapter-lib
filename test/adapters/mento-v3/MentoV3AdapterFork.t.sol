// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'src/adapters/mento-v3/MentoV3Adapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

/// @notice Fork integration test against the deployed Mento V3 USDC/USDm FPMM on Monad.
/// @dev Mento's oracle must be fresh at the forked block for the swap to execute.
contract MentoV3AdapterForkTest is AdapterTestBase {
  MentoV3Adapter adapter;

  address constant POOL = 0x463c0d1F04bcd99A1efCF94AC2a75bc19Ea4A7E5;
  address constant USDC = 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;
  address constant USDm = 0xBC69212B8E4d445b2307C9D32dD68E2A4Df00115;

  function setUp() public {
    try vm.createSelectFork(_rpcUrl(143, 'https://rpc.monad.xyz')) {}
    catch {
      vm.skip(true, 'Monad fork needs the Monad EVM: run with FOUNDRY_NETWORK=monad');
    }
    _deployExecutor();
    adapter = new MentoV3Adapter();
  }

  function test_executeMentoV3_usdcToUsdm() public {
    _assertSwap(1_000_000, USDC, USDm); // 1 USDC (6 decimals)
  }

  function test_executeMentoV3_usdmToUsdc() public {
    _assertSwap(1 ether, USDm, USDC); // 1 USDm (18 decimals)
  }

  function _assertSwap(uint256 amountIn, address tokenIn, address tokenOut) internal {
    uint256 expected = IMentoFPMM(POOL).getAmountOut(amountIn, tokenIn);

    (uint256 amountUnused, uint256 amountOut) = _swap(
      address(adapter),
      MentoV3Adapter.executeMentoV3.selector,
      abi.encode(POOL),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );

    assertEq(amountUnused, 0);
    assertEq(amountOut, expected);
    assertGt(amountOut, 0);
    assertEq(IERC20(tokenOut).balanceOf(alice), amountOut, 'paid to the recipient');
  }
}
