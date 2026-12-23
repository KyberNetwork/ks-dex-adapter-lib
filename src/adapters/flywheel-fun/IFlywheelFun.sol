// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice The trading functions of Flywheel's NativeTradeSettlement. All take or pay native ETH,
///         pay `msg.sender` and return the output delivered.
interface IFlywheelFunSettlement {
  /// @dev Reverts when the buy would graduate the curve and leave ETH unspent
  function buy(
    address token,
    uint256 minQuote,
    uint256 minTokens,
    uint256 deadline,
    bytes calldata route
  ) external payable returns (uint256 received);

  /// @dev Reverts when there is less than `minRefundETH` to refund
  function buyWithRefund(
    address token,
    uint256 minQuote,
    uint256 minTokens,
    uint256 deadline,
    bytes calldata route,
    uint256 minRefundETH,
    bytes calldata refundRoute
  ) external payable returns (uint256 received);

  function sell(
    address token,
    uint256 amount,
    uint256 minQuote,
    uint256 minETH,
    uint256 deadline,
    bytes calldata route
  ) external returns (uint256 received);
}
