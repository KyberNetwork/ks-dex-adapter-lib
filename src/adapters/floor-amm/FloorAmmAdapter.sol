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

  error WrongToken();

  /// @dev A launch token's smallest tradable unit (10^-6 of a token at 18 decimals).
  uint256 internal constant TOKEN_UNIT = 1e12;

  /// @param data ABI-encoded: (address floorAmm, uint256 launchId)
  /// @param amountIn Amount of tokenIn, already held by this contract
  /// @param tokenIn The launch's quote (buy) or the launch token (sell)
  /// @param tokenOut The other side of the launch
  /// @param recipient Receives tokenOut
  /// @return amountUnused The refunded part of a buy's input, or a sell's part below one unit, left in this contract
  /// @return amountOut tokenOut received by `recipient`
  function executeFloorAmm(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    (address amm, uint256 launchId) = _decodeData(data);
    address token = IFloorAmm(amm).launchToken(launchId);
    address quote = IFloorAmm(amm).launchQuote(launchId);

    uint256 balanceOutBefore = tokenOut.balanceOf(recipient);

    if (tokenOut == token && _same(tokenIn, quote)) {
      if (quote == address(0)) {
        // the refund comes back to this contract as msg.sender (`receive`)
        amountUnused =
        IFloorAmm(amm).buy{value: amountIn}(launchId, amountIn, 0, recipient, 0).refund;
      } else {
        tokenIn.safeTransfer(amm, amountIn);
        amountUnused =
        IFloorAmm(amm).buyFromBalance(launchId, 0, recipient, address(this), 0).refund;
      }
    } else if (tokenIn == token && _same(tokenOut, quote)) {
      amountUnused = amountIn % TOKEN_UNIT;
      uint256 whole = amountIn - amountUnused;
      if (whole != 0) {
        tokenIn.safeTransfer(amm, whole);
        IFloorAmm(amm).sellFromBalance(launchId, 0, recipient, 0);
      }
    } else {
      revert WrongToken();
    }

    amountOut = tokenOut.balanceOf(recipient) - balanceOutBefore;
  }

  /// @dev A native-quote buy's refund.
  receive() external payable {}

  /// @dev `token` names `quote`; the native coin is `address(0)` on FloorAmm.
  function _same(address token, address quote) internal pure returns (bool) {
    return quote == address(0) ? token.isNative() : token == quote;
  }

  function _decodeData(bytes calldata data) internal pure returns (address amm, uint256 launchId) {
    amm = data.decodeAddress(0);
    launchId = data.decodeUint256(1);
  }
}
