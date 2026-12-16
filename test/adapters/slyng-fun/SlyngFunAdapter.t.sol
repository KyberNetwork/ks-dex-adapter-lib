// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import 'src/adapters/slyng-fun/SlyngFunAdapter.sol';

/// @notice The launchpad's views and token creation, which only the tests use
interface ISlyngLaunchpadTestHooks {
  function curves(address token)
    external
    view
    returns (
      uint256 quoteReserve,
      uint256 tokenReserve,
      uint256 graduationTarget,
      uint256 virtualQuote,
      uint256 lpQuote,
      address quote,
      address creator,
      uint64 createdAt,
      bool exists,
      bool graduated
    );

  function quoteToTokens(address token, uint256 quoteIn) external view returns (uint256);
  function tokensToQuote(address token, uint256 tokensIn) external view returns (uint256);
  function TRADE_FEE_BPS() external view returns (uint256);

  function createToken(
    string calldata name,
    string calldata symbol,
    uint256 lockupSeconds,
    address quote,
    uint256 openingBuy
  ) external payable returns (address token);
}

/// @notice Stands in for KyberSwap's executor, which delegatecalls the adapter: the launchpad
///         trades with the executor, and ETH paid out on a sell lands in the executor's receive().
contract MockExecutor {
  function execute(address adapter, bytes calldata call)
    external
    returns (uint256 amountUnused, uint256 amountOut)
  {
    (bool ok, bytes memory ret) = adapter.delegatecall(call);
    if (!ok) {
      assembly ('memory-safe') {
        revert(add(ret, 32), mload(ret))
      }
    }
    (amountUnused, amountOut) = abi.decode(ret, (uint256, uint256));
  }

  receive() external payable {}
}

/// @notice Fork tests against Slyng's live launchpad on Robinhood Chain mainnet. SLYNG, the
///         launchpad's own coin, is priced in native ETH and still on its curve; an ERC-20-quoted
///         curve, priced in USDG, is opened inside the test.
contract SlyngFunAdapterTest is Test {
  using TokenHelper for address;

  SlyngFunAdapter adapter;
  MockExecutor executor;
  address coin;

  address constant LAUNCHPAD = 0xCe0ABC33eC4264377045Ae17F9B887DB33Cc95B4;
  address constant SLYNG = 0x066FFa6AAF8B54C6094d1Ed1bE818AFA5e0f290E;
  address constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
  address constant NATIVE = TokenHelper.NATIVE_ADDRESS;

  uint256 constant FORK_BLOCK_NUMBER = 139_414_000;
  uint256 constant BPS = 10_000;

  ISlyngLaunchpadTestHooks constant LP = ISlyngLaunchpadTestHooks(LAUNCHPAD);

  address recipient = makeAddr('recipient');

  function setUp() public {
    vm.createSelectFork('robinhood_mainnet', FORK_BLOCK_NUMBER);
    adapter = new SlyngFunAdapter();
    executor = new MockExecutor();

    // Create a new ERC-20-quoted coin for case erc20
    coin = _createErc20Coin();
  }

  /// @notice Buys SLYNG with native ETH as msg.value. The range runs past what the curve needs to
  ///         graduate (about 4.25 ETH at this block): the graduating buy is priced like any other
  ///         and keeps the whole input, so amountUnused stays 0.
  function test_buyWithNative(uint256 amountIn) public {
    amountIn = bound(amountIn, 0.001 ether, 10 ether);
    uint256 expected = _expectedBuy(SLYNG, amountIn);

    uint256 amountOut = _swap(true, NATIVE, SLYNG, amountIn);

    assertEq(amountOut, expected, 'quoteToTokens net of the fee');
  }

  /// @notice Sells SLYNG for native ETH, which the launchpad pays into the executor's receive()
  function test_sellWithNative(uint256 tokensIn) public {
    uint256 bought = _swap(true, NATIVE, SLYNG, 1 ether);
    tokensIn = bound(tokensIn, bought / 1000, bought);
    uint256 expected = _expectedSell(SLYNG, tokensIn);

    uint256 amountOut = _swap(false, SLYNG, NATIVE, tokensIn);

    assertEq(amountOut, expected, 'tokensToQuote net of the fee');
  }

  /// @notice Buys a USDG-quoted coin: USDG is approved and pulled with transferFrom, no msg.value
  function test_buyWithERC20(uint256 amountIn) public {
    amountIn = bound(amountIn, 1e6, 10_000e6); // 1 to 10,000 USDG, 6 decimals
    uint256 expected = _expectedBuy(coin, amountIn);

    uint256 amountOut = _swap(true, USDG, coin, amountIn);

    assertEq(amountOut, expected, 'quoteToTokens net of the fee');
  }

  /// @notice Sells a USDG-quoted coin, paid back in USDG
  function test_sellWithERC20(uint256 tokensIn) public {
    uint256 bought = _swap(true, USDG, coin, 100e6);
    tokensIn = bound(tokensIn, bought / 1000, bought);
    uint256 expected = _expectedSell(coin, tokensIn);

    uint256 amountOut = _swap(false, coin, USDG, tokensIn);

    assertEq(amountOut, expected, 'tokensToQuote net of the fee');
  }

  /// @dev Opens a USDG-quoted curve and moves past its opening window, so trades pay the plain fee
  function _createErc20Coin() internal returns (address coin) {
    vm.prank(makeAddr('creator'));
    coin = LP.createToken('Fork Coin', 'FORK', 0, USDG, 0);
    vm.warp(block.timestamp + 31);
  }

  /// @dev Tops the executor up with amountIn on top of dust of both tokens, swaps through it, and
  ///      checks its balance changes against what the adapter reports. Both legs pay msg.sender,
  ///      so the output stays in the executor and the recipient gets nothing.
  function _swap(bool isBuy, address tokenIn, address tokenOut, uint256 amountIn)
    internal
    returns (uint256 amountOut)
  {
    _fund(tokenIn, _balance(tokenIn) + amountIn + 1234);
    _fund(tokenOut, _balance(tokenOut) + 5678);
    uint256 inBefore = _balance(tokenIn);
    uint256 outBefore = _balance(tokenOut);

    bytes memory data = abi.encode(uint256(uint160(LAUNCHPAD)) | (isBuy ? 1 << 160 : 0));
    uint256 amountUnused;
    (amountUnused, amountOut) = executor.execute(
      address(adapter),
      abi.encodeCall(
        SlyngFunAdapter.executeSlyngFun, (data, amountIn, tokenIn, tokenOut, recipient)
      )
    );

    assertEq(amountUnused, 0, 'the launchpad spends every wei');
    assertEq(inBefore - _balance(tokenIn), amountIn, 'the whole input is taken');
    assertEq(_balance(tokenOut) - outBefore, amountOut, 'output held for the router');
    assertGt(amountOut, 0);
  }

  function _expectedBuy(address token, uint256 amountIn) internal view returns (uint256) {
    return LP.quoteToTokens(token, amountIn - amountIn * LP.TRADE_FEE_BPS() / BPS);
  }

  function _expectedSell(address token, uint256 tokensIn) internal view returns (uint256) {
    (uint256 quoteReserve,,,,,,,,,) = LP.curves(token);
    uint256 gross = LP.tokensToQuote(token, tokensIn);
    if (gross > quoteReserve) gross = quoteReserve;
    return gross - gross * LP.TRADE_FEE_BPS() / BPS;
  }

  function _balance(address token) internal view returns (uint256) {
    return token.balanceOf(address(executor));
  }

  function _fund(address token, uint256 balance) internal {
    if (token.isNative()) {
      vm.deal(address(executor), balance);
    } else {
      deal(token, address(executor), balance);
    }
  }
}
