// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import 'src/adapters/bolt/BoltAdapter.sol';
import 'src/libraries/TokenHelper.sol';

contract BoltAdapterForkTest is Test {
  using TokenHelper for address;

  address constant WETH_POOL = 0x32933380e367Ad1f7Ec841E33e974bA562c84E8A;
  address constant USDC_POOL = 0x206954229CE14893D02be919Bcd340Fb8C2076B2;
  address constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
  address constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
  uint256 constant PINNED_BLOCK = 528_909_000;

  BoltAdapter adapter;
  address recipient = makeAddr('recipient');

  function setUp() public {
    string memory rpc = vm.envOr('RPC_42161', string(''));
    // Fork PRs get no CI secrets, so fall back to a public endpoint that serves archive state.
    if (bytes(rpc).length == 0) rpc = 'https://arbitrum-one.public.blastapi.io';
    vm.createSelectFork(rpc, PINNED_BLOCK);
    adapter = new BoltAdapter();
  }

  function testFuzz_buyWeth(uint256 amountIn) public {
    _checkSwap(WETH_POOL, USDC, WETH, bound(amountIn, 1e6, 100e6));
  }

  function testFuzz_buyUsdc(uint256 amountIn) public {
    _checkSwap(USDC_POOL, WETH, USDC, bound(amountIn, 0.001 ether, 0.01 ether));
  }

  function test_sequentialSwaps() public {
    _checkSwap(WETH_POOL, USDC, WETH, 25e6);
    _checkSwap(USDC_POOL, WETH, USDC, 0.01 ether);
    vm.expectRevert(BoltAdapter.UnexpectedCallback.selector);
    vm.prank(USDC_POOL);
    adapter.swapCallback(WETH, 0.01 ether, 0, '');
  }

  function _checkSwap(address pool, address tokenIn, address tokenOut, uint256 amountIn) private {
    (uint256 expectedOut,,,) = IBoltPool(pool).simulateSwap(tokenIn, amountIn, recipient);
    uint256 poolInBefore = tokenIn.balanceOf(pool);
    uint256 recipientOutBefore = tokenOut.balanceOf(recipient);
    deal(tokenIn, address(adapter), amountIn);

    (uint256 amountUnused, uint256 amountOut) =
      adapter.executeBolt(abi.encode(pool), amountIn, tokenIn, tokenOut, recipient);

    assertEq(amountUnused, 0, 'amountUnused');
    assertEq(amountOut, expectedOut, 'amountOut vs simulateSwap');
    assertEq(tokenOut.balanceOf(recipient) - recipientOutBefore, amountOut, 'recipient received');
    assertEq(tokenIn.balanceOf(pool) - poolInBefore, amountIn, 'pool received');
    assertEq(tokenIn.balanceOf(address(adapter)), 0, 'adapter kept input');
  }
}
