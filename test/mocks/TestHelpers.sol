// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Escrow} from "../../src/Escrow.sol";

/// Behaves like mainnet USDT: 6 decimals and transfer functions that return nothing.
contract NoReturnUSDT {
    uint8 public constant decimals = 6;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transfer(address to, uint256 amount) external {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}

/// A seller contract that tries to withdraw twice by re-entering Escrow.withdraw.
contract ReentrantSeller {
    Escrow public immutable escrow;
    uint256 public reentryAttempts;

    constructor(Escrow _escrow) {
        escrow = _escrow;
    }

    function withdrawEth() external {
        escrow.withdraw(address(0));
    }

    receive() external payable {
        if (reentryAttempts == 0) {
            reentryAttempts++;
            try escrow.withdraw(address(0)) {} catch {}
        }
    }
}
