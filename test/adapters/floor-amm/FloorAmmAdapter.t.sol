// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';
import 'src/adapters/floor-amm/FloorAmmAdapter.sol';

/// @dev FloorAmm's create path, for the tests only.
interface IFloorAmmLaunch {
  struct CreateParams {
    uint8 presetId;
    address quote;
    string name;
    string symbol;
    uint256 creatorBuy;
    uint256 creatorBuyMinTokens;
    bool sameAddressEverywhere;
    bytes32 creatorSalt;
    uint256 quoteUsdCentsX64;
    uint16 teamSlotRateBps;
  }

  struct QuoteEntry {
    bool listed;
    bool enabled;
    uint8 decimals;
    uint256 createFee;
    uint256 usdCentsX64;
    uint64 launches;
    uint64 updatedAt;
  }

  function createLaunch(CreateParams calldata p)
    external
    payable
    returns (uint256 launchId, address token, uint256 creatorTokens);

  function quoteEntry(address token) external view returns (QuoteEntry memory);
}

/// @dev The adapter's cases, run against any FloorAmm: the environment supplies the contract, fresh launches and funds.
abstract contract FloorAmmAdapterCases is Test {
  using TokenHelper for address;

  FloorAmmAdapter adapter;
  address recipient = makeAddr('recipient');
  address trader = makeAddr('trader');

  function _floorAmm() internal view virtual returns (address);

  /// @dev A fresh launch on `quote` (`address(0)` = the native coin).
  function _newLaunch(address quote) internal virtual returns (uint256 launchId);

  /// @dev `amount` of `quote` units for a buy (whole units at the quote's decimals).
  function _units(address quote, uint256 whole) internal view virtual returns (uint256);

  function _quotes() internal view virtual returns (address erc20Quote);

  function _fund(address token, address to, uint256 amount) internal virtual {
    if (token.isNative()) vm.deal(to, to.balance + amount);
    else deal(token, to, token.balanceOf(to) + amount);
  }

  function _data(uint256 launchId) internal view returns (bytes memory) {
    return abi.encode(_floorAmm(), launchId);
  }

  /// @dev Launch tokens bought by a separate trader and handed to the adapter (the executor's pay-first step).
  function _tokensToAdapter(uint256 launchId, address quote, uint256 pay)
    internal
    returns (address token, uint256 n)
  {
    IFloorAmm amm = IFloorAmm(_floorAmm());
    token = amm.launchToken(launchId);
    _fund(quote == address(0) ? TokenHelper.NATIVE_ADDRESS : quote, trader, pay);
    vm.startPrank(trader);
    if (quote == address(0)) {
      n = amm.buy{value: pay}(launchId, pay, 0, trader, 0).tokensOut;
    } else {
      quote.forceApprove(address(amm), pay);
      n = amm.buy(launchId, pay, 0, trader, 0).tokensOut;
    }
    token.safeTransfer(address(adapter), n);
    vm.stopPrank();
  }

  function _buy(uint256 launchId, address tokenIn, address quote, uint256 amountIn) internal {
    IFloorAmm amm = IFloorAmm(_floorAmm());
    address token = amm.launchToken(launchId);
    IFloorAmm.BuyResult memory q = amm.quoteBuy(launchId, amountIn, recipient);
    assertGt(q.tokensOut, 0);
    _fund(tokenIn, address(adapter), amountIn);
    uint256 before = token.balanceOf(recipient);
    (uint256 unused, uint256 out) =
      adapter.executeFloorAmm(_data(launchId), amountIn, tokenIn, token, recipient);
    assertEq(out, q.tokensOut, 'tokens out = quoteBuy');
    assertEq(unused, q.refund, 'unused = the refund');
    assertEq(unused + q.spent, amountIn);
    assertEq(token.balanceOf(recipient) - before, out);
    assertEq(token.balanceOf(address(adapter)), 0);
    // only the refund stays here
    assertEq(
      (quote == address(0) ? TokenHelper.NATIVE_ADDRESS : tokenIn).balanceOf(address(adapter)),
      unused
    );
    assertEq(amm.launchQuote(launchId), quote);
  }

  function _sell(uint256 launchId, address tokenOut, address quote, uint256 pay) internal {
    IFloorAmm amm = IFloorAmm(_floorAmm());
    (address token, uint256 n) = _tokensToAdapter(launchId, quote, pay);
    uint256 expected = amm.quoteSell(launchId, n, recipient);
    assertGt(expected, 0);
    uint256 before = tokenOut.balanceOf(recipient);
    (uint256 unused, uint256 out) =
      adapter.executeFloorAmm(_data(launchId), n, token, tokenOut, recipient);
    assertEq(unused, 0);
    assertEq(out, expected, 'quote out = quoteSell');
    assertEq(tokenOut.balanceOf(recipient) - before, out);
    assertEq(token.balanceOf(address(adapter)), 0);
    assertEq(tokenOut.balanceOf(address(adapter)), 0);
  }

  function test_buyWithErc20Quote(uint256 whole) public {
    address q = _quotes();
    uint256 id = _newLaunch(q);
    _buy(id, q, q, bound(whole, 1, 50_000) * _units(q, 1));
  }

  function test_sellForErc20Quote(uint256 whole) public {
    address q = _quotes();
    uint256 id = _newLaunch(q);
    _sell(id, q, q, bound(whole, 1, 50_000) * _units(q, 1));
  }

  function test_buyWithNative(uint256 milli, bool zeroAddress) public {
    uint256 id = _newLaunch(address(0));
    address tokenIn = zeroAddress ? address(0) : TokenHelper.NATIVE_ADDRESS;
    _buy(id, tokenIn, address(0), bound(milli, 1, 20_000) * 1e15);
  }

  function test_sellForNative(uint256 milli) public {
    uint256 id = _newLaunch(address(0));
    _sell(id, TokenHelper.NATIVE_ADDRESS, address(0), bound(milli, 1, 20_000) * 1e15);
  }

  /// @dev A large buy: whatever FloorAmm refunds is reported unused, exactly as `quoteBuy` says.
  function test_largeBuyReportsTheRefundUnused() public {
    address q = _quotes();
    uint256 id = _newLaunch(q);
    _buy(id, q, q, 1_000_000 * _units(q, 1));
  }

  /// @dev A sell trades whole units of 10^12: the part below one unit stays here, reported unused.
  function test_sellBelowOneUnitStaysUnused(uint256 dust) public {
    address q = _quotes();
    uint256 id = _newLaunch(q);
    dust = bound(dust, 1, 1e12 - 1);
    // the trader buys, then hands the adapter all but (one unit - dust): whole units plus `dust`
    (address token, uint256 n) = _tokensToAdapter(id, q, 100 * _units(q, 1));
    vm.prank(address(adapter));
    token.safeTransfer(trader, 1e12 - dust);
    n -= 1e12;
    uint256 expected = IFloorAmm(_floorAmm()).quoteSell(id, n, recipient);
    (uint256 unused, uint256 out) =
      adapter.executeFloorAmm(_data(id), n + dust, token, q, recipient);
    assertEq(unused, dust, 'the part below one unit');
    assertEq(out, expected, 'the whole units = quoteSell');
    assertEq(token.balanceOf(address(adapter)), dust);
  }

  /// @dev Less than one unit sells nothing and spends nothing.
  function test_sellOfLessThanOneUnitIsAllUnused() public {
    address q = _quotes();
    uint256 id = _newLaunch(q);
    address token = IFloorAmm(_floorAmm()).launchToken(id);
    (uint256 unused, uint256 out) =
      adapter.executeFloorAmm(_data(id), 1e12 - 1, token, q, recipient);
    assertEq(unused, 1e12 - 1);
    assertEq(out, 0);
  }

  function test_buyThenSellBack() public {
    address q = _quotes();
    uint256 id = _newLaunch(q);
    address token = IFloorAmm(_floorAmm()).launchToken(id);
    uint256 amountIn = 1000 * _units(q, 1);
    _fund(q, address(adapter), amountIn);
    (, uint256 tokens) = adapter.executeFloorAmm(_data(id), amountIn, q, token, address(adapter));
    (, uint256 back) = adapter.executeFloorAmm(_data(id), tokens, token, q, recipient);
    assertGt(back, 0);
    assertLt(back, amountIn, 'a round trip pays the fees');
  }

  function test_revertsOnAPairNotTheLaunchs() public {
    address q = _quotes();
    uint256 id = _newLaunch(q);
    address token = IFloorAmm(_floorAmm()).launchToken(id);
    _fund(q, address(adapter), 1e6);
    vm.expectRevert(FloorAmmAdapter.WrongToken.selector);
    adapter.executeFloorAmm(_data(id), 1e6, q, TokenHelper.NATIVE_ADDRESS, recipient);
    vm.expectRevert(FloorAmmAdapter.WrongToken.selector);
    adapter.executeFloorAmm(_data(id), 1e6, TokenHelper.NATIVE_ADDRESS, token, recipient);
  }
}

/// @dev The cases on a fork of a chain where FloorAmm is deployed: each test creates its own launches there.
contract FloorAmmAdapterForkTest is FloorAmmAdapterCases {
  using TokenHelper for address;

  // FloorAmm's address (the same on every chain), a listed USDC, a preset, its Team Slot rate (the preset's maximum)
  // and a fork block after the deployment
  address constant FLOOR_AMM = 0xF10000bd05c2C01793C6d55F027346469683d225;
  address constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
  uint8 constant PRESET_ID = 6;
  uint16 constant TEAM_SLOT_BPS = 0;
  uint256 constant FORK_BLOCK = 66_156_623;
  uint256 salt;

  function setUp() public {
    if (FLOOR_AMM == address(0) || bytes(vm.envOr('RPC_8453', string(''))).length == 0) {
      vm.skip(true);
      return;
    }
    vm.createSelectFork('base_mainnet', FORK_BLOCK);
    adapter = new FloorAmmAdapter();
  }

  function _floorAmm() internal pure override returns (address) {
    return FLOOR_AMM;
  }

  function _quotes() internal pure override returns (address) {
    return BASE_USDC;
  }

  function _units(address quote, uint256 whole) internal view override returns (uint256) {
    return whole * 10 ** IFloorAmmLaunch(FLOOR_AMM).quoteEntry(quote).decimals;
  }

  function _newLaunch(address quote) internal override returns (uint256 launchId) {
    uint256 fee = IFloorAmmLaunch(FLOOR_AMM).quoteEntry(quote).createFee;
    address creator = makeAddr(string.concat('creator', vm.toString(++salt)));
    IFloorAmmLaunch.CreateParams memory p = IFloorAmmLaunch.CreateParams(
      PRESET_ID, quote, 'Adapter Test', 'AT', 0, 0, false, bytes32(0), 0, TEAM_SLOT_BPS
    );
    vm.startPrank(creator);
    if (quote == address(0)) {
      vm.deal(creator, fee);
      (launchId,,) = IFloorAmmLaunch(FLOOR_AMM).createLaunch{value: fee}(p);
    } else {
      deal(quote, creator, fee);
      quote.forceApprove(FLOOR_AMM, fee);
      (launchId,,) = IFloorAmmLaunch(FLOOR_AMM).createLaunch(p);
    }
    vm.stopPrank();
    vm.roll(block.number + 1);
  }
}
