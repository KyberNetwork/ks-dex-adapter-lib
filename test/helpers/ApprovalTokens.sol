// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

/// @notice Test tokens whose `approve` behaves as the tokens an adapter's approval meets. Balances
///         and allowances are plain mappings; `transferFrom` spends the allowance unless it is the
///         token's unlimited value.
abstract contract ApprovalTokenBase {
  mapping(address => uint256) public balanceOf;
  mapping(address => mapping(address => uint256)) internal allowed;

  function allowance(address owner, address spender) external view returns (uint256) {
    return allowed[owner][spender];
  }

  function mint(address to, uint256 amount) external {
    balanceOf[to] += amount;
  }

  /// @dev The allowance no `transferFrom` spends.
  function _unlimited() internal pure virtual returns (uint256) {
    return type(uint256).max;
  }

  function _move(address from, address to, uint256 amount) internal {
    require(balanceOf[from] >= amount, 'balance');
    balanceOf[from] -= amount;
    balanceOf[to] += amount;
  }

  function _spend(address owner, uint256 amount) internal {
    uint256 a = allowed[owner][msg.sender];
    require(a >= amount, 'allowance');
    if (a != _unlimited()) allowed[owner][msg.sender] = a - amount;
  }
}

/// @notice A standard token: every entry returns true.
contract StandardToken is ApprovalTokenBase {
  function approve(address spender, uint256 amount) external returns (bool) {
    allowed[msg.sender][spender] = amount;
    return true;
  }

  function transfer(address to, uint256 amount) external returns (bool) {
    _move(msg.sender, to, amount);
    return true;
  }

  function transferFrom(address from, address to, uint256 amount) external returns (bool) {
    _spend(from, amount);
    _move(from, to, amount);
    return true;
  }
}

/// @notice USDT on Ethereum: `approve` refuses a nonzero amount over a nonzero allowance, and no
///         entry returns a value.
contract ZeroFirstToken is ApprovalTokenBase {
  function approve(address spender, uint256 amount) external {
    require(amount == 0 || allowed[msg.sender][spender] == 0, 'zero first');
    allowed[msg.sender][spender] = amount;
  }

  function transfer(address to, uint256 amount) external {
    _move(msg.sender, to, amount);
  }

  function transferFrom(address from, address to, uint256 amount) external {
    _spend(from, amount);
    _move(from, to, amount);
  }
}

/// @notice A token none of whose entries returns a value, `approve` otherwise standard.
contract NoReturnToken is ApprovalTokenBase {
  function approve(address spender, uint256 amount) external {
    allowed[msg.sender][spender] = amount;
  }

  function transfer(address to, uint256 amount) external {
    _move(msg.sender, to, amount);
  }

  function transferFrom(address from, address to, uint256 amount) external {
    _spend(from, amount);
    _move(from, to, amount);
  }
}

/// @notice UNI's and COMP's 96-bit allowance: `approve(type(uint256).max)` stores the 96-bit
///         maximum, which `transferFrom` does not spend, and any other amount of 2^96 or more
///         reverts.
contract Uint96Token is ApprovalTokenBase {
  function approve(address spender, uint256 amount) external returns (bool) {
    if (amount == type(uint256).max) amount = type(uint96).max;
    else require(amount < 1 << 96, 'amount exceeds 96 bits');
    allowed[msg.sender][spender] = amount;
    return true;
  }

  function transfer(address to, uint256 amount) external returns (bool) {
    _move(msg.sender, to, amount);
    return true;
  }

  function transferFrom(address from, address to, uint256 amount) external returns (bool) {
    _spend(from, amount);
    _move(from, to, amount);
    return true;
  }

  function _unlimited() internal pure override returns (uint256) {
    return type(uint96).max;
  }
}

/// @notice A token that refuses an approval of zero and is otherwise standard.
contract ApproveZeroRevertsToken is ApprovalTokenBase {
  function approve(address spender, uint256 amount) external returns (bool) {
    require(amount != 0, 'no zero approval');
    allowed[msg.sender][spender] = amount;
    return true;
  }

  function transfer(address to, uint256 amount) external returns (bool) {
    _move(msg.sender, to, amount);
    return true;
  }

  function transferFrom(address from, address to, uint256 amount) external returns (bool) {
    _spend(from, amount);
    _move(from, to, amount);
    return true;
  }
}
