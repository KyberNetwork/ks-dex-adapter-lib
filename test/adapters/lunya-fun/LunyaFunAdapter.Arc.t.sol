// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'src/adapters/lunya-fun/LunyaFunAdapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

/// @dev Forks the Lunya launchpad on Arc mainnet and checks every buy and sell the adapter executes
///      against the launch's own quoteBuy and quoteSell at the same state.
///
///      Arc's USDC moves through native-coin system contracts that upstream Foundry does not run, so
///      these tests need Arc Foundry: FOUNDRY_PROFILE=arc arc-forge test --match-path <this file>.
///      CI picks them out by the .Arc*.t.sol name
contract LunyaFunAdapterTest is AdapterTestBase {
  using TokenHelper for address;

  // Arc's USDC is the native coin behind an ERC-20 interface: its 6-decimal balance is the account's
  // 18-decimal native balance, so tests fund it with vm.deal.
  address constant USDC = 0x3600000000000000000000000000000000000000;

  // A launch still on its curve, and the token it sells
  address constant LAUNCH = 0x49E920DBc375280F147b460DD6262d3128406c75;
  address constant LAUNCH_TOKEN = 0x20F18Ffd70aED7cd13C99eA78e10c0b78b941885;

  uint256 constant FORK_BLOCK_NUMBER = 28_066_000;

  LunyaFunAdapter adapter;

  function setUp() public {
    _fork(5042, 'https://rpc.mainnet.arc.io', FORK_BLOCK_NUMBER);
    adapter = new LunyaFunAdapter();

    vm.label(LAUNCH, 'Lunya Launch');
    vm.label(LAUNCH_TOKEN, 'Lunya Launch Token');
    vm.label(USDC, 'USDC');
  }

  function testFuzz_executeLunyaFun_buy(uint256 amountIn) public {
    // from a hundredth of a USDC to fifty thousand; past about 8,400 the buy empties the curve
    amountIn = bound(amountIn, 10_000, 50_000e6);
    (uint256 tokensOut,, uint256 refund) = ILunyaLaunch(LAUNCH).quoteBuy(amountIn);

    (uint256 amountUnused, uint256 amountOut) = _trade(false, USDC, LAUNCH_TOKEN, amountIn);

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

    (uint256 amountUnused, uint256 amountOut) = _trade(true, LAUNCH_TOKEN, USDC, tokensIn);

    assertEq(amountOut, quoteOut);
    assertGt(amountOut, 0);
    assertEq(amountUnused, 0);
  }

  /// @dev Swaps through the executor, which checks every balance change against the amounts the
  ///      adapter reports
  function _trade(bool isSell, address tokenIn, address tokenOut, uint256 amountIn)
    internal
    returns (uint256 amountUnused, uint256 amountOut)
  {
    bytes memory data = abi.encode(uint256(uint160(LAUNCH)) | (isSell ? 1 << 160 : 0));
    (amountUnused, amountOut) = _swap(
      address(adapter),
      LunyaFunAdapter.executeLunyaFun.selector,
      data,
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );
    assertEq(tokenOut.balanceOf(alice), amountOut, 'paid to the recipient');
  }

  /// @dev Arc's USDC balance is the account's native balance with 12 more decimals
  function _fund(address token, address account, uint256 amount) internal override {
    if (token == USDC) {
      vm.deal(account, account.balance + amount * 1e12);
    } else {
      super._fund(token, account, amount);
    }
  }
}
