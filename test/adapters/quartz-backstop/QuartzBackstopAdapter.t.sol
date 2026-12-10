// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'src/adapters/quartz-backstop/QuartzBackstopAdapter.sol';

interface IBackstopVaultTest {
  function SHARE() external view returns (address);
  function asset() external view returns (address);
  function MIN_FACE() external view returns (uint256);
  function totalAssets() external view returns (uint256);
  function referenceAssets() external view returns (uint256);
  function deposit(uint256 assets, address receiver) external returns (uint256);
  function quoteInstantExit(uint256 shares)
    external
    view
    returns (uint256 payoutOut, uint256 faceValue, uint256 discountBps, bool executable);
}

interface IBackstopRegistryTest {
  function vaultOf(uint8 kind) external view returns (address);
}

interface IDecimals {
  function decimals() external view returns (uint8);
}

contract QuartzBackstopAdapterTest is Test {
  using TokenHelper for address;

  struct Balances {
    uint256 input;
    uint256 output;
    uint256 received;
  }

  /// First block after the Layer 3 deployment where all three vaults still hold no deposits.
  uint256 constant FORK_BLOCK = 26_598_384;

  address constant REGISTRY = 0x00DC5825642DAd361416FDfAc87a9c54674D5860;
  address constant STRUSD_VAULT = 0x6a5729901430A34578f546964fCE69642574B03d;
  address constant SUSDX_VAULT = 0x526873204d37cf40aCA227F9B4d57293a967a0ef;
  address constant SENA_VAULT = 0x91074C71aEb8Da8d53a70D2942B17AE8e21B7E4b;

  /// A deposit counts in full for pricing and limits after one day (deposit seasoning).
  uint256 constant SEASONING = 1 days;
  /// Liquidity seeded per vault, in whole asset tokens.
  uint256 constant SEED = 5_000_000;

  QuartzBackstopAdapter adapter;
  QuartzBackstopTestExecutor executor;
  address recipient = makeAddr('recipient');
  address lp = makeAddr('lp');

  function setUp() public {
    vm.createSelectFork('mainnet', FORK_BLOCK);
    adapter = new QuartzBackstopAdapter();
    executor = new QuartzBackstopTestExecutor();
    assertEq(IBackstopRegistryTest(REGISTRY).vaultOf(0), STRUSD_VAULT);
    assertEq(IBackstopRegistryTest(REGISTRY).vaultOf(1), SUSDX_VAULT);
    assertEq(IBackstopRegistryTest(REGISTRY).vaultOf(2), SENA_VAULT);
  }

  // ------------------------------------------------------------------ empty vaults

  /// At FORK_BLOCK the vaults hold nothing: the quote is not executable and a sale reverts
  /// without moving any funds or leaving an allowance.
  function test_EmptyVaultsQuoteNothingAndRevert() public {
    _assertEmptyReverts(STRUSD_VAULT, bytes4(keccak256('NoLiquidity()')));
    _assertEmptyReverts(SUSDX_VAULT, bytes4(keccak256('NoLiquidity()')));
    _assertEmptyReverts(SENA_VAULT, bytes4(keccak256('NoLiquidity()')));
  }

  /// A deposit that has not seasoned yet does not count, so the vault still cannot buy.
  function test_UnseasonedDepositQuotesNothing() public {
    _deposit(STRUSD_VAULT, SEED);
    assertEq(IBackstopVaultTest(STRUSD_VAULT).referenceAssets(), 0);
    _assertEmptyReverts(STRUSD_VAULT, bytes4(keccak256('NoLiquidity()')));
  }

  // ------------------------------------------------------------------ seeded vaults

  function test_StrUsdExitMatchesQuote() public {
    _seed(STRUSD_VAULT, SEED);
    _fundAndExit(STRUSD_VAULT, _units(STRUSD_VAULT, 100_000), recipient);
  }

  function test_SusdxExitMatchesQuote() public {
    _seed(SUSDX_VAULT, SEED);
    _fundAndExit(SUSDX_VAULT, _units(SUSDX_VAULT, 100_000), recipient);
  }

  function test_SenaExitMatchesQuote() public {
    _seed(SENA_VAULT, SEED);
    _fundAndExit(SENA_VAULT, _units(SENA_VAULT, 100_000), recipient);
  }

  function test_ExecutorRecipient() public {
    _seed(STRUSD_VAULT, SEED);
    _seed(SUSDX_VAULT, SEED);
    _seed(SENA_VAULT, SEED);
    _fundAndExit(STRUSD_VAULT, _units(STRUSD_VAULT, 10_000), address(executor));
    _fundAndExit(SUSDX_VAULT, _units(SUSDX_VAULT, 10_000), address(executor));
    _fundAndExit(SENA_VAULT, _units(SENA_VAULT, 10_000), address(executor));
  }

  /// Each sale raises utilization, so the second sale of the same size is quoted lower;
  /// both fills still equal the quote read just before them.
  function test_ConsecutiveExitsMatchFreshQuotes() public {
    _seed(SUSDX_VAULT, SEED);
    uint256 shares = _units(SUSDX_VAULT, 400_000);
    uint256 first = _fundAndExit(SUSDX_VAULT, shares, recipient);
    // One wei more: forge counts expected calls per argument set.
    uint256 second = _fundAndExit(SUSDX_VAULT, shares + 1, recipient);
    assertLt(second, first);
  }

  /// A sale above the single-sale limit (20 % of the vault) reverts and leaves funds and
  /// the allowance as they were.
  function test_LimitRevertRollsBack() public {
    _seed(STRUSD_VAULT, SEED);
    uint256 shares = _units(STRUSD_VAULT, 1_200_000);
    deal(IBackstopVaultTest(STRUSD_VAULT).SHARE(), address(executor), shares);
    (,,, bool executable) = IBackstopVaultTest(STRUSD_VAULT).quoteInstantExit(shares);
    assertFalse(executable);
    _assertRevertRollsBack(STRUSD_VAULT, shares, bytes4(keccak256('SingleBuyCap()')));
  }

  function testFuzz_ExactInput(uint256 amount, uint8 which, bool receiveInExecutor) public {
    address vault = [STRUSD_VAULT, SUSDX_VAULT, SENA_VAULT][bound(which, 0, 2)];
    _seed(vault, SEED);
    amount = bound(amount, _units(vault, 200), _units(vault, 500_000));
    _fundAndExit(vault, amount, receiveInExecutor ? address(executor) : recipient);
  }

  // ------------------------------------------------------------------ helpers

  function _units(address vault, uint256 whole) internal view returns (uint256) {
    return whole * 10 ** IDecimals(IBackstopVaultTest(vault).SHARE()).decimals();
  }

  function _deposit(address vault, uint256 whole) internal {
    address token = IBackstopVaultTest(vault).asset();
    uint256 assets = whole * 10 ** IDecimals(token).decimals();
    deal(token, lp, assets);
    vm.startPrank(lp);
    token.forceApprove(vault, assets);
    IBackstopVaultTest(vault).deposit(assets, lp);
    vm.stopPrank();
  }

  function _seed(address vault, uint256 whole) internal {
    _deposit(vault, whole);
    skip(SEASONING);
    assertEq(IBackstopVaultTest(vault).referenceAssets(), IBackstopVaultTest(vault).totalAssets());
  }

  function _fundAndExit(address vault, uint256 shares, address to)
    internal
    returns (uint256 amountOut)
  {
    address tokenIn = IBackstopVaultTest(vault).SHARE();
    address tokenOut = IBackstopVaultTest(vault).asset();
    deal(tokenIn, address(executor), tokenIn.balanceOf(address(executor)) + shares + 17);

    (uint256 expected, uint256 face,, bool executable) =
      IBackstopVaultTest(vault).quoteInstantExit(shares);
    assertTrue(executable);
    assertGt(expected, 0);
    assertLt(expected, face);

    Balances memory beforeBalances = Balances(
      tokenIn.balanceOf(address(executor)),
      tokenOut.balanceOf(address(executor)),
      tokenOut.balanceOf(to)
    );

    vm.expectCall(vault, abi.encodeCall(IQuartzBackstopVault.instantExit, (shares, 1, to)), 1);
    bytes memory result = executor.run(
      address(adapter),
      abi.encodeCall(
        QuartzBackstopAdapter.executeQuartzBackstop,
        (abi.encode(vault), shares, tokenIn, tokenOut, to)
      )
    );
    uint256 amountUnused;
    (amountUnused, amountOut) = abi.decode(result, (uint256, uint256));

    assertEq(amountUnused, 0);
    assertEq(amountOut, expected);
    assertEq(beforeBalances.input - tokenIn.balanceOf(address(executor)), shares);
    assertEq(tokenOut.balanceOf(to) - beforeBalances.received, amountOut);
    assertEq(
      tokenOut.balanceOf(address(executor)),
      beforeBalances.output + (to == address(executor) ? amountOut : 0)
    );
    assertEq(IERC20(tokenIn).allowance(address(executor), vault), 0);
  }

  function _assertEmptyReverts(address vault, bytes4 err) internal {
    uint256 shares = _units(vault, 1000);
    deal(IBackstopVaultTest(vault).SHARE(), address(executor), shares);
    (uint256 payoutOut,,, bool executable) = IBackstopVaultTest(vault).quoteInstantExit(shares);
    assertFalse(executable);
    assertEq(payoutOut, 0);
    _assertRevertRollsBack(vault, shares, err);
  }

  function _assertRevertRollsBack(address vault, uint256 shares, bytes4 err) internal {
    address tokenIn = IBackstopVaultTest(vault).SHARE();
    address tokenOut = IBackstopVaultTest(vault).asset();
    uint256 inputBefore = tokenIn.balanceOf(address(executor));
    uint256 receivedBefore = tokenOut.balanceOf(recipient);

    vm.expectRevert(err);
    executor.run(
      address(adapter),
      abi.encodeCall(
        QuartzBackstopAdapter.executeQuartzBackstop,
        (abi.encode(vault), shares, tokenIn, tokenOut, recipient)
      )
    );

    assertEq(tokenIn.balanceOf(address(executor)), inputBefore);
    assertEq(tokenOut.balanceOf(recipient), receivedBefore);
    assertEq(IERC20(tokenIn).allowance(address(executor), vault), 0);
  }
}

contract QuartzBackstopTestExecutor {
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
