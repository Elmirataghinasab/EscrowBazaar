// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {BaseTest} from "./Base.t.sol";
import {Escrow} from "../src/Escrow.sol";
import {
    ArbiterDAO,
    OnlyArbiterCanVote,
    NotOwner,
    OrderAlreadyResolved,
    YouHaveAlreadyVoted,
    InvalidWinnerAddress,
    AlreadyArbiter,
    NotAnArbiter,
    ZeroAddress,
    OrderNotInDispute
} from "../src/ArbiterDAO.sol";

contract ArbiterDAOTest is BaseTest {
    function _disputedEthOrder() internal returns (uint256 orderId) {
        orderId = _buyEth();
        vm.prank(buyer);
        market.disputeOrder(orderId);
    }

    function _vote(uint256 index, uint256 orderId, address winner) internal {
        vm.prank(arbiters[index]);
        dao.vote(orderId, winner);
    }

    // ---------- membership ----------
    function test_SetupHasFourArbiters() public view {
        assertEq(dao.totalArbiters(), 4);
        assertEq(dao.threshold(), 3);
        assertTrue(dao.isArbiter(arbiters[0]));
    }

    function test_RevertWhen_AddingArbiterTwice() public {
        vm.prank(owner);
        vm.expectRevert(AlreadyArbiter.selector);
        dao.addArbiter(arbiters[0]);
        assertEq(dao.totalArbiters(), 4);
    }

    function test_RevertWhen_RemovingNonArbiter() public {
        vm.prank(owner);
        vm.expectRevert(NotAnArbiter.selector);
        dao.removeArbiter(stranger);
        assertEq(dao.totalArbiters(), 4);
    }

    function test_RevertWhen_AddingZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(ZeroAddress.selector);
        dao.addArbiter(address(0));
    }

    function test_RevertWhen_NonOwnerManagesArbiters() public {
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(NotOwner.selector, stranger));
        dao.addArbiter(stranger);
        vm.expectRevert(abi.encodeWithSelector(NotOwner.selector, stranger));
        dao.removeArbiter(arbiters[0]);
        vm.stopPrank();
    }

    function test_RemovedArbiterCannotVote() public {
        uint256 orderId = _disputedEthOrder();
        vm.prank(owner);
        dao.removeArbiter(arbiters[0]);
        vm.prank(arbiters[0]);
        vm.expectRevert(OnlyArbiterCanVote.selector);
        dao.vote(orderId, buyer);
    }

    function test_ThresholdTable() public {
        uint256[9] memory expected = [uint256(0), 1, 2, 3, 3, 4, 5, 6, 6];
        ArbiterDAO fresh = new ArbiterDAO(address(escrow));
        assertEq(fresh.threshold(), expected[0]);
        for (uint256 n = 1; n <= 8; n++) {
            fresh.addArbiter(address(uint160(0x1000 + n)));
            assertEq(fresh.threshold(), expected[n]);
        }
    }

    // ---------- voting ----------
    function test_DisputeResolvedForBuyer() public {
        uint256 orderId = _disputedEthOrder();
        _vote(0, orderId, buyer);
        _vote(1, orderId, buyer);
        assertEq(uint8(_status(orderId)), uint8(Escrow.Status.Disputed)); // 3 of 4 votes needed

        _vote(2, orderId, buyer);
        assertTrue(dao.resolved(orderId));
        assertEq(uint8(_status(orderId)), uint8(Escrow.Status.Refunded));

        uint256 before = buyer.balance;
        vm.prank(buyer);
        escrow.withdraw(address(0));
        assertEq(buyer.balance - before, ETH_PRICE);
    }

    function test_DisputeResolvedForSeller() public {
        uint256 orderId = _disputedEthOrder();
        _vote(0, orderId, seller);
        _vote(1, orderId, buyer);
        _vote(2, orderId, seller);
        _vote(3, orderId, seller);
        assertEq(uint8(_status(orderId)), uint8(Escrow.Status.Released));
        assertEq(escrow.withdrawable(seller, address(0)), ETH_PRICE);
    }

    function test_RevertWhen_VotingOnOrderNotInDispute() public {
        uint256 orderId = _buyEth(); // locked, not disputed
        vm.prank(arbiters[0]);
        vm.expectRevert(OrderNotInDispute.selector);
        dao.vote(orderId, buyer);
    }

    function test_RevertWhen_VotingOnNonexistentOrder() public {
        vm.prank(arbiters[0]);
        vm.expectRevert(OrderNotInDispute.selector);
        dao.vote(999, address(0));
    }

    function test_RevertWhen_VotingForOutsider() public {
        uint256 orderId = _disputedEthOrder();
        vm.prank(arbiters[0]);
        vm.expectRevert(InvalidWinnerAddress.selector);
        dao.vote(orderId, stranger);
    }

    function test_RevertWhen_VotingTwice() public {
        uint256 orderId = _disputedEthOrder();
        _vote(0, orderId, buyer);
        vm.prank(arbiters[0]);
        vm.expectRevert(YouHaveAlreadyVoted.selector);
        dao.vote(orderId, seller);
    }

    function test_RevertWhen_VotingAfterResolution() public {
        uint256 orderId = _disputedEthOrder();
        _vote(0, orderId, buyer);
        _vote(1, orderId, buyer);
        _vote(2, orderId, buyer);
        vm.prank(arbiters[3]);
        vm.expectRevert(OrderAlreadyResolved.selector);
        dao.vote(orderId, seller);
    }

    function test_RevertWhen_NonArbiterVotes() public {
        uint256 orderId = _disputedEthOrder();
        vm.prank(stranger);
        vm.expectRevert(OnlyArbiterCanVote.selector);
        dao.vote(orderId, buyer);
    }

    /// A 2-2 split stays unresolved; the owner can add an arbiter to break the tie.
    function test_SplitVoteCanBeBrokenByNewArbiter() public {
        uint256 orderId = _disputedEthOrder();
        _vote(0, orderId, buyer);
        _vote(1, orderId, buyer);
        _vote(2, orderId, seller);
        _vote(3, orderId, seller);
        assertFalse(dao.resolved(orderId));

        address fifth = makeAddr("fifth");
        vm.prank(owner);
        dao.addArbiter(fifth); // 5 arbiters -> threshold 4
        vm.prank(owner);
        dao.removeArbiter(arbiters[3]); // back to 4 -> threshold 3
        vm.prank(fifth);
        dao.vote(orderId, buyer);
        assertEq(uint8(_status(orderId)), uint8(Escrow.Status.Refunded));
    }

    function test_ResolvesTokenOrders() public {
        uint256 orderId = _buyDai();
        vm.prank(seller);
        market.disputeOrder(orderId);
        _vote(0, orderId, seller);
        _vote(1, orderId, seller);
        _vote(2, orderId, seller);
        vm.prank(seller);
        escrow.withdraw(address(dai));
        assertEq(dai.balanceOf(seller), DAI_PRICE);
    }
}
