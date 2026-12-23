// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import './IPropAMMFeeDoor.sol';
import './IPropAMMFront.sol';

import '../../libraries/CalldataDecoder.sol';
import '../../libraries/TokenHelper.sol';

/// @title EfficientPropAdapter
/// @notice KyberSwap DEX adapter for Efficient PropAMM listings (`efficient-prop`): exact-input
///         fills of one listing, either direction of its pair, through the listing's fee door
///         when named, or directly through the front otherwise.
/// @dev Two routes, chosen from `data`. Each asks the front which pool to pay
///      (`payPoolOf(listing)`). Where it names one, the adapter sends the input there and fills
///      through the route's paid entry, the next call and in this frame, so a refusal undoes the
///      payment with it. Where it names none, the fill goes through the route's allowance entry,
///      which pulls the input. The front picks for its own build and the listing's credit mode, so
///      the adapter reads neither.
///      - **Fee door route** (`data` carries a nonzero `feeDoor`): verifies `feeDoor` holds
///        contract code (`FeeDoorNoCode`) and that its `FRONT()` and `LISTING()` match words 0
///        and 1 (`FeeDoorMismatch`), before any token moves. The paid entry is the door's
///        `swapPaidWithExtraFees` and the allowance entry its `swapWithExtraFees`, each called
///        with `(tokenIn, tokenOut, amountIn, minAmountOut, block.timestamp, extraFeePpm)`. A door
///        without the paid entry reverts the call, and the payment with it. The door enforces
///        `minAmountOut` on the net output and trims any `extraFeePpm` above 50,000 ppm (5%),
///        never reverting. Because the door pays the net to `msg.sender`, the adapter forwards
///        `amountOut` to `recipient` when `recipient != address(this)`.
///      - **Front route** (`data` is 2 words, or `feeDoor == address(0)`): the paid entry is the
///        front's `swapExactInPaid` and the allowance entry its `swapSender`. Both pay `recipient`
///        and enforce `minOut` (word 4 when 5 words are given, defaulting to 1 when omitted or 0).
///      An allowance entry is approved for exactly `amountIn`, which the front's and the fee door's
///      own pull whole, so their allowance does not outlive the call, and a paid entry is approved
///      for nothing. No standing approval: the venue is named by `data`, which this code does not
///      check, and it runs in the executor's frame, which holds tokens between calls. Every entry
///      of a genuine front or door fills the whole input or reverts.
contract EfficientPropAdapter {
  using TokenHelper for address;
  using CalldataDecoder for bytes;

  /// @notice `data` did not carry 2, 3, 4, or 5 ABI words.
  error InvalidDataLength();

  /// @notice `data` carried a listing id of 0 or above `type(uint24).max`.
  error InvalidListing();

  /// @notice `data` named a fee door address that holds no contract code (or an EIP-7702
  ///         delegation).
  error FeeDoorNoCode(address feeDoor);

  /// @notice `data` named a fee door whose `FRONT()` or `LISTING()` does not match words 0 and 1.
  error FeeDoorMismatch(address feeDoor);

  /// @notice Execute an exact-input fill against an Efficient PropAMM listing.
  /// @param data ABI-encoded:
  ///             - 2 words (64 bytes): `(address front, uint24 listing)` (front route)
  ///             - 3 words (96 bytes): `(address front, uint24 listing, address feeDoor)`
  ///             - 4 words (128 bytes):
  ///               `(address front, uint24 listing, address feeDoor, uint256 extraFeePpm)`
  ///             - 5 words (160 bytes):
  ///               `(address front, uint24 listing, address feeDoor, uint256 extraFeePpm,
  ///                 uint256 minAmountOut)`
  ///             When `feeDoor == address(0)`, routes directly to `front`.
  ///             When `minAmountOut` is omitted or 0, defaults to 1 (venue-level floor; KyberSwap's
  ///             routing layer enforces overall minReturn).
  /// @param amountIn Amount of tokenIn (already in this contract)
  /// @param tokenIn Input token address
  /// @param tokenOut Output token address
  /// @param recipient Recipient of the output
  /// @return amountUnused Always zero: a fill takes the whole input or reverts
  /// @return amountOut Amount of tokenOut paid to the recipient (net after fee on a door route)
  function executeEfficientProp(
    bytes calldata data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address recipient
  ) external payable returns (uint256 amountUnused, uint256 amountOut) {
    uint256 len = data.length;
    if (len != 64 && len != 96 && len != 128 && len != 160) revert InvalidDataLength();

    IPropAMMFront front = IPropAMMFront(data.decodeAddress(0));
    uint256 rawListing = data.decodeUint256(1);
    if (rawListing == 0 || rawListing > type(uint24).max) revert InvalidListing();
    uint24 listing = uint24(rawListing);

    uint256 minOut = len >= 160 ? data.decodeUint256(4) : 1;
    if (minOut == 0) minOut = 1;

    address feeDoor = len >= 96 ? data.decodeAddress(2) : address(0);
    if (feeDoor != address(0)) {
      if (!_hasCode(feeDoor)) revert FeeDoorNoCode(feeDoor);
      IPropAMMFeeDoor door = IPropAMMFeeDoor(feeDoor);
      if (door.FRONT() != address(front) || door.LISTING() != listing) {
        revert FeeDoorMismatch(feeDoor);
      }
      uint256 extraFeePpm = len >= 128 ? data.decodeUint256(3) : 0;

      // as on the front route: the pool the front names is paid ahead of the door's paid entry, and
      // where it names none the door pulls the input under an approval of exactly that much
      address payPool = front.payPoolOf(listing);
      if (payPool != address(0)) {
        tokenIn.safeTransfer(payPool, amountIn);
        amountOut = door.swapPaidWithExtraFees(
          tokenIn, tokenOut, amountIn, minOut, block.timestamp, extraFeePpm
        );
      } else {
        tokenIn.forceApprove(feeDoor, amountIn);
        amountOut =
          door.swapWithExtraFees(tokenIn, tokenOut, amountIn, minOut, block.timestamp, extraFeePpm);
      }
      if (recipient != address(this)) {
        tokenOut.safeTransfer(recipient, amountOut);
      }
      return (0, amountOut);
    }

    // the front names the pool where its paid entry takes the listing, and zero where the pull does
    address pool = front.payPoolOf(listing);
    if (pool != address(0)) {
      tokenIn.safeTransfer(pool, amountIn);
      amountOut = front.swapExactInPaid(
        tokenIn, tokenOut, amountIn, minOut, recipient, block.timestamp, listing
      );
    } else {
      tokenIn.forceApprove(address(front), amountIn);
      amountOut =
        front.swapSender(tokenIn, tokenOut, amountIn, minOut, recipient, block.timestamp, listing);
    }
  }

  /// @dev Non-empty contract bytecode and not a 23-byte EIP-7702 delegation (`0xef0100...`).
  function _hasCode(address a) private view returns (bool) {
    uint256 sz = a.code.length;
    if (sz == 0) return false;
    if (sz != 23) return true;
    uint256 head;
    assembly ('memory-safe') {
      mstore(0, 0)
      extcodecopy(a, 0, 0, 3)
      head := shr(232, mload(0))
    }
    return head != 0xef0100;
  }
}
