// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

interface IFirstIntentPair {
  function swapExactIn(
    bool zeroForOne,
    uint256 amountIn,
    uint256 amountOutMin,
    address to,
    uint256 deadline
  ) external payable returns (uint256 amountOut);
}
