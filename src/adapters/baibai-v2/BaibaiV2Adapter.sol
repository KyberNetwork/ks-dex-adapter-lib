// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';
import './IPropVaultV2.sol';

/// @notice Executes exact-input trades directly against a BaiBai v2 PropVault (no router hop).
contract BaibaiV2Adapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @notice Spends input already held by this adapter and pays output directly to recipient.
  /// @dev The enclosing Kyber route enforces its overall minimum output and deadline. The vault
  ///      validates the pair and token, enforces quote age and epoch, outflow buckets and free
  ///      balance, and pulls exactly `amountIn`, so the exact approval is fully consumed.
  ///      Kyber's Spire v1 executor uses DELEGATECALL for its adapter. With the same wiring,
  ///      PropVault sees the executor as `msg.sender`. A standalone CALL uses the adapter
  ///      address. Configure the simulator with the actual vault caller. Both pay 0 ppm
  ///      under the v2 zero default and zero waiver rows.
  /// @param data ABI encoding of (vault, base), the `vault` and `base` of the companion
  ///        `baibai-v2` simulator metadata.
  /// @param amountIn Exact input amount already held by this adapter.
  /// @param tokenIn Either the base or the vault's quote token.
  /// @param recipient Address receiving output directly from the vault.
  /// @return amountUnused Always zero; the vault consumes the entire input.
  /// @return amountOut Output paid to recipient.
  function executeBaibaiV2(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    address vault = data.decodeAddress(0);
    tokenIn.forceApprove(vault, amountIn);
    amountOut = IPropVaultV2(vault).swap(data.decodeAddress(1), tokenIn, amountIn, 1, recipient);
  }
}
