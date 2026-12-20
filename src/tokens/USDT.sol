// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Test version of USDT (6 decimals, like the real token) for local and testnet deployments.
/// @dev Mainnet USDT's transfer functions return nothing; see test/mocks/NoReturnUSDT.sol for a
///      mock with that behaviour, which the tests use to prove Escrow handles it.
contract USDT is ERC20 {
    constructor(uint256 initialSupply) ERC20("Tether USD", "USDT") {
        _mint(msg.sender, initialSupply);
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}
