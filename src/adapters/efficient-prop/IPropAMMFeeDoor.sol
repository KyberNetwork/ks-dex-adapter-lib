// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

/// @notice Minimal surface of one listing's fee door (`PropAMMFeeDoor`): exact-input fill of that
///         listing on which the caller names `extraFeePpm` (parts per million of gross output),
///         kept by the door for its fixed claimant while the net is sent to `msg.sender`.
/// @dev Selector of `swapWithExtraFees` is `0x9e51844f` and of `swapPaidWithExtraFees`
///      `0x2fe9ed24`; topic of `ExtraFeeTaken` is
///      `0xed665031e4fcde2b3bd64646c0471a50a67d44827d133fff5bff723a473cd504`.
interface IPropAMMFeeDoor {
  event ExtraFeeTaken(
    address indexed caller,
    address indexed feeToken,
    uint256 feeBase,
    uint256 fee,
    uint256 extraFeePpm
  );

  error Expired();
  error BadNative();
  error UnsupportedPair();
  error MinAmountOut(uint256 net, uint256 min);
  error BalanceMismatch(address token);

  /// @notice Pull `amountIn` of `tokenIn` from `msg.sender`, fill this door's listing through its
  ///         front, keep `floor(grossOut * min(extraFeePpm, MAX_EXTRA_FEE_PPM) / 1_000_000)`,
  ///         check `net >= minAmountOut`, and send `net` to `msg.sender`. A fee above 50,000 ppm
  ///         (5%) is trimmed to 50,000 ppm, never reverted. A fee of 0 takes the plain path.
  function swapWithExtraFees(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256 extraFeePpm
  ) external payable returns (uint256 amountOut);

  /// @notice `swapWithExtraFees` with `amountIn` already sent to the pool the front names for this
  ///         door's listing (`payPoolOf`), which the pool's own input check proves: the door moves
  ///         no input. A refusal returns nothing, so a payer sends and calls in one frame, with no
  ///         call between, and reverts that frame with the refusal.
  function swapPaidWithExtraFees(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256 minAmountOut,
    uint256 expiry,
    uint256 extraFeePpm
  ) external returns (uint256 amountOut);

  function payPool() external view returns (address);

  function quoteGrossOut(address tokenIn, address tokenOut, uint256 amountIn)
    external
    view
    returns (uint256 grossOut);

  function feeOf(uint256 grossOut, uint256 extraFeePpm)
    external
    pure
    returns (uint256 fee, uint256 appliedFeePpm);

  function FRONT() external view returns (address);

  function LISTING() external view returns (uint24);

  function TOKEN0() external view returns (address);

  function TOKEN1() external view returns (address);

  function CLAIMANT() external view returns (address);

  function MAX_EXTRA_FEE_PPM() external view returns (uint256);
}
