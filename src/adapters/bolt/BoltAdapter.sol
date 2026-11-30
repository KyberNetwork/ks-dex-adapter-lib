// SPDX-License-Identifier: GPL-3.0-only
pragma solidity ^0.8.24;

import './IBoltPool.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

import {TransientSlot} from 'openzeppelin-contracts/contracts/utils/TransientSlot.sol';

/// @notice Swaps through a Bolt EVM Outpost liquidity pool. The pool sends the base to
/// `recipient` first, then calls `swapCallback` here, which pays the quote it is owed.
contract BoltAdapter is IBoltSwapCallback {
  using TokenHelper for address;
  using CalldataDecoder for bytes;
  using TransientSlot for *;

  error InvalidDataLength();
  error UnsupportedNativeInput();
  error SwapInProgress();
  error UnexpectedCallback();
  error MissingCallback();

  // The pool stays set until swap returns. Clearing the token consumes the payment while
  // keeping nested executions locked, including during an ERC-20 transfer hook.
  TransientSlot.AddressSlot private constant POOL_SLOT =
    TransientSlot.AddressSlot.wrap(keccak256('BoltAdapter.pool'));
  TransientSlot.AddressSlot private constant TOKEN_SLOT =
    TransientSlot.AddressSlot.wrap(keccak256('BoltAdapter.tokenIn'));
  TransientSlot.Uint256Slot private constant AMOUNT_SLOT =
    TransientSlot.Uint256Slot.wrap(keccak256('BoltAdapter.amountIn'));

  /// @dev `data` is `abi.encode(pool)`. The executor validates the output asset and enforces
  /// the route's minimum.
  function executeBolt(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    if (POOL_SLOT.tload() != address(0)) revert SwapInProgress();
    if (data.length != 32) revert InvalidDataLength();
    if (tokenIn.isNative()) revert UnsupportedNativeInput();

    address pool = data.decodeAddress(0);
    POOL_SLOT.tstore(pool);
    TOKEN_SLOT.tstore(tokenIn);
    AMOUNT_SLOT.tstore(amountIn);

    (amountOut,,,) = IBoltPool(pool).swap(tokenIn, amountIn, 0, recipient, '');

    if (TOKEN_SLOT.tload() != address(0)) revert MissingCallback();
    POOL_SLOT.tstore(address(0));
    AMOUNT_SLOT.tstore(0);
    return (0, amountOut);
  }

  function swapCallback(address quoteToken_, uint256 quoteOwed_, uint256, bytes calldata) external {
    address token = TOKEN_SLOT.tload();
    uint256 amount = AMOUNT_SLOT.tload();
    if (
      token == address(0) || msg.sender != POOL_SLOT.tload() || quoteToken_ != token
        || quoteOwed_ != amount
    ) {
      revert UnexpectedCallback();
    }
    TOKEN_SLOT.tstore(address(0));
    token.safeTransferERC20(msg.sender, amount);
  }
}
