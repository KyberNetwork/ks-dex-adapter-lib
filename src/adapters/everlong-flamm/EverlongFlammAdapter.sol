// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import './IFLAMM.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

import {IERC20} from 'openzeppelin-contracts/contracts/interfaces/IERC20.sol';

/// @title EverlongFlammAdapter
/// @notice KyberSwap DEX adapter for the Everlong FLAMM pool (`everlong-flamm`) on Base:
///         exact-input fills against the pool directly, over the pair (pool asset, loan
///         asset 0).
/// @dev One pool exposes a swap venue and a leverage venue on the same book, and `kind` picks
///      the entry: `swap` takes the (tokenIn, tokenOut) pair itself, `leverUp` delivers pool
///      asset for loan asset, `leverDown` pays loan asset for pool asset. The pool pulls
///      exactly what it reports as `amountInUsed` and pays the output to `recipient`, so a
///      clipped swap and a lever-down both leave the remainder in this frame. A lever-down's
///      remainder is not spare input: the fill is sized on the whole `amountIn` and only then
///      charged, so re-quoting the venue at `amountIn - amountUnused` returns materially less.
///      The venue-level minimum output is 1; KyberSwap's routing layer enforces minReturn.
///      The pool is approved for exactly `amountIn` and pulls only what it uses, so a clipped fill
///      leaves the rest of the allowance. A pool that already holds the input past its custody
///      takes that instead: it pulls nothing and reports the whole input used, so the input stays
///      in this frame and the whole allowance is left. Whatever is left is cleared after the fill,
///      so no allowance to the pool outlives a hop, and the next approval of a token that refuses
///      a nonzero-to-nonzero approval (USDT) is one write. The input is never pushed: the pool
///      refuses a pushed input it fills short (`InputUnused`).
contract EverlongFlammAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @notice `data` named a kind other than 0, 1 or 2.
  error UnknownKind(uint256 kind);

  /// @notice Execute an exact-input fill against a FLAMM pool.
  /// @param data ABI-encoded: (address pool, uint256 kind) — 0 = swap, 1 = leverUp, 2 = leverDown
  /// @param amountIn Amount of tokenIn (already in this contract)
  /// @param tokenIn Input token address
  /// @param tokenOut Output token address
  /// @param recipient Recipient of the output
  /// @return amountUnused Input the pool reports it did not use
  /// @return amountOut Amount of tokenOut paid to the recipient
  function executeEverlongFlamm(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    address pool = data.decodeAddress(0);
    uint256 kind = data.decodeUint256(1); // 0 = swap, 1 = leverUp, 2 = leverDown
    if (kind > 2) revert UnknownKind(kind);

    tokenIn.forceApprove(pool, amountIn);

    uint256 amountInUsed;
    if (kind == 0) {
      (amountInUsed, amountOut) =
        IFLAMM(pool).swap(tokenIn, tokenOut, amountIn, 1, recipient, block.timestamp);
    } else if (kind == 1) {
      (amountInUsed, amountOut) = IFLAMM(pool).leverUp(amountIn, 1, recipient, block.timestamp);
    } else {
      (amountInUsed, amountOut) = IFLAMM(pool).leverDown(amountIn, 1, recipient, block.timestamp);
    }

    amountUnused = amountIn - amountInUsed;
    // whatever the pool left of the approval, cleared: the rest of a clipped fill, or all of it
    // where the pool pulled nothing; a token that refuses the clear keeps the swap, which the
    // approval above already let through
    if (IERC20(tokenIn).allowance(address(this), pool) != 0) tokenIn.trySafeApprove(pool, 0);
  }
}
