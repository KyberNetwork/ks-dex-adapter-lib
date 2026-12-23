// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'src/adapters/firstintent-prop/FirstIntentPropAdapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

/// @notice The pair's views and its caller table, which only the tests use
interface IFirstIntentPairTestHooks {
  function getAmountOut(bool zeroForOne, uint256 amountIn) external view returns (uint256);
  function setCaller(address caller, uint16 markup) external;
  function priceSource() external view returns (address);
}

interface IFirstIntentPriceSourceTestHooks {
  function admin() external view returns (address);
}

/// @notice Fork tests against the live TSLA/USDG pair on Robinhood Chain mainnet, at a block where it
///         quotes. The pair admits its callers by address, so its admin adds the executor first.
contract FirstIntentPropAdapterTest is AdapterTestBase {
  using TokenHelper for address;

  FirstIntentPropAdapter adapter;

  IFirstIntentPairTestHooks constant PAIR =
    IFirstIntentPairTestHooks(0x745D6745C178590bB13b2A8692fBE8cCE9dE5836);
  address constant TSLA = 0x322F0929c4625eD5bAd873c95208D54E1c003b2d;
  address constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
  /// @dev Uniswap v4's PoolManager: `deal` cannot set a stock token's balance
  address constant HOLDER = 0x8366a39CC670B4001A1121B8F6A443A643e40951;

  uint256 constant FORK_BLOCK_NUMBER = 144_723_529;

  function setUp() public {
    // The chain's own public endpoint keeps no historical state, so the public one is dRPC's
    _fork(4663, 'https://robinhood.drpc.org', FORK_BLOCK_NUMBER);
    adapter = new FirstIntentPropAdapter();
    vm.prank(IFirstIntentPriceSourceTestHooks(PAIR.priceSource()).admin());
    PAIR.setCaller(address(executor), 0);
  }

  /// @notice Sells TSLA, up to all the pair bids for at this block
  function test_sell(uint256 amountIn) public {
    _trade(true, TSLA, USDG, bound(amountIn, 1e13, 0.05 ether));
  }

  /// @notice Buys TSLA, up to about all the pair offers at this block
  function test_buy(uint256 amountIn) public {
    _trade(false, USDG, TSLA, bound(amountIn, 1000, 15.5e6));
  }

  /// @notice The pair refuses, rather than fills in part, an input above what it takes
  function test_aboveTakeable() public {
    bytes memory data = abi.encode(PAIR, true);
    _fund(TSLA, 0.06 ether);
    vm.expectRevert(bytes4(keccak256('AboveTakeable()')));
    _execute(
      address(adapter),
      abi.encodeCall(
        FirstIntentPropAdapter.executeFirstIntentProp, (data, 0.06 ether, TSLA, USDG, alice)
      )
    );
  }

  function _trade(bool zeroForOne, address tokenIn, address tokenOut, uint256 amountIn) internal {
    uint256 expected = PAIR.getAmountOut(zeroForOne, amountIn);
    assertGt(expected, 0);

    (uint256 amountUnused, uint256 amountOut) = _swap(
      address(adapter),
      FirstIntentPropAdapter.executeFirstIntentProp.selector,
      abi.encode(PAIR, zeroForOne),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );

    assertEq(amountUnused, 0, 'the pair takes the whole input');
    assertEq(amountOut, expected, 'getAmountOut of the same block');
    assertEq(tokenOut.balanceOf(alice), amountOut, 'paid to the recipient');
  }

  function _fund(address token, address account, uint256 amount) internal override {
    vm.prank(HOLDER);
    token.safeTransfer(account, amount);
  }
}
