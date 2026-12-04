// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import './IPropAMMFront.sol';

import 'openzeppelin-contracts/contracts/interfaces/IERC20.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @title EfficientPropAdapter
/// @notice KyberSwap DEX adapter for Efficient PropAMM listings (`efficient-prop`): exact-input
///         fills of one listing, either direction of its pair.
/// @dev Fills through the front the listing trades on. The front names the pool to pay for a
///      listing (`payPoolOf`); where it names none, the listing fills through the front's
///      allowance entry, `swapSender`, under a standing approval: the adapter approves the front for
///      the maximum once per token, and again only when the allowance falls under `amountIn`. Every entry fills the whole input or reverts and pays `recipient` directly. The
///      venue-level minimum output is 1; KyberSwap's routing layer enforces minReturn.
contract EfficientPropAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @notice Execute an exact-input fill against an Efficient PropAMM listing.
  /// @param data ABI-encoded: (address front, uint24 listing)
  /// @param amountIn Amount of tokenIn (already in this contract)
  /// @param tokenIn Input token address
  /// @param tokenOut Output token address
  /// @param recipient Recipient of the output
  /// @return amountUnused Always zero: a fill takes the whole input or reverts
  /// @return amountOut Amount of tokenOut paid to the recipient
  function executeEfficientProp(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    IPropAMMFront front = IPropAMMFront(data.decodeAddress(0));
    uint24 listing = uint24(data.decodeUint256(1));
    address pool = front.payPoolOf(listing);
    if (pool != address(0)) {
      tokenIn.safeTransfer(pool, amountIn);
      amountOut =
        front.swapExactInPaid(tokenIn, tokenOut, amountIn, 1, recipient, block.timestamp, listing);
    } else {
      if (IERC20(tokenIn).allowance(address(this), address(front)) < amountIn) {
        tokenIn.forceApprove(address(front), type(uint256).max);
      }
      amountOut =
        front.swapSender(tokenIn, tokenOut, amountIn, 1, recipient, block.timestamp, listing);
    }
  }
}
