// SPDX-License-Identifier: GPL-3.0-only
pragma solidity ^0.8.0;

/// @notice The parts of Bolt's `ILiquidityPool` the adapter uses. A pool sells one base token for
/// its listed quote tokens at an oracle price; the only trade is exact quote in, base out.
interface IBoltPool {
  /// @dev Sends `baseOut` to `recipient_`, then calls `swapCallback` on the caller, which must
  /// pay the pool `quoteIn_` before it returns.
  function swap(
    address quoteToken_,
    uint256 quoteIn_,
    uint256 minBaseOut_,
    address recipient_,
    bytes calldata data_
  ) external returns (uint256 baseOut, uint256 protocolFee, uint256 lpFee, uint256 dynamicFee);

  function simulateSwap(address quoteToken_, uint256 quoteIn_, address recipient_)
    external
    view
    returns (uint256 baseOut, uint256 protocolFee, uint256 lpFee, uint256 dynamicFee);
}

interface IBoltSwapCallback {
  function swapCallback(
    address quoteToken_,
    uint256 quoteOwed_,
    uint256 baseOut_,
    bytes calldata data_
  ) external;
}
