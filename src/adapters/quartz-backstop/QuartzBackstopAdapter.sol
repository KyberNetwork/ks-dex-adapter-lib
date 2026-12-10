// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';
import './IQuartzBackstopVault.sol';

/// @notice Sells a withdrawal-queue share token (strUSD, sUSDx, sENA) to its Quartz backstop vault
///         for the queue's payout asset (trUSD, USDx, ENA), exact input, one way.
contract QuartzBackstopAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @notice Spends share tokens already held by this adapter; the vault pays recipient directly.
  /// @dev The enclosing Kyber route enforces its overall minimum output and deadline.
  ///      The vault prices the sale on chain (utilization curve) and enforces its own limits;
  ///      any limit it hits reverts the call. Discovery: QuartzBackstopRegistry.vaultOf(0..2).
  /// @param data ABI encoding of (vault).
  /// @param amountIn Exact amount of the vault's SHARE token already held by this adapter.
  /// @param tokenIn The vault's SHARE token.
  /// @param recipient Address receiving the vault's asset.
  /// @return amountUnused SHARE tokens the vault handed back; zero for the deployed sources.
  /// @return amountOut Asset paid to recipient.
  function executeQuartzBackstop(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    address vault = data.decodeAddress(0);
    uint256 balanceBefore = tokenIn.balanceOf(address(this));
    tokenIn.forceApprove(vault, amountIn);
    (, amountOut) = IQuartzBackstopVault(vault).instantExit(amountIn, 1, recipient);
    amountUnused = amountIn - (balanceBefore - tokenIn.balanceOf(address(this)));
  }
}
