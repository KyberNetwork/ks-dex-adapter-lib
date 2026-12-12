// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import './ILiquistateBondingCurve.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @title LiquistateFunAdapter
/// @notice KyberSwap DEX adapter for coins still on their bonding curve at Liquistate, a coin
///         launchpad on Ethereum mainnet. Each coin has its own BondingCurve contract, quoted in
///         native ETH, which graduates the coin to a Uniswap v4 pool at a $50K market cap.
/// @dev `data` is abi.encode(curve, coin, minOut). A swap into `coin` is a buy, anything else a
///      sell; a pair that doesn't match the curve reverts inside the curve. A buy sends `amountIn`
///      as msg.value; a sell approves the curve for `amountIn` of the coin. Both pay this contract
///      (the executor that delegatecalls it). The curve has no minimum-output argument, so the
///      adapter measures what arrived and reverts below `minOut` (0 turns the check off). A buy
///      spends the whole input and a sell takes exactly `amountIn`, so `amountUnused` is 0.
contract LiquistateFunAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  error InsufficientAmountOut(uint256 amountOut, uint256 minOut);

  function executeLiquistateFun(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    (address curve, address coin, uint256 minOut) = _decodeData(data);

    uint256 balanceBefore = tokenOut.selfBalance();
    if (tokenOut == coin) {
      ILiquistateBondingCurve(curve).buy{value: amountIn}(address(this));
    } else {
      tokenIn.forceApprove(curve, amountIn);
      ILiquistateBondingCurve(curve).sell(amountIn, address(this));
    }
    amountOut = tokenOut.selfBalance() - balanceBefore;
    if (amountOut < minOut) revert InsufficientAmountOut(amountOut, minOut);
  }

  function _decodeData(bytes calldata data)
    internal
    pure
    returns (address curve, address coin, uint256 minOut)
  {
    curve = data.decodeAddress(0);
    coin = data.decodeAddress(1);
    minOut = data.decodeUint256(2);
  }
}
