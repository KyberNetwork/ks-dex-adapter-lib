// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import 'src/libraries/TokenHelper.sol';

/// @notice Stands in for the KyberSwap executor. It delegatecalls the adapter, so the adapter runs
///         with the executor's balances, allowances and receive(), and it forwards a callback the
///         DEX makes during the hop (uniswapV3SwapCallback and the like) to that hop's adapter.
contract MockExecutor {
  /// @dev keccak256('MockExecutor.adapter'): transient slot holding the adapter of the hop in flight
  uint256 constant ADAPTER_SLOT =
    0x0b57df36b05c9f3ff88b21a90a5b7f2563ebd85e01d7233a61771e5d2fe8aaab;

  function execute(address adapter, bytes calldata call)
    external
    returns (uint256 amountUnused, uint256 amountOut)
  {
    assembly ('memory-safe') {
      tstore(ADAPTER_SLOT, adapter)
    }
    bytes memory ret = _delegate(adapter, call);
    assembly ('memory-safe') {
      tstore(ADAPTER_SLOT, 0)
    }
    (amountUnused, amountOut) = abi.decode(ret, (uint256, uint256));
  }

  receive() external payable {}

  fallback(bytes calldata call) external payable returns (bytes memory) {
    address adapter;
    assembly ('memory-safe') {
      adapter := tload(ADAPTER_SLOT)
    }
    require(adapter != address(0), 'MockExecutor: no hop in flight');
    return _delegate(adapter, call);
  }

  function _delegate(address adapter, bytes calldata call) internal returns (bytes memory ret) {
    bool ok;
    (ok, ret) = adapter.delegatecall(call);
    if (!ok) {
      assembly ('memory-safe') {
        revert(add(ret, 32), mload(ret))
      }
    }
  }
}

/// @notice Shared setup for adapter tests: forks the chain, deploys a MockExecutor that runs the
///         adapter by delegatecall, funds it, and checks a hop's balance changes.
abstract contract AdapterTestBase is Test {
  using TokenHelper for address;

  /// @dev What every swap puts in the executor before the hop, of both tokenIn and tokenOut: the
  ///      executor can hold dust or earlier hops' output, which an adapter must not count
  uint256 constant DUST = 1234;

  MockExecutor executor;

  address alice = makeAddr('alice');
  address bob = makeAddr('bob');
  address charlie = makeAddr('charlie');

  /// @dev Forks `chainId` at `blockNumber` and deploys a fresh executor on the fork. The RPC is
  ///      `RPC_<chainId>` when it is set and non-empty, otherwise `publicRpc`. On a pull request
  ///      raised from a fork, or in a fork's own CI, GitHub passes no secrets and renders
  ///      `RPC_<chainId>` as the empty string, so the public endpoint is what runs there. It must
  ///      serve state at `blockNumber`, so pick one with archive access.
  function _fork(uint256 chainId, string memory publicRpc, uint256 blockNumber) internal {
    vm.createSelectFork(_rpcUrl(chainId, publicRpc), blockNumber);
    _deployExecutor();
  }

  /// @dev As `_fork` above, at the latest block
  function _fork(uint256 chainId, string memory publicRpc) internal {
    vm.createSelectFork(_rpcUrl(chainId, publicRpc));
    _deployExecutor();
  }

  function _rpcUrl(uint256 chainId, string memory publicRpc)
    internal
    view
    returns (string memory rpc)
  {
    rpc = vm.envOr(string.concat('RPC_', vm.toString(chainId)), string(''));
    if (bytes(rpc).length == 0) rpc = publicRpc;
  }

  /// @dev Called by `_fork`; call it directly in a test that runs without a fork
  function _deployExecutor() internal {
    executor = new MockExecutor();
    vm.label(address(executor), 'executor');
  }

  /// @dev Runs one hop: the executor delegatecalls `adapter` with `call`
  function _execute(address adapter, bytes memory call)
    internal
    returns (uint256 amountUnused, uint256 amountOut)
  {
    return executor.execute(adapter, call);
  }

  /// @dev Funds the executor with `amountIn` of `tokenIn` on top of `DUST` of both tokens, runs
  ///      `entryPoint(data, amountIn, tokenIn, tokenOut, recipient)` and checks the balance changes
  ///      every adapter shares: the executor gave up exactly `amountIn - amountUnused`, and
  ///      `amountOut` reached `recipient`, or stayed in the executor when the DEX pays only its
  ///      caller.
  function _swap(
    address adapter,
    bytes4 entryPoint,
    bytes memory data,
    uint256 amountIn,
    address tokenIn,
    address tokenOut,
    address recipient
  ) internal returns (uint256 amountUnused, uint256 amountOut) {
    _fund(tokenIn, amountIn + DUST);
    _fund(tokenOut, DUST);
    uint256 executorInBefore = _balance(tokenIn);
    uint256 executorOutBefore = _balance(tokenOut);
    uint256 recipientOutBefore = tokenOut.balanceOf(recipient);

    (amountUnused, amountOut) = _execute(
      adapter, abi.encodeWithSelector(entryPoint, data, amountIn, tokenIn, tokenOut, recipient)
    );

    assertEq(executorInBefore - _balance(tokenIn), amountIn - amountUnused, 'input taken');
    uint256 toExecutor = _balance(tokenOut) - executorOutBefore;
    if (recipient == address(executor)) {
      assertEq(toExecutor, amountOut, 'output paid to the executor');
    } else {
      uint256 toRecipient = tokenOut.balanceOf(recipient) - recipientOutBefore;
      assertTrue(toRecipient == 0 || toExecutor == 0, 'output split between two accounts');
      assertEq(toRecipient + toExecutor, amountOut, 'output paid to recipient or executor');
    }
  }

  /// @dev Adds `amount` of `token` to the executor's balance
  function _fund(address token, uint256 amount) internal {
    _fund(token, address(executor), amount);
  }

  /// @dev Adds `amount` of `token`, native or ERC-20, to `account`'s balance. Override it for a
  ///      token `deal` cannot set, such as Arc's USDC.
  function _fund(address token, address account, uint256 amount) internal virtual {
    if (token.isNative()) {
      vm.deal(account, account.balance + amount);
    } else {
      deal(token, account, token.balanceOf(account) + amount);
    }
  }

  /// @dev The executor's balance of `token`
  function _balance(address token) internal view returns (uint256) {
    return token.balanceOf(address(executor));
  }
}
