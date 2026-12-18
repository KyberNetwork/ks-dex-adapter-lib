// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import './IFloorAmm.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @title FloorAmmAdapter
/// @notice KyberSwap DEX adapter for FloorAmm launches. A launch trades only against FloorAmm itself: buying sends the
///         launch's quote in and the launch token out; selling the reverse.
/// @dev Pay-first: the input is transferred to FloorAmm, then `buyFromBalance` / `sellFromBalance` trade exactly that
///      amount. A buy is exact-in with fill-and-refund: the part it cannot spend is refunded to this adapter and
///      reported as `amountUnused`. A sell trades whole units of 10^12; the part below one unit stays in this adapter,
///      reported as `amountUnused`. The output is paid to `recipient` directly. A native-quote launch takes the native
///      coin (`TokenHelper.NATIVE_ADDRESS` or `address(0)`) and pays it out. The quotes (`quoteBuy` / `quoteSell`) run the
///      same walk as the trades: a sell runs nothing before its walk, and the work a buy runs first never changes what
///      its walk reads.
contract FloorAmmAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @dev A launch token's smallest tradable unit (10^-6 of a token at 18 decimals).
  uint256 internal constant TOKEN_UNIT = 1e12;

  /// @param data ABI-encoded: (address floorAmm, uint256 launchId, bool isBuy)
  /// @param amountIn Amount of tokenIn, already held by this contract
  /// @param tokenIn The launch's quote (buy) or the launch token (sell)
  /// @param recipient Receives tokenOut
  /// @return amountUnused The refunded part of a buy's input, or a sell's part below one unit, left in this contract
  /// @return amountOut tokenOut received by `recipient`
  function executeFloorAmm(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    (address amm, uint256 launchId, bool isBuy) = _decodeData(data);

    if (isBuy) {
      IFloorAmm.BuyResult memory res;
      if (tokenIn.isNative()) {
        res = IFloorAmm(amm).buy{value: amountIn}(launchId, amountIn, 0, recipient, 0);
      } else {
        tokenIn.safeTransfer(amm, amountIn);
        res = IFloorAmm(amm).buyFromBalance(launchId, 0, recipient, address(this), 0);
      }
      amountUnused = res.refund;
      amountOut = res.tokensOut;
    } else {
      amountUnused = amountIn % TOKEN_UNIT;
      uint256 whole = amountIn - amountUnused;
      if (whole != 0) {
        tokenIn.safeTransfer(amm, whole);
        amountOut = IFloorAmm(amm).sellFromBalance(launchId, 0, recipient, 0);
      }
    }
  }

  function _decodeData(bytes calldata data)
    internal
    pure
    returns (address amm, uint256 launchId, bool isBuy)
  {
    amm = data.decodeAddress(0);
    launchId = data.decodeUint256(1);
    isBuy = data.decodeBool(2);
  }
}
