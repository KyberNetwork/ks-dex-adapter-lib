// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

interface IHyperCorePropPool {
  function swapExactIn(address tokenIn, uint256 amountIn, uint256 minOut, address recipient)
    external
    returns (uint256 amountOut);
}
