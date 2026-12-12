// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice The part of a Liquistate BondingCurve an adapter needs. Every coin has its own curve
///         contract. `buy` spends all of msg.value and sends the coins to `recipient`; `sell`
///         pulls the coin with transferFrom and pays native ETH to `recipient`. Neither takes a
///         minimum output, and both revert once the curve has graduated to its Uniswap v4 pool.
interface ILiquistateBondingCurve {
  function buy(address recipient) external payable returns (uint256 tokenOut);

  function sell(uint256 tokenIn, address recipient) external returns (uint256 quoteOut);

  /// @dev Exact for the current block, including the coin's fee and the opening fee.
  function quoteBuy(uint256 quoteIn)
    external
    view
    returns (uint256 tokenOut, uint256 regularFee, uint256 openingFee, uint16 openingFeeBps);

  function virtualQuote() external view returns (uint256);
  function realQuote() external view returns (uint256);
  function tokenReserve() external view returns (uint256);
  function taxBps() external view returns (uint16);
  function graduated() external view returns (bool);
}
