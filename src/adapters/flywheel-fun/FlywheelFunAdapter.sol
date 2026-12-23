// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import './IFlywheelFun.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @title FlywheelFunAdapter
/// @notice Buys and sells Flywheel launch tokens against native ETH through Flywheel's settlement,
///         on the bonding curve and in the Uniswap v4 pool a token graduates to. Both reject trades
///         that don't come from the settlement.
/// @dev The settlement pays `msg.sender`, the executor that delegatecalls this adapter, so the
///      output stays there and `recipient` is unused. It takes the whole input except on a buy that
///      graduates the curve: `buyWithRefund` then sends the unspent ETH back without returning the
///      amount, so `amountUnused` is measured on the ETH balance.
contract FlywheelFunAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @param data abi.encode(uint256(uint160(settlement)) | (refunds ? 1 << 160 : 0), bytes route).
  ///        `refunds` is true for a buy quoted to graduate the curve: the settlement reverts `buy`
  ///        on a partial fill and `buyWithRefund` on a full one. `route` is the settlement's path
  ///        between ETH and the token's quote asset, empty for WETH; a refund takes it back to ETH.
  function executeFlywheelFun(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    (address settlement, bool refunds, bytes calldata route) = _decodeData(data);

    // the settlement rejects zero minimums
    if (!tokenIn.isNative()) {
      tokenIn.forceApprove(settlement, type(uint256).max);
      amountOut =
        IFlywheelFunSettlement(settlement).sell(tokenIn, amountIn, 1, 1, block.timestamp, route);
    } else if (!refunds) {
      amountOut = IFlywheelFunSettlement(settlement).buy{value: amountIn}(
        tokenOut, 1, 1, block.timestamp, route
      );
    } else {
      uint256 balanceAfterPayment = address(this).balance - amountIn;
      amountOut = IFlywheelFunSettlement(settlement).buyWithRefund{value: amountIn}(
        tokenOut, 1, 1, block.timestamp, route, 1, route
      );
      amountUnused = address(this).balance - balanceAfterPayment;
    }
  }

  function _decodeData(bytes calldata data)
    internal
    pure
    returns (address settlement, bool refunds, bytes calldata route)
  {
    uint256 settlementData = data.decodeUint256(0);
    settlement = address(uint160(settlementData));
    refunds = (settlementData >> 160) != 0;
    route = data.decodeBytes(1);
  }
}
