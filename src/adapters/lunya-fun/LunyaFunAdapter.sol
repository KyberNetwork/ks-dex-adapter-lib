// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import './ILunyaLaunch.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @notice Buys and sells on a Lunya launch's bonding curve. Unlike the DEX pools there is no callback:
///         the launch pulls the input with transferFrom and sends the output to the recipient, so the
///         adapter approves it first.
///
///         A buy that takes the last of the curve's supply spends only what it needed and refunds the
///         rest. buy returns only the tokens out, so amountUnused is what the launch did not pull,
///         measured on tokenIn's balance.
contract LunyaFunAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @param data abi.encode(uint256(uint160(launch)) | (isSell ? 1 << 160 : 0)), where isSell is
  ///        true when tokenIn is the launch's token
  function executeLunyaFun(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    (address launch, bool isSell) = _decodeData(data);

    tokenIn.forceApprove(launch, amountIn);
    uint256 balanceInBefore = tokenIn.balanceOf(address(this));

    amountOut = isSell
      ? ILunyaLaunch(launch).sell(amountIn, 0, block.timestamp, recipient)
      : ILunyaLaunch(launch).buy(amountIn, 0, block.timestamp, recipient);

    amountUnused = amountIn - (balanceInBefore - tokenIn.balanceOf(address(this)));
  }

  function _decodeData(bytes calldata data) internal pure returns (address launch, bool isSell) {
    uint256 launchData = data.decodeUint256(0);
    launch = address(uint160(launchData));
    isSell = (launchData >> 160) != 0;
  }
}
