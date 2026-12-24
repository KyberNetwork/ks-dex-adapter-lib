// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'src/adapters/ammalgam/AmmalgamAdapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

/// @notice The pair's lending functions, used to deplete a reserve
interface IAmmalgamLending {
  function deposit(address to) external;
  function borrow(address to, uint256 amountXAssets, uint256 amountYAssets, bytes calldata data)
    external;
}

/// @notice Fork tests against the live v1.1.1 USDC/WETH pair on Ethereum. Ammalgam has no quote
///         function, so each test checks that the pair accepts the adapter's output and rejects one
///         wei more.
contract AmmalgamAdapterTest is AdapterTestBase {
  using TokenHelper for address;

  /// @dev The pair's revert when a swap takes out too much
  error K();

  address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
  address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
  address constant PAIR = 0x728fD0A966B993fe518B00122D51e494F99aBd6a;

  uint256 constant FORK_BLOCK_NUMBER = 26_540_000;

  AmmalgamAdapter adapter;

  function setUp() public {
    _fork(1, 'https://mainnet.gateway.tenderly.co', FORK_BLOCK_NUMBER);
    adapter = new AmmalgamAdapter();
  }

  /// @dev The warp crosses the point where a swap starts to accrue lending interest
  function test_usdcToWeth(uint256 amountIn, uint256 elapsed) public {
    vm.warp(block.timestamp + bound(elapsed, 0, 3 days));
    _assertMaxSwap(true, amountIn);
  }

  function test_wethToUsdc(uint256 amountIn, uint256 elapsed) public {
    vm.warp(block.timestamp + bound(elapsed, 0, 3 days));
    _assertMaxSwap(false, amountIn);
  }

  /// @dev Swaps both ways once borrows leave the pair little USDC, where its curve gets steeper
  function test_depletedReserve(uint256 amountIn, bool xToY) public {
    _depleteUsdc();
    _assertMaxSwap(xToY, amountIn);
  }

  /// @dev Swaps through the executor, then checks the pair rejects one wei more at the same state
  function _assertMaxSwap(bool xToY, uint256 amountIn) internal {
    (address tokenIn, address tokenOut) = xToY ? (USDC, WETH) : (WETH, USDC);
    (uint256 reserveX, uint256 reserveY,) = IAmmalgamPair(PAIR).getReserves();
    uint256 reserveIn = xToY ? reserveX : reserveY;
    // up to 3 times the reserve, to reach every region of the fee curve
    amountIn = bound(amountIn, reserveIn / 10_000, reserveIn * 3);

    uint256 snapshot = vm.snapshotState();
    (uint256 amountUnused, uint256 amountOut) = _swap(
      address(adapter),
      AmmalgamAdapter.executeAmmalgam.selector,
      abi.encode(PAIR),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );
    assertGt(amountOut, 0);
    assertEq(amountUnused, 0);
    assertEq(tokenOut.balanceOf(alice), amountOut, 'paid to the recipient');
    vm.revertToState(snapshot);

    _fund(tokenIn, PAIR, amountIn);
    (uint256 amountXOut, uint256 amountYOut) =
      xToY ? (uint256(0), amountOut + 1) : (amountOut + 1, 0);
    vm.expectRevert(K.selector);
    IAmmalgamPair(PAIR).swap(amountXOut, amountYOut, alice, '');
  }

  /// @dev Borrows 70% of the USDC against WETH, then buys USDC until the pair counts as depleted:
  ///      the borrowed amount passes 95% of the reserve
  function _depleteUsdc() internal {
    (uint256 reserveUsdc,,) = IAmmalgamPair(PAIR).getReserves();
    _fund(WETH, PAIR, 10_000 ether);
    IAmmalgamLending(PAIR).deposit(address(this));
    IAmmalgamLending(PAIR).borrow(address(this), reserveUsdc * 70 / 100 - _missingUsdc(), 0, '');

    _fund(WETH, 20 ether);
    _execute(
      address(adapter),
      abi.encodeCall(
        AmmalgamAdapter.executeAmmalgam, (abi.encode(PAIR), 20 ether, WETH, USDC, address(executor))
      )
    );
    (reserveUsdc,,) = IAmmalgamPair(PAIR).getReserves();
    assertGt(_missingUsdc() * 20, reserveUsdc * 19, 'not depleted');
  }

  /// @dev USDC borrowed beyond what was deposited for lending
  function _missingUsdc() internal view returns (uint256) {
    (uint112[6] memory allAssets,) = IAmmalgamPair(PAIR).totalAssetsAndShares(false);
    (uint256 deposited, uint256 borrowed) = (allAssets[1], allAssets[4]);
    return borrowed > deposited ? borrowed - deposited : 0;
  }
}
