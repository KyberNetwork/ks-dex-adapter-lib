// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import 'src/adapters/liquistate-fun/LiquistateFunAdapter.sol';

/// @notice Stands in for KyberSwap's executor, which delegatecalls the adapter: the curve trades
///         with the executor, and ETH paid out on a sell lands in the executor's receive().
contract LiquistateTestExecutor {
  function execute(address adapter, bytes calldata call)
    external
    returns (uint256 amountUnused, uint256 amountOut)
  {
    (bool ok, bytes memory ret) = adapter.delegatecall(call);
    if (!ok) {
      assembly {
        revert(add(ret, 32), mload(ret))
      }
    }
    (amountUnused, amountOut) = abi.decode(ret, (uint256, uint256));
  }

  receive() external payable {}
}

/// @notice Fork tests against POC, Liquistate's example coin, on its live Ethereum mainnet curve.
///         Only simulated fork state is used; nothing is broadcast. Set RPC_1 (or the public
///         default below), and LIQUISTATE_FORK_BLOCK to pin a block on an archive endpoint.
contract LiquistateFunAdapterTest is Test {
  using TokenHelper for address;

  LiquistateFunAdapter adapter;
  LiquistateTestExecutor executor;

  address constant CURVE = 0x89fe29295462a4A74113412EeC38F5D71Efefc6B;
  address constant POC = 0xDe24E62a995c538F35e8AFFa7081a50823B9660b;
  address constant NATIVE = TokenHelper.NATIVE_ADDRESS;
  uint256 constant BPS = 10_000;

  ILiquistateBondingCurve curve = ILiquistateBondingCurve(CURVE);
  address recipient = makeAddr('recipient');

  function setUp() public {
    string memory rpc = vm.envOr('RPC_1', string('https://ethereum-rpc.publicnode.com'));
    if (bytes(rpc).length == 0) rpc = 'https://ethereum-rpc.publicnode.com';
    uint256 forkBlock = vm.envOr('LIQUISTATE_FORK_BLOCK', uint256(0));
    if (forkBlock == 0) vm.createSelectFork(rpc);
    else vm.createSelectFork(rpc, forkBlock);
    assertFalse(curve.graduated(), 'POC is still on its curve');

    adapter = new LiquistateFunAdapter();
    executor = new LiquistateTestExecutor();
    // dust of both sides, so nothing depends on a zero starting balance
    vm.deal(address(executor), 123);
    deal(POC, address(executor), 456);
  }

  function _call(uint256 amountIn, address tokenIn, address tokenOut)
    internal
    view
    returns (bytes memory)
  {
    return abi.encodeCall(
      LiquistateFunAdapter.executeLiquistateFun,
      (abi.encode(CURVE), amountIn, tokenIn, tokenOut, recipient)
    );
  }

  function _expectedSell(uint256 tokenIn) internal view returns (uint256) {
    uint256 gross =
      (curve.virtualQuote() + curve.realQuote()) * tokenIn / (curve.tokenReserve() + tokenIn);
    return gross - gross * curve.taxBps() / BPS;
  }

  function _buy(uint256 amountIn) internal returns (uint256 amountOut, uint256 gas) {
    vm.deal(address(executor), address(executor).balance + amountIn);
    bytes memory call = _call(amountIn, NATIVE, POC);
    uint256 before = gasleft();
    uint256 amountUnused;
    (amountUnused, amountOut) = executor.execute(address(adapter), call);
    gas = before - gasleft();
    assertEq(amountUnused, 0, 'a buy spends every wei');
  }

  function _sell(uint256 tokenIn) internal returns (uint256 amountOut, uint256 gas) {
    bytes memory call = _call(tokenIn, POC, NATIVE);
    uint256 before = gasleft();
    uint256 amountUnused;
    (amountUnused, amountOut) = executor.execute(address(adapter), call);
    gas = before - gasleft();
    assertEq(amountUnused, 0);
  }

  /// @notice Buy POC with native ETH, for any size from dust up to well past graduation. Below
  ///         graduation the coins received equal the curve's own quoteBuy; a buy that graduates
  ///         the curve makes it report graduated, and the buyer gets the returned amount.
  function test_buyPocWithEth(uint256 amountIn) public {
    amountIn = bound(amountIn, 1e12, 20 ether);
    (uint256 expected,,,) = curve.quoteBuy(amountIn);
    vm.assume(expected > 0);
    uint256 ethBefore = address(executor).balance + amountIn;
    uint256 pocBefore = POC.balanceOf(address(executor));

    (uint256 amountOut, uint256 gas) = _buy(amountIn);

    uint256 received = POC.balanceOf(address(executor)) - pocBefore;
    if (curve.graduated()) {
      assertEq(received, amountOut, 'the buyer got the returned amount');
      assertGt(amountOut, 0);
    } else {
      assertEq(amountOut, expected, 'quoteBuy to the wei');
      assertEq(received, amountOut, 'coins held for the router');
    }
    assertEq(ethBefore - address(executor).balance, amountIn, 'the whole input spent');
    emit log_named_uint('ETH in (wei)', amountIn);
    emit log_named_uint('POC bought', amountOut);
    emit log_named_uint('graduated', curve.graduated() ? 1 : 0);
    emit log_named_uint('gas: buy POC with ETH', gas);
  }

  /// @notice Sell POC for native ETH, paid through the executor's receive(), for any size the
  ///         executor holds.
  function test_sellPocForEth(uint256 tokenIn) public {
    (uint256 bought,) = _buy(0.1 ether);
    tokenIn = bound(tokenIn, 1e12, bought);
    uint256 expected = _expectedSell(tokenIn);
    vm.assume(expected > 0);
    uint256 ethBefore = address(executor).balance;
    uint256 pocBefore = POC.balanceOf(address(executor));

    (uint256 amountOut, uint256 gas) = _sell(tokenIn);

    assertEq(amountOut, expected, 'closed-form sell net of the fee, to the wei');
    assertEq(address(executor).balance - ethBefore, amountOut, 'ETH held for the router');
    assertEq(pocBefore - POC.balanceOf(address(executor)), tokenIn, 'exactly amountIn taken');
    emit log_named_uint('POC sold', tokenIn);
    emit log_named_uint('ETH received (wei)', amountOut);
    emit log_named_uint('gas: sell POC for ETH', gas);
  }
}
