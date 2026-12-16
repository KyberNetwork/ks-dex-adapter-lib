// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import 'src/adapters/lunya-fun/LunyaFunAdapter.sol';

/// @dev Forks the Lunya launchpad on Arc mainnet and checks every buy and sell the adapter executes
///      against the launch's own quoteBuy and quoteSell at the same state.
///
///      Arc's USDC moves through native-coin system contracts that upstream Foundry does not run, so
///      these tests need Arc Foundry: FOUNDRY_PROFILE=arc arc-forge test --match-path <this file>.
///      CI picks them out by the .Arc*.t.sol name
contract LunyaFunAdapterTest is Test {
  using TokenHelper for address;

  // Arc's USDC is the native coin behind an ERC-20 interface: its 6-decimal balance is the account's
  // 18-decimal native balance, so tests fund it with vm.deal.
  address constant USDC = 0x3600000000000000000000000000000000000000;

  // A launch still on its curve, and the token it sells
  address constant LAUNCH = 0x49E920DBc375280F147b460DD6262d3128406c75;
  address constant LAUNCH_TOKEN = 0x20F18Ffd70aED7cd13C99eA78e10c0b78b941885;

  uint256 constant FORK_BLOCK_NUMBER = 28_066_000;

  // Balances the executor already holds (dust, or earlier hops' output), which a swap must not count
  uint256 constant USDC_DUST = 1_234_567;
  uint256 constant TOKEN_DUST = 1e18;

  LunyaFunAdapter adapter;
  LunyaFunTestExecutor executor;
  address recipient = makeAddr('recipient');

  function setUp() public {
    vm.createSelectFork('arc_mainnet', FORK_BLOCK_NUMBER);
    adapter = new LunyaFunAdapter();
    executor = new LunyaFunTestExecutor();

    vm.label(LAUNCH, 'Lunya Launch');
    vm.label(LAUNCH_TOKEN, 'Lunya Launch Token');
    vm.label(USDC, 'USDC');
  }

  function testFuzz_executeLunyaFun_buy(uint256 amountIn) public {
    // from a hundredth of a USDC to fifty thousand; past about 8,400 the buy empties the curve
    amountIn = bound(amountIn, 10_000, 50_000e6);
    (uint256 tokensOut,, uint256 refund) = ILunyaLaunch(LAUNCH).quoteBuy(amountIn);

    (uint256 amountUnused, uint256 amountOut) = _swap(false, USDC, LAUNCH_TOKEN, amountIn);

    assertEq(amountOut, tokensOut);
    assertGt(amountOut, 0);
    assertEq(amountUnused, refund, 'a buy that empties the curve refunds the rest');
  }

  function test_executeLunyaFun_buyEmptiesCurve() public {
    testFuzz_executeLunyaFun_buy(50_000e6);
  }

  function testFuzz_executeLunyaFun_sell(uint256 tokensIn) public {
    tokensIn = bound(tokensIn, 1e21, 1e25);
    (uint256 quoteOut,) = ILunyaLaunch(LAUNCH).quoteSell(tokensIn);

    (uint256 amountUnused, uint256 amountOut) = _swap(true, LAUNCH_TOKEN, USDC, tokensIn);

    assertEq(amountOut, quoteOut);
    assertGt(amountOut, 0);
    assertEq(amountUnused, 0);
  }

  /// @dev Funds the executor with amountIn on top of dust of both tokens, swaps through it, and
  ///      checks every balance change against the amounts the adapter reports
  function _swap(bool isSell, address tokenIn, address tokenOut, uint256 amountIn)
    internal
    returns (uint256 amountUnused, uint256 amountOut)
  {
    _fund(USDC, USDC_DUST + (tokenIn == USDC ? amountIn : 0));
    _fund(LAUNCH_TOKEN, TOKEN_DUST + (tokenIn == LAUNCH_TOKEN ? amountIn : 0));

    uint256 executorInBefore = tokenIn.balanceOf(address(executor));
    uint256 executorOutBefore = tokenOut.balanceOf(address(executor));
    uint256 recipientOutBefore = tokenOut.balanceOf(recipient);

    bytes memory data = abi.encode(uint256(uint160(LAUNCH)) | (isSell ? 1 << 160 : 0));
    (amountUnused, amountOut) = abi.decode(
      executor.run(
        address(adapter),
        abi.encodeCall(
          LunyaFunAdapter.executeLunyaFun, (data, amountIn, tokenIn, tokenOut, recipient)
        )
      ),
      (uint256, uint256)
    );

    assertEq(executorInBefore - tokenIn.balanceOf(address(executor)), amountIn - amountUnused);
    assertEq(tokenOut.balanceOf(address(executor)), executorOutBefore);
    assertEq(tokenOut.balanceOf(recipient) - recipientOutBefore, amountOut);
  }

  function _fund(address token, uint256 amount) internal {
    if (token == USDC) {
      vm.deal(address(executor), amount * 1e12);
    } else {
      deal(token, address(executor), amount);
    }
  }
}

/// @dev Delegatecalls the adapter, as the KyberSwap executor does
contract LunyaFunTestExecutor {
  function run(address adapter, bytes calldata data) external returns (bytes memory) {
    (bool ok, bytes memory result) = adapter.delegatecall(data);
    if (!ok) {
      assembly ('memory-safe') {
        revert(add(result, 32), mload(result))
      }
    }
    return result;
  }
}
