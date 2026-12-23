// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'src/adapters/floor-amm/FloorAmmAdapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

/// @notice FloorAmm views and launch creation used only by fork tests.
interface IFloorAmmTestHooks {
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
  function launchToken(uint256 launchId) external view returns (address);
  function launchQuote(uint256 launchId) external view returns (address);
  function quoteBuy(uint256 launchId, uint256 amountIn, address to)
    external
    view
    returns (IFloorAmm.BuyResult memory);
  function quoteSell(uint256 launchId, uint256 tokensIn, address to) external view returns (uint256);
}

contract FloorAmmAdapterForkTest is AdapterTestBase {
  using TokenHelper for address;

  address constant FLOOR_AMM = 0xF10000bd05c2C01793C6d55F027346469683d225;
  address constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
  uint8 constant PRESET_ID = 6;
  uint16 constant TEAM_SLOT_BPS = 0;
  uint256 constant FORK_BLOCK = 66_156_623;
  uint256 constant TOKEN_UNIT = 1e12;
  IFloorAmmTestHooks constant AMM = IFloorAmmTestHooks(FLOOR_AMM);
  FloorAmmAdapter adapter;
  address recipient = makeAddr('floorRecipient');
  uint256 salt;

  function setUp() public {
    _fork(8453, 'https://base-rpc.publicnode.com', FORK_BLOCK);
    adapter = new FloorAmmAdapter();
  }

  /// @notice Includes ordinary fills and buys beyond the launch's capacity that refund input.
  function test_nativeIn(uint256 amountIn, bool zeroAddress) public {
    _buy(
      _newLaunch(address(0)),
      zeroAddress ? address(0) : TokenHelper.NATIVE_ADDRESS,
      bound(amountIn, 0.001 ether, 1000 ether)
    );
  }

  /// @notice Includes ordinary fills and large buys with unspent USDC refunded to the executor.
  function test_erc20In(uint256 amountIn) public {
    _buy(_newLaunch(BASE_USDC), BASE_USDC, bound(amountIn, 1e6, 1_000_000e6));
  }

  function test_nativeOut(uint256 amountIn) public {
    _sell(_newLaunch(address(0)), TokenHelper.NATIVE_ADDRESS, 1 ether, amountIn);
  }

  function test_erc20Out(uint256 amountIn) public {
    _sell(_newLaunch(BASE_USDC), BASE_USDC, 1000e6, amountIn);
  }

  function _buy(uint256 id, address quote, uint256 amountIn) internal returns (uint256 out) {
    IFloorAmm.BuyResult memory expected = AMM.quoteBuy(id, amountIn, recipient);
    (uint256 unused, uint256 amountOut) = _trade(id, true, quote, AMM.launchToken(id), amountIn);
    assertEq(amountOut, expected.tokensOut, 'quoteBuy output');
    assertEq(unused, expected.refund, 'quoteBuy refund');
    assertEq(unused + expected.spent, amountIn, 'quoteBuy input');
    return amountOut;
  }

  /// @dev Seed liquidity through the executor, then sell a fuzzed amount including fractional units.
  function _sell(uint256 id, address quote, uint256 pay, uint256 amountIn) internal {
    uint256 bought = _buy(id, quote, pay);
    amountIn = bound(amountIn, bought / 1000, bought);
    uint256 unusedExpected = amountIn % TOKEN_UNIT;
    uint256 whole = amountIn - unusedExpected;
    uint256 expected = AMM.quoteSell(id, whole, recipient);
    (uint256 unused, uint256 out) = _trade(id, false, AMM.launchToken(id), quote, amountIn);
    assertEq(out, expected, 'quoteSell output');
    assertEq(unused, unusedExpected, 'untradable remainder');
  }

  function _trade(uint256 id, bool isBuy, address tokenIn, address tokenOut, uint256 amountIn)
    internal
    returns (uint256 unused, uint256 out)
  {
    return _swap(
      address(adapter),
      FloorAmmAdapter.executeFloorAmm.selector,
      abi.encode(FLOOR_AMM, id, isBuy),
      amountIn,
      tokenIn,
      tokenOut,
      recipient
    );
  }

  function _newLaunch(address quote) internal returns (uint256 launchId) {
    uint256 fee = IFloorAmmTestHooks(FLOOR_AMM).quoteEntry(quote).createFee;
    address creator = makeAddr(string.concat('creator', vm.toString(++salt)));
    IFloorAmmTestHooks.CreateParams memory p = IFloorAmmTestHooks.CreateParams(
      PRESET_ID, quote, 'Adapter Test', 'AT', 0, 0, false, bytes32(0), 0, TEAM_SLOT_BPS
    );
    vm.startPrank(creator);
    if (quote == address(0)) {
      vm.deal(creator, fee);
      (launchId,,) = IFloorAmmTestHooks(FLOOR_AMM).createLaunch{value: fee}(p);
    } else {
      deal(quote, creator, fee);
      quote.forceApprove(FLOOR_AMM, fee);
      (launchId,,) = IFloorAmmTestHooks(FLOOR_AMM).createLaunch(p);
    }
    vm.stopPrank();
    vm.roll(block.number + 1);
  }
}
