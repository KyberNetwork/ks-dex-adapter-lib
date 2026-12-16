// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import './ISlyngLaunchpad.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @title SlyngFunAdapter
/// @notice KyberSwap DEX adapter for coins on their bonding curve at Slyng, the launchpad on
///         Robinhood Chain (4663). One Launchpad contract holds every curve, keyed by the coin it
///         sells; a curve is priced in ETH or in a listed ERC-20 and trades only against the
///         launchpad until it graduates to a Uniswap v4 pool.
/// @dev Both legs pay `msg.sender`, which is the executor that delegatecalls this adapter, and
///      return what was delivered. Native ETH goes in as msg.value; anything else is pulled with
///      transferFrom, so the launchpad is approved for exactly the amount in. The coin is always
///      one side of the trade: `tokenOut` on a buy, `tokenIn` on a sell; a pair that doesn't match
///      a curve reverts inside the launchpad. A buy spends the whole input, overshoot past
///      graduation included, so `amountUnused` is 0.
contract SlyngFunAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @param data abi.encode(uint256(uint160(launchpad)) | (isBuy ? 1 << 160 : 0)), where isBuy is
  ///        true when tokenOut is the launchpad's coin
  function executeSlyngFun(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    (address launchpad, bool isBuy) = _decodeData(data);

    uint256 value;
    if (tokenIn.isNative()) {
      value = amountIn;
    } else {
      tokenIn.forceApprove(launchpad, amountIn);
    }

    amountOut = isBuy
      ? ISlyngLaunchpad(launchpad).buy{value: value}(tokenOut, amountIn, 0)
      : ISlyngLaunchpad(launchpad).sell(tokenIn, amountIn, 0);
  }

  function _decodeData(bytes calldata data) internal pure returns (address launchpad, bool isBuy) {
    uint256 launchpadData = data.decodeUint256(0);
    launchpad = address(uint160(launchpadData));
    isBuy = (launchpadData >> 160) != 0;
  }
}
