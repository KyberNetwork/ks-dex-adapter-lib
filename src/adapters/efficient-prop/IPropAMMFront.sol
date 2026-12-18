// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

/// @notice Minimal surface of an Efficient PropAMM front: the venue every listing on a chain fills
/// through, each fill naming its listing. A named fill fills all of `amountIn` or reverts.
interface IPropAMMFront {
  /// @notice The leading fields of a listing's view (`doorView`), through its credit mode. The
  ///         front's view is static and carries more fields after these (each side's last fill,
  ///         the desk's cell, the depth words and, on the newer build, the step base); a caller
  ///         that declares this prefix decodes either build's answer and reads none of the rest.
  struct DoorViewHead {
    uint256 pairWord;
    address token0;
    address token1;
    address pool;
    uint8 baseIndex;
    uint8 quoteIndex;
    uint8 flags;
    uint32 keyEpoch;
    uint32 desk;
    uint8 wordIndex;
    uint8 scopes;
    uint32 fenceBidPpm;
    uint32 fenceAskPpm;
    uint16 tipCap;
    uint8 confMul;
    /// @dev 0 for a listing with no credit mode (and for one never reserved), 1 to 3 otherwise
    uint8 creditMode;
  }

  /// @notice `listing` read cold; zeros for a listing never reserved. Takes no lock and never
  ///         reverts.
  function doorView(uint24 listing) external view returns (DoorViewHead memory);

  /// @notice The allowance entry: pulls `amountIn` from the caller straight into the pool of
  ///         `listing` and pays `recipient`. Reverts unless the whole input fills at
  ///         `minAmountOut` or better by `deadline` (unix seconds, inclusive).
  function swapSender(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    address recipient,
    uint256 deadline,
    uint24 listing
  ) external returns (uint256 amountOut);

  /// @notice The paid entry: `swapSender` with `amountIn` already sent to `doorView(listing).pool`
  ///         earlier in the same transaction, which the pool's own input check proves. A payer
  ///         sends and calls with no call between.
  function swapExactInPaid(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    address recipient,
    uint256 deadline,
    uint24 listing
  ) external returns (uint256 amountOut);
}
