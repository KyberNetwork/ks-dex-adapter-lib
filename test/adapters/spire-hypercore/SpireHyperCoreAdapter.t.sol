// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'src/adapters/spire-hypercore/SpireHyperCoreAdapter.sol';
import 'test/helpers/HyperEVMFork.sol';

interface IHyperCorePropQuote {
  function quoteExactIn(address tokenIn, uint256 amountIn) external view returns (uint256 amountOut);
}

contract SpireHyperCoreAdapterTest is Test {
  using TokenHelper for address;

  address constant POOL = 0x14422323B36C9D4d88BaC178a75eD8e5C5aa5E50;
  address constant WHYPE = 0x5555555555555555555555555555555555555555;
  address constant USDC = 0xb88339CB7199b77E23DB6E890353E22632Ba630f;

  SpireHyperCoreAdapter adapter;
  SpireHyperCoreTestExecutor executor;
  address recipient = makeAddr('recipient');

  function setUp() public {
    vm.createSelectFork('hyperevm_mainnet');
    HyperEVMFork.enableReadPrecompiles();
    adapter = new SpireHyperCoreAdapter();
    executor = new SpireHyperCoreTestExecutor();
  }

  function testFuzz_whypeUsdc_exactInputBothDirections(
    uint256 amountIn,
    bool zeroForOne,
    bool receiveInExecutor
  ) public {
    address tokenIn = zeroForOne ? WHYPE : USDC;
    address tokenOut = zeroForOne ? USDC : WHYPE;
    amountIn = zeroForOne ? bound(amountIn, 1e15, 5e17) : bound(amountIn, 1e5, 50e6);

    uint256 expectedOut = IHyperCorePropQuote(POOL).quoteExactIn(tokenIn, amountIn);
    assertGt(expectedOut, 0);

    address target = receiveInExecutor ? address(executor) : recipient;
    deal(tokenIn, address(executor), amountIn);

    uint256 outBefore = IERC20(tokenOut).balanceOf(target);
    (uint256 amountUnused, uint256 amountOut) =
      executor.execute(address(adapter), abi.encode(POOL), amountIn, tokenIn, tokenOut, target);

    assertEq(amountUnused, 0);
    assertEq(amountOut, expectedOut);
    assertEq(IERC20(tokenIn).balanceOf(address(executor)), 0);
    assertEq(IERC20(tokenOut).balanceOf(target) - outBefore, expectedOut);
  }
}

contract SpireHyperCoreTestExecutor {
  function execute(
    address adapter,
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address recipient
  ) external returns (uint256 amountUnused, uint256 amountOut) {
    (bool ok, bytes memory ret) = adapter.delegatecall(
      abi.encodeCall(
        SpireHyperCoreAdapter.executeSpireHyperCore, (data, amountIn, tokenIn, tokenOut, recipient)
      )
    );
    require(ok, 'delegatecall failed');
    return abi.decode(ret, (uint256, uint256));
  }
}
