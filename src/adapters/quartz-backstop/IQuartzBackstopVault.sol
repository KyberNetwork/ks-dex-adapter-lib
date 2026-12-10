// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice Exit surface of a Quartz backstop vault (immutable ERC-4626, Ethereum mainnet).
/// @dev Source: https://github.com/plinth-protocol/quartz-v1/blob/v1.1.0/src/QuartzBackstopVault.sol
interface IQuartzBackstopVault {
  /// @notice Token sold to the vault: the withdrawal-queue share token.
  function SHARE() external view returns (address);

  /// @notice Token paid out: the queue's payout asset.
  function asset() external view returns (address);

  /// @notice View quote; never reverts on a failing source, returns `executable = false` instead.
  function quoteInstantExit(uint256 shares)
    external
    view
    returns (uint256 payoutOut, uint256 faceValue, uint256 discountBps, bool executable);

  /// @notice Pulls exactly `shares` from the caller and pays `payoutOut` of `asset()` to `recipient`.
  function instantExit(uint256 shares, uint256 minPayoutOut, address recipient)
    external
    returns (uint256 noteId, uint256 payoutOut);
}
