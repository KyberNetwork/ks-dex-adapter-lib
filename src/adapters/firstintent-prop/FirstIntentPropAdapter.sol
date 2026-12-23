// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';
import './IFirstIntentPair.sol';

/// @title FirstIntentPropAdapter
/// @notice KyberSwap DEX adapter for FirstIntent's proprietary AMM pairs on Robinhood Chain (4663).
/// @dev The pair pulls exactly `amountIn` from its caller, the executor that delegatecalls this
///      adapter, and has the output paid to `recipient`. It fills the whole input or reverts, so
///      `amountUnused` is 0. It admits its callers by address: the executor must be in its table.
contract FirstIntentPropAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @param data abi.encode(address pair, bool zeroForOne), where zeroForOne is true when tokenIn is
  ///        the pair's token0
  function executeFirstIntentProp(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    address pair = data.decodeAddress(0);
    tokenIn.forceApprove(pair, amountIn);
    amountOut = IFirstIntentPair(pair)
      .swapExactIn(data.decodeBool(1), amountIn, 1, recipient, block.timestamp);
  }
}
