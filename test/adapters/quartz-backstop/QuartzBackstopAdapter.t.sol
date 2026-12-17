// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'src/adapters/quartz-backstop/QuartzBackstopAdapter.sol';

interface IQuartzBackstopVaultTest is IQuartzBackstopVault {
  function deposit(uint256 assets, address receiver) external returns (uint256);
}

interface IDecimals {
  function decimals() external view returns (uint8);
}

contract QuartzBackstopAdapterTest is Test {
  using TokenHelper for address;

  /// First block after the vaults were deployed; all three are still empty here.
  uint256 constant FORK_BLOCK = 26_598_384;

  address constant STRUSD_VAULT = 0x6a5729901430A34578f546964fCE69642574B03d;
  address constant SUSDX_VAULT = 0x526873204d37cf40aCA227F9B4d57293a967a0ef;
  address constant SENA_VAULT = 0x91074C71aEb8Da8d53a70D2942B17AE8e21B7E4b;

  QuartzBackstopAdapter adapter;
  address recipient = makeAddr('recipient');

  function setUp() public {
    vm.createSelectFork('mainnet', FORK_BLOCK);
    adapter = new QuartzBackstopAdapter();

    // Seed each vault with 5M of its asset; a deposit counts for pricing after one day.
    address lp = makeAddr('lp');
    address[3] memory vaults = _vaults();
    for (uint256 i; i < vaults.length; ++i) {
      address asset = IQuartzBackstopVault(vaults[i]).asset();
      uint256 assets = 5_000_000 * 10 ** IDecimals(asset).decimals();
      deal(asset, lp, assets);
      vm.startPrank(lp);
      asset.forceApprove(vaults[i], assets);
      IQuartzBackstopVaultTest(vaults[i]).deposit(assets, lp);
      vm.stopPrank();
    }
    skip(1 days);
  }

  /// @dev The adapter's only direction: share token in, payout asset out.
  function test_executeQuartzBackstop() public {
    _execute(STRUSD_VAULT, 100_000 ether);
  }

  function testFuzz_executeQuartzBackstop(uint256 vaultIndex, uint256 amountIn) public {
    address vault = _vaults()[bound(vaultIndex, 0, 2)];
    uint256 unit = 10 ** IDecimals(IQuartzBackstopVault(vault).SHARE()).decimals();
    amountIn = bound(amountIn, 200 * unit, 500_000 * unit);
    _execute(vault, amountIn);
  }

  function _execute(address vault, uint256 amountIn) internal {
    address tokenIn = IQuartzBackstopVault(vault).SHARE();
    address tokenOut = IQuartzBackstopVault(vault).asset();
    (uint256 expected,,, bool executable) = IQuartzBackstopVault(vault).quoteInstantExit(amountIn);
    assertTrue(executable);
    deal(tokenIn, address(adapter), amountIn);

    (uint256 amountUnused, uint256 amountOut) =
      adapter.executeQuartzBackstop(abi.encode(vault), amountIn, tokenIn, tokenOut, recipient);

    assertEq(amountUnused, 0);
    assertEq(amountOut, expected);
    assertEq(tokenOut.balanceOf(recipient), amountOut);
    assertEq(tokenIn.balanceOf(address(adapter)), 0);
    assertEq(IERC20(tokenIn).allowance(address(adapter), vault), 0);
  }

  function _vaults() internal pure returns (address[3] memory) {
    return [STRUSD_VAULT, SUSDX_VAULT, SENA_VAULT];
  }
}
