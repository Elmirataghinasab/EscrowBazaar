// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {
    Escrow,
    NotMarketplace,
    MismatchTransferAmount,
    NoEthDuringTokenPayment,
    ThisTokenIsNotAllowed,
    OrderNotLocked,
    NotBuyer,
    OrderDoesNotExist,
    AutoReleaseTooEarly,
    NotArbiter,
    OrderNotDisputed,
    InvalidWinner,
    NothingToWithdraw
} from "../src/Escrow.sol";
import {DAI} from "../src/tokens/DAI.sol";
import {USDC} from "../src/tokens/USDC.sol";
import {USDT} from "../src/tokens/USDT.sol";

contract EscrowTest is Test {
    Escrow public escrow;
    DAI public dai;
    USDC public usdc;
    USDT public usdt;

    address public marketplace = address(0x1);
    address public arbiter = address(0x2);
    address public buyer = address(0x3);
    address public seller = address(0x4);
    address public randomUser = address(0x5);

    function setUp() public {
        dai = new DAI(1_000_000 * 10 ** 18);
        usdc = new USDC(1_000_000 * 10 ** 6);
        usdt = new USDT(1_000_000 * 10 ** 6);

        escrow = new Escrow(address(usdc), address(usdt), address(dai));
        escrow.setMarketplace(marketplace);
        escrow.setArbiter(arbiter);

        // Fund the buyer so they can actually pay
        vm.deal(buyer, 10 ether);
        dai.transfer(buyer, 1000 * 10 ** 18);

        vm.deal(marketplace, 10 ether);

        // Buyer approves Escrow directly (not marketplace) — matches your
        // earlier design decision on who calls transferFrom
        vm.prank(buyer);
        dai.approve(address(escrow), type(uint256).max);
    }

    function test_LockFunds_RevertsIfNotMarketplace() public {
        vm.expectPartialRevert(NotMarketplace.selector);
        vm.prank(randomUser);
        escrow.lockFunds(buyer, seller, 100, address(dai));
    }

    function test_LockFunds_ETH_StoresCorrectOrder() public {
        vm.deal(marketplace, 10 ether);
        vm.prank(marketplace);
        uint256 orderId = escrow.lockFunds{value: 1 ether}(buyer, seller, 1 ether, address(0));

        (address orderBuyer, address orderSeller, uint256 amount, address token,,) = escrow.orderIdToDetail(orderId);
        assertEq(orderBuyer, buyer);
        assertEq(orderSeller, seller);
        assertEq(amount, 1 ether);
        assertEq(token, address(0));
    }

    function test_LockFunds_RevertsOnEthTokenMismatch() public {
        vm.deal(marketplace, 10 ether);
        vm.expectRevert(MismatchTransferAmount.selector);
        vm.prank(marketplace);
        escrow.lockFunds{value: 1 ether}(buyer, seller, 2 ether, address(0));
    }
}
