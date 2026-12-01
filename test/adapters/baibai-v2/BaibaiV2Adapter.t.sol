// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'src/adapters/baibai-v2/BaibaiV2Adapter.sol';

interface IPropVaultTestV2 is IPropVaultV2 {
  error QuoteExpired(uint256 age, uint256 maxAge);
  error UnknownToken();
  error InvalidRecipient();
  error ZeroOutput();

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
  address constant WETH_QUOTE_STORE = 0xAE1d9382252493e2139f3A3125e2f7F7380E10EC;
  address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
  address constant WETH = 0x4200000000000000000000000000000000000006;
  address constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;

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

  /// @dev Swaps paying back into the executor (multi-hop intermediate leg) preserve dust balances.
  function test_executorAsRecipient_bothDirections() public {
    _fundAndSwap(MAJORS_VAULT, WETH, true, 500e6, address(executor));
    _fundAndSwap(MAJORS_VAULT, WETH, false, 0.2 ether, address(executor));
  }

  /// @dev Standalone CALL path (non-delegatecall) matches quote and leaves pre-existing dust intact.
  function test_directCallPath_bothDirections() public {
    for (uint256 i; i < 2; ++i) {
      bool buyBase = i == 0;
      address tokenIn = buyBase ? USDC : WETH;
      address tokenOut = buyBase ? WETH : USDC;
      uint256 amountIn = buyBase ? 1000e6 : 0.5 ether;

      deal(tokenIn, address(adapter), amountIn + 17);
      deal(tokenOut, address(adapter), 29);
      uint256 adapterInBefore = tokenIn.balanceOf(address(adapter));
      uint256 adapterOutBefore = tokenOut.balanceOf(address(adapter));
      uint256 recipientBefore = tokenOut.balanceOf(recipient);
      uint256 vaultInBefore = tokenIn.balanceOf(MAJORS_VAULT);
      uint256 vaultOutBefore = tokenOut.balanceOf(MAJORS_VAULT);

      (uint256 expected,) =
        IPropVaultV2(MAJORS_VAULT).quote(WETH, tokenIn, amountIn, address(adapter));
      assertGt(expected, 0);

      (uint256 amountUnused, uint256 amountOut) = adapter.executeBaibaiV2(
        abi.encode(MAJORS_VAULT, WETH), amountIn, tokenIn, tokenOut, recipient
      );

      assertEq(amountUnused, 0);
      assertEq(amountOut, expected);
      assertEq(adapterInBefore - tokenIn.balanceOf(address(adapter)), amountIn);
      assertEq(tokenOut.balanceOf(address(adapter)), adapterOutBefore);
      assertEq(tokenOut.balanceOf(recipient) - recipientBefore, expected);
      assertEq(tokenIn.balanceOf(MAJORS_VAULT) - vaultInBefore, amountIn);
      assertEq(vaultOutBefore - tokenOut.balanceOf(MAJORS_VAULT), expected);
      assertEq(IERC20(tokenIn).allowance(address(adapter), MAJORS_VAULT), 0);
    }
  }

  /// @dev Consecutive swaps walk the live curve coordinate; each leg matches the updated quote.
  function test_multiLegSequence_walksLiveCurve() public {
    uint256[4] memory sizes = [uint256(2500e6), 1.5 ether, 4000e6, 2 ether];
    bool[4] memory buys = [true, false, true, false];
    for (uint256 i; i < sizes.length; ++i) {
      _fundAndSwap(MAJORS_VAULT, WETH, buys[i], sizes[i], recipient);
      vm.roll(block.number + 1);
    }
  }

  /// @dev Adapter writes zero storage slots during execution.
  function test_statelessAdapter_noStorageWrites() public {
    vm.record();
    _fundAndSwap(MAJORS_VAULT, WETH, true, 1000e6, recipient);
    _fundAndSwap(MAJORS_VAULT, WETH, false, 0.5 ether, recipient);
    (, bytes32[] memory writes) = vm.accesses(address(adapter));
    assertEq(writes.length, 0);
  }

  /// @dev Vault-side reverts propagate atomically without mutating balances or allowance.
  function test_revert_expiredQuote() public {
    uint256 amountIn = 1000e6;
    _fundToken(USDC, address(executor), amountIn + 17);
    _fundToken(WETH, address(executor), 29);
    vm.prank(address(executor));
    USDC.forceApprove(MAJORS_VAULT, 3);

    uint256 inBefore = USDC.balanceOf(address(executor));
    uint256 outBefore = WETH.balanceOf(address(executor));
    uint256 recipientBefore = WETH.balanceOf(recipient);

    vm.roll(block.number + 10_000);
    vm.expectPartialRevert(IPropVaultTestV2.QuoteExpired.selector);
    executor.run(
      address(adapter),
      abi.encodeCall(
        BaibaiV2Adapter.executeBaibaiV2,
        (abi.encode(MAJORS_VAULT, WETH), amountIn, USDC, WETH, recipient)
      )
    );

    assertEq(USDC.balanceOf(address(executor)), inBefore);
    assertEq(WETH.balanceOf(address(executor)), outBefore);
    assertEq(WETH.balanceOf(recipient), recipientBefore);
    assertEq(IERC20(USDC).allowance(address(executor), MAJORS_VAULT), 3);
  }

  function test_revert_unknownToken() public {
    _fundToken(CBBTC, address(executor), 1e6);
    vm.expectRevert(IPropVaultTestV2.UnknownToken.selector);
    executor.run(
      address(adapter),
      abi.encodeCall(
        BaibaiV2Adapter.executeBaibaiV2,
        (abi.encode(MAJORS_VAULT, WETH), 1e6, CBBTC, USDC, recipient)
      )
    );
  }

  function test_revert_vaultAsRecipient() public {
    _fundToken(WETH, address(executor), 0.1 ether);
    vm.expectRevert(IPropVaultTestV2.InvalidRecipient.selector);
    executor.run(
      address(adapter),
      abi.encodeCall(
        BaibaiV2Adapter.executeBaibaiV2,
        (abi.encode(MAJORS_VAULT, WETH), 0.1 ether, WETH, USDC, MAJORS_VAULT)
      )
    );
  }

  function test_revert_dustZeroOutput() public {
    _fundToken(WETH, address(executor), 1e8);
    vm.expectRevert(IPropVaultTestV2.ZeroOutput.selector);
    executor.run(
      address(adapter),
      abi.encodeCall(
        BaibaiV2Adapter.executeBaibaiV2,
        (abi.encode(MAJORS_VAULT, WETH), 1e8, WETH, USDC, recipient)
      )
    );
  }

  /// @dev Cold-account gas measurement for live majorsVault in both directions.
  function test_gas_coldAccounts() public {
    _measureColdGas(MAJORS_VAULT, WETH_QUOTE_STORE, WETH, true, 1000e6, 'majors buy (USDC->WETH)');
    _measureColdGas(
      MAJORS_VAULT, WETH_QUOTE_STORE, WETH, false, 0.5 ether, 'majors sell (WETH->USDC)'
    );
  }

  function _measureColdGas(
    address vault,
    address quoteStore,
    address base,
    bool buyBase,
    uint256 amountIn,
    string memory label
  ) internal {
    uint256 snap = vm.snapshotState();
    address tokenIn = buyBase ? USDC : base;
    address tokenOut = buyBase ? base : USDC;
    _fundToken(tokenIn, address(executor), amountIn + 17);
    _fundToken(tokenOut, recipient, 1);

    (uint256 expected,) = IPropVaultV2(vault).quote(base, tokenIn, amountIn, address(executor));
    assertGt(expected, 0);

    bytes memory callData = abi.encodeCall(
      BaibaiV2Adapter.executeBaibaiV2,
      (abi.encode(vault, base), amountIn, tokenIn, tokenOut, recipient)
    );
    vm.cool(vault);
    vm.cool(quoteStore);
    vm.cool(tokenIn);
    vm.cool(tokenOut);
    vm.cool(address(adapter));
    vm.cool(address(executor));
    vm.cool(recipient);

    uint256 g = gasleft();
    bytes memory result = executor.run(address(adapter), callData);
    uint256 used = g - gasleft();
    emit log_named_uint(label, used);

    (uint256 amountUnused, uint256 amountOut) = abi.decode(result, (uint256, uint256));
    assertEq(amountUnused, 0);
    assertEq(amountOut, expected);
    assertLt(used, 175_000);
    vm.revertToState(snap);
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
