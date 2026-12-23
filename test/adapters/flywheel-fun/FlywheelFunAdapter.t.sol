// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'src/adapters/flywheel-fun/FlywheelFunAdapter.sol';
import 'test/adapters/base/AdapterTestBase.sol';

/// @notice Launches a token on a new curve
interface IFlywheelGateway {
  struct Metadata {
    string logoURI;
    string description;
    string website;
    string twitter;
    string telegram;
  }

  struct Launch {
    address quote;
    string name;
    string symbol;
    Metadata metadata;
    uint256 supply;
    uint256 offset;
    uint256 threshold;
    bool holders;
  }

  struct Purchase {
    uint256 minQuote;
    uint256 minTokens;
    uint256 deadline;
    bytes route;
    uint256 minRefundETH;
    bytes refundRoute;
  }

  function launch(Launch calldata, Purchase calldata) external payable returns (address token);
}

interface IFlywheelFactory {
  function launchFeeWei() external view returns (uint256);
  /// @dev Both quote the curve alone, before the fees the settlement takes
  function previewBuy(address token, uint256 quoteIn)
    external
    view
    returns (uint256 tokensOut, uint256 feeBps, uint256 taxBps);
  function previewSell(address token, uint256 tokensIn)
    external
    view
    returns (uint256 quoteOut, uint256 feeBps);
}

/// @notice Fork tests against Flywheel's October 7 deployment on Robinhood Chain. Curve trades run on
///         a WETH-quoted token launched in setUp and are checked against the factory's previews less
///         the settlement's fees.
contract FlywheelFunAdapterTest is AdapterTestBase {
  address constant SETTLEMENT = 0xaD06B86264411e0278DbCebce556c913b44dA004;
  IFlywheelFactory constant FACTORY = IFlywheelFactory(0xe7743b4039DBCd05C5242939aA8db274c65fCBfA);
  IFlywheelGateway constant GATEWAY = IFlywheelGateway(0x341649D9A20fAf349aB8F1a1a4449bDa47cFAb35);

  address constant NATIVE = TokenHelper.NATIVE_ADDRESS;
  address constant WETH = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
  address constant BOOMER = 0x73c2dE14C7FA0a57cc2d9722b959eA70B881fFe4;
  // A graduated launch quoted in BOOMER, so trades on it need a route
  address constant GRADUATED = 0x0d451b146208549B4C6bDc86d8aE7830f91eFD84;

  uint256 constant FORK_BLOCK_NUMBER = 82_183_340;
  uint256 constant THRESHOLD = 1 ether;

  FlywheelFunAdapter adapter;
  address token;

  function setUp() public {
    _fork(4663, 'https://robinhood.drpc.org', FORK_BLOCK_NUMBER);
    adapter = new FlywheelFunAdapter();
    token = _launch();
  }

  function test_buy(uint256 amountIn) public {
    amountIn = bound(amountIn, 1e10, THRESHOLD);
    (uint256 expected,,) = FACTORY.previewBuy(token, _netOfBuyFees(amountIn));

    (uint256 amountUnused, uint256 amountOut) = _trade(NATIVE, token, amountIn, false, '');

    assertEq(amountOut, expected);
    assertEq(amountUnused, 0);
  }

  /// @dev The curve takes what it needs to graduate, plus fees on that; the rest comes back
  function test_buyWithRefund(uint256 amountIn) public {
    amountIn = bound(amountIn, 1.05 ether, 10 ether);
    (uint256 expected,,) = FACTORY.previewBuy(token, _netOfBuyFees(amountIn));

    (uint256 amountUnused, uint256 amountOut) = _trade(NATIVE, token, amountIn, true, '');

    assertEq(amountOut, expected);
    assertEq(amountUnused, _refund(amountIn));
  }

  function test_sell(uint256 amountIn) public {
    (, uint256 bought) = _trade(NATIVE, token, 0.5 ether, false, '');
    amountIn = bound(amountIn, bought / 1e6, bought);
    (uint256 quoteOut,) = FACTORY.previewSell(token, amountIn);

    (uint256 amountUnused, uint256 amountOut) = _trade(token, NATIVE, amountIn, false, '');

    assertEq(amountOut, quoteOut * 96 / 100, 'net of the 4% fee');
    assertEq(amountUnused, 0);
  }

  /// @dev Flywheel has no quote function for a graduated token, so this compares with the same buy
  ///      made on the settlement directly, rolled back before the swap
  function test_graduatedBuy(uint256 amountIn) public {
    amountIn = bound(amountIn, 1e10, 1e13);
    bytes memory route = _boomerRoute();

    uint256 snapshot = vm.snapshotState();
    hoax(bob, amountIn);
    uint256 expected = IFlywheelFunSettlement(SETTLEMENT).buy{value: amountIn}(
      GRADUATED, 1, 1, block.timestamp, route
    );
    vm.revertToState(snapshot);

    (uint256 amountUnused, uint256 amountOut) = _trade(NATIVE, GRADUATED, amountIn, false, route);

    assertEq(amountOut, expected);
    assertEq(amountUnused, 0);
  }

  /// @dev Swaps through the executor, which checks its balance changes against the amounts the
  ///      adapter reports
  function _trade(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    bool refunds,
    bytes memory route
  ) internal returns (uint256 amountUnused, uint256 amountOut) {
    (amountUnused, amountOut) = _swap(
      address(adapter),
      FlywheelFunAdapter.executeFlywheelFun.selector,
      abi.encode(uint256(uint160(SETTLEMENT)) | (refunds ? 1 << 160 : 0), route),
      amountIn,
      tokenIn,
      tokenOut,
      alice
    );
    assertGt(amountOut, 0);
  }

  function _launch() internal returns (address) {
    IFlywheelGateway.Launch memory config;
    config.quote = WETH;
    config.name = 'Fork Token';
    config.symbol = 'FORK';
    config.supply = 1e29;
    config.offset = THRESHOLD * 3 / 10;
    config.threshold = THRESHOLD;
    config.holders = true;
    IFlywheelGateway.Purchase memory purchase;
    purchase.deadline = block.timestamp;

    uint256 fee = FACTORY.launchFeeWei();
    vm.deal(charlie, fee);
    vm.prank(charlie);
    return GATEWAY.launch{value: fee}(config, purchase);
  }

  /// @dev One hop through the hookless ETH/BOOMER Uniswap v4 pool, in the settlement's mixed-route
  ///      format: "NAT1" then abi.encode(Hop[]), with Hop (uint8 kind, address pool, PoolKey key)
  function _boomerRoute() internal pure returns (bytes memory) {
    Hop[] memory hops = new Hop[](1);
    hops[0] = Hop(4, address(0), PoolKey(address(0), BOOMER, 98_700, 987, address(0)));
    return bytes.concat('NAT1', abi.encode(hops));
  }

  struct PoolKey {
    address currency0;
    address currency1;
    uint24 fee;
    int24 tickSpacing;
    address hooks;
  }

  struct Hop {
    uint8 kind;
    address pool;
    PoolKey key;
  }

  /// @dev A buy pays 0.95% in ETH and then 3.05% of the original amount in the quote asset, 4% in all
  function _netOfBuyFees(uint256 amountIn) internal pure returns (uint256) {
    uint256 bought = amountIn - _ceilDiv(amountIn * 95, 10_000);
    return bought - _ceilDiv(bought * 305, 9905);
  }

  /// @dev What is left of `amountIn` once the new curve took its whole THRESHOLD and the fees on it
  function _refund(uint256 amountIn) internal pure returns (uint256) {
    uint256 platformFee = _ceilDiv(amountIn * 95, 10_000);
    uint256 used = _ceilDiv(THRESHOLD * 9905, 9600);
    return amountIn - used - _ceilDiv(platformFee * used, amountIn - platformFee);
  }

  function _ceilDiv(uint256 a, uint256 b) internal pure returns (uint256) {
    return (a + b - 1) / b;
  }
}
