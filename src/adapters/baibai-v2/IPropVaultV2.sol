// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

/// @notice Taker surface of a BaiBai v2 PropVault: one maker's vault with a shared quote token
///         and any number of listed base tokens, each priced by a posted curve.
interface IPropVaultV2 {
  /// @notice Exact-input swap. Pulls `amountIn` of `tokenIn` from the caller with `transferFrom`
  ///         and pays the output to `to`.
  /// @dev Prices with the caller's surcharge (`callerSurchargePips(msg.sender, base)`) and the
  ///      transaction's priority tip. Reverts on paused/expired/stale quotes, outflow bucket or
  ///      free balance limits, and when the output is zero or below `minAmountOut`.
  /// @param base The pair's base token.
  /// @param tokenIn Either `base` or the vault's quote token.
  /// @param amountIn Exact input, in (0, 2^128).
  /// @param minAmountOut Minimum output.
  /// @param to Output recipient (not zero, not the vault).
  /// @return amountOut Output paid to `to`.
  function swap(address base, address tokenIn, uint256 amountIn, uint256 minAmountOut, address to)
    external
    returns (uint256 amountOut);

  /// @notice The output (and quote-token fee) {swap} by `taker` would give at this block and tip.
  function quote(address base, address tokenIn, uint256 amountIn, address taker)
    external
    view
    returns (uint256 amountOut, uint256 fee);

  /// @notice The quote token shared by every pair of this vault.
  function QUOTE_TOKEN() external view returns (address);

  /// @notice Extra fee in pips that {swap} charges `caller` on `base`.
  function callerSurchargePips(address caller, address base) external view returns (uint32);
}
