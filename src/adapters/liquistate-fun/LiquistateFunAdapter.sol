// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import './ILiquistateBondingCurve.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @title LiquistateFunAdapter
/// @notice KyberSwap DEX adapter for coins still on their bonding curve at Liquistate, a coin
///         launchpad on Ethereum mainnet. Each coin has its own BondingCurve contract, quoted in
///         native ETH, which graduates the coin to a Uniswap v4 pool at a $50K market cap.
/// @dev `data` is abi.encode(curve). A native `tokenIn` is a buy: the adapter sends `amountIn`
///      as msg.value to `buy(recipient)`. Any other `tokenIn` is a sell: the adapter approves the
///      curve for `amountIn` of the coin and calls `sell(amountIn, recipient)`. Both pay this
///      contract (the executor that delegatecalls it) and return the amount out, which is
///      `amountOut`. The minimum output is checked by the executor. A buy spends the whole input
///      and a sell takes exactly `amountIn`, so `amountUnused` is 0.
contract LiquistateFunAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  function executeLiquistateFun(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address,
    address
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    address curve = data.decodeAddress(0);

    amountUnused = 0;
    if (tokenIn.isNative()) {
      amountOut = ILiquistateBondingCurve(curve).buy{value: amountIn}(address(this));
    } else {
      tokenIn.forceApprove(curve, amountIn);
      amountOut = ILiquistateBondingCurve(curve).sell(amountIn, address(this));
    }
  }
}
