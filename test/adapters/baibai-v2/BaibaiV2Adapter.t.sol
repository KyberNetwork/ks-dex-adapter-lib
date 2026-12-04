// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'src/adapters/baibai-v2/BaibaiV2Adapter.sol';

interface IPropVaultTestV2 is IPropVaultV2 {
  function maxIn(address base, address tokenIn, address taker) external view returns (uint256);
}

contract BaibaiV2TestExecutor {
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

contract BaibaiV2AdapterTest is Test {
  using TokenHelper for address;

  struct Balances {
    uint256 executorIn;
    uint256 executorOut;
    uint256 recipientOut;
    uint256 vaultIn;
    uint256 vaultOut;
  }

  // Live Base mainnet BaiBai v2.2 majorsVault (WETH/USDC), actively quoting at FORK_BLOCK.
  address constant MAJORS_VAULT = 0x96386042B06da6886a0d815c56Dc52f5500c3F5c;
  address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
  address constant WETH = 0x4200000000000000000000000000000000000006;

  uint256 constant FORK_BLOCK = 64_716_853;

  BaibaiV2Adapter internal adapter;
  BaibaiV2TestExecutor internal executor;
  address internal recipient = makeAddr('recipient');

  function setUp() public {
    vm.createSelectFork('base_mainnet', FORK_BLOCK);
    adapter = new BaibaiV2Adapter();
    executor = new BaibaiV2TestExecutor();

    assertEq(IPropVaultV2(MAJORS_VAULT).QUOTE_TOKEN(), USDC);
    assertEq(IPropVaultV2(MAJORS_VAULT).callerSurchargePips(address(executor), WETH), 0);
  }

  /// @dev Exact-input swaps on live majorsVault (WETH/USDC) match vault.quote in both directions.
  function testFuzz_majorsVault_exactInputBothDirections(uint256 amountIn, bool buyBase) public {
    address tokenIn = buyBase ? USDC : WETH;
    uint256 maxAmountIn = IPropVaultTestV2(MAJORS_VAULT).maxIn(WETH, tokenIn, address(executor));
    amountIn = bound(amountIn, buyBase ? 1e4 : 1e12, maxAmountIn);
    _fundAndSwap(MAJORS_VAULT, WETH, buyBase, amountIn, recipient);
  }

  function _fundAndSwap(address vault, address base, bool buyBase, uint256 amountIn, address to)
    internal
    returns (uint256 amountOut)
  {
    address tokenIn = buyBase ? USDC : base;
    address tokenOut = buyBase ? base : USDC;

    _fundToken(tokenIn, address(executor), amountIn + 17);
    _fundToken(tokenOut, address(executor), 29);
    vm.prank(address(executor));
    tokenIn.forceApprove(vault, 3);

    (uint256 expected,) = IPropVaultV2(vault).quote(base, tokenIn, amountIn, address(executor));
    vm.assume(expected > 0);

    Balances memory before = Balances({
      executorIn: tokenIn.balanceOf(address(executor)),
      executorOut: tokenOut.balanceOf(address(executor)),
      recipientOut: tokenOut.balanceOf(to),
      vaultIn: tokenIn.balanceOf(vault),
      vaultOut: tokenOut.balanceOf(vault)
    });
    assertGt(before.executorIn, amountIn);
    assertGt(before.executorOut, 0);

    bytes memory result = executor.run(
      address(adapter),
      abi.encodeCall(
        BaibaiV2Adapter.executeBaibaiV2, (abi.encode(vault, base), amountIn, tokenIn, tokenOut, to)
      )
    );
    uint256 amountUnused;
    (amountUnused, amountOut) = abi.decode(result, (uint256, uint256));

    assertEq(amountUnused, 0);
    assertEq(amountOut, expected);
    assertEq(before.executorIn - tokenIn.balanceOf(address(executor)), amountIn);
    assertEq(tokenOut.balanceOf(to) - before.recipientOut, expected);
    assertEq(
      tokenOut.balanceOf(address(executor)),
      before.executorOut + (to == address(executor) ? expected : 0)
    );
    assertEq(tokenIn.balanceOf(vault) - before.vaultIn, amountIn);
    assertEq(before.vaultOut - tokenOut.balanceOf(vault), expected);
    assertEq(IERC20(tokenIn).allowance(address(executor), vault), 0);
  }

  function _fundToken(address token, address to, uint256 amount) internal {
    uint256 current = token.balanceOf(to);
    deal(token, to, current + amount);
  }
}
