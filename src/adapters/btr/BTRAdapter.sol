// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';
import './IBTRPool.sol';

/// @notice Swaps any listed pair on a BTR AIMM pool. Calls the pool directly: while a leg is
///         `SWAP_GATED` the pool admits only allowlisted callers, which the BTR Router is not.
/// @dev The pool takes native tokens as msg.value and pulls ERC-20s with transferFrom. It takes
///      exactly `amountIn` and pays `recipient`, so `amountUnused` is 0.
contract BTRAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @param data abi.encode(address pool)
  function executeBTR(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    address pool = data.decodeAddress(0);

    uint256 value;
    if (tokenIn.isNative()) {
      value = amountIn;
    } else {
      tokenIn.forceApprove(pool, amountIn);
    }

    amountOut = IBTRPool(pool).swap_qe{value: value}(
      tokenIn, tokenOut, amountIn, 1, recipient, block.timestamp
    );
  }
}
