// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice The part of Slyng's Launchpad an adapter needs. Every curve lives inside the one
///         contract, keyed by the token it sells; `buy` takes the quote asset and `sell` takes the
///         token, and both pay out to `msg.sender`.
interface ISlyngLaunchpad {
  /// @param amountIn Quote to spend. For a native-quoted coin it must equal `msg.value`; for an
  ///        ERC-20 quote `msg.value` must be zero and the launchpad pulls it with transferFrom.
  function buy(address token, uint256 amountIn, uint256 minTokensOut)
    external
    payable
    returns (uint256 tokensOut);

  function sell(address token, uint256 tokensIn, uint256 minQuoteOut)
    external
    returns (uint256 quoteOut);
}
