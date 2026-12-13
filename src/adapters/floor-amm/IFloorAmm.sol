// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice The part of FloorAmm the adapter calls. FloorAmm is one contract per chain; each launch (a token sold
/// against one quote) is a `launchId` on it. The native coin is the quote `address(0)`. A launch token has 18 decimals
/// and trades in whole units of 10^12 (one millionth of a token).
interface IFloorAmm {
  struct BuyResult {
    uint256 tokensOut;
    uint256 spent;
    uint256 refund;
    uint256 priceAfterX64;
    bool graduatedNow;
    bool endedNow;
    bool budgetHit;
  }

  function launchToken(uint256 launchId) external view returns (address);
  function launchQuote(uint256 launchId) external view returns (address);

  /// @notice Exact-in buy; native quote only here (`msg.value == amountIn`, the refund back to msg.sender).
  function buy(
    uint256 launchId,
    uint256 amountIn,
    uint256 minTokensOut,
    address to,
    uint256 deadline
  ) external payable returns (BuyResult memory r);

  /// @notice Pay-first buy for an ERC-20 quote: spends what was transferred in, the refund to `refundTo`.
  function buyFromBalance(
    uint256 launchId,
    uint256 minTokensOut,
    address to,
    address refundTo,
    uint256 deadline
  ) external returns (BuyResult memory r);

  /// @notice Pay-first sell: sells the whole units of launch tokens transferred in, the quote (or the native coin) to
  ///         `to`; a part below one unit (10^12) goes back to `to`.
  function sellFromBalance(uint256 launchId, uint256 minQuoteOut, address to, uint256 deadline)
    external
    returns (uint256 quoteOut);

  function quoteBuy(uint256 launchId, uint256 amountIn, address to)
    external
    view
    returns (BuyResult memory r);

  function quoteSell(uint256 launchId, uint256 tokensIn, address to)
    external
    view
    returns (uint256 quoteOut);
}
