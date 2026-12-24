// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {BaseTest} from "./Base.t.sol";
import {
    Escrow,
    NotBuyer,
    NotOrderParticipant,
    OrderNotLocked,
    MismatchTransferAmount,
    NoEthDuringTokenPayment,
    ThisTokenIsNotAllowed,
    AutoReleaseTooEarly,
    NothingToWithdraw,
    NotMarketplace,
    NotArbiter,
    MarketplaceAlreadySet,
    ArbiterAlreadySet,
    NotOwner
} from "../src/Escrow.sol";
import {ListingRegistry} from "../src/ListingRegistry.sol";
import {ListingNotActive, ListingChanged} from "../src/Marketplace.sol";
import {ReentrantSeller} from "./mocks/TestHelpers.sol";

/// End-to-end flows through Marketplace -> Escrow -> ListingRegistry.
contract MarketplaceTest is BaseTest {
    // ---------- buying ----------
    function test_BuyWithEth_LocksFundsAndMarksSold() public {
        uint256 orderId = _buyEth();

        assertEq(address(escrow).balance, ETH_PRICE);
        assertEq(uint8(_status(orderId)), uint8(Escrow.Status.Locked));
        assertEq(uint8(registry.getListing(0).status), uint8(ListingRegistry.Status.Sold));
        (address b, address s, uint256 amount, address token,,) = escrow.orderIdToDetail(orderId);
        assertEq(b, buyer);
        assertEq(s, seller);
        assertEq(amount, ETH_PRICE);
        assertEq(token, address(0));
    }

    function test_BuyWithDai() public {
        _buyDai();
        assertEq(dai.balanceOf(address(escrow)), DAI_PRICE);
        assertEq(dai.balanceOf(buyer), 10_000e18 - DAI_PRICE);
    }

    function test_BuyWithUsdtThatReturnsNothing() public {
        uint256 listingId = _list(USDT_PRICE, address(usdt));
        vm.prank(buyer);
        uint256 orderId = market.buy(listingId, USDT_PRICE, address(usdt), CID);
        assertEq(usdt.balanceOf(address(escrow)), USDT_PRICE);

        vm.prank(buyer);
        market.confirmReceipt(orderId);
        vm.prank(seller);
        escrow.withdraw(address(usdt));
        assertEq(usdt.balanceOf(seller), USDT_PRICE);
    }

    function test_RevertWhen_BuyingSoldListing() public {
        _buyEth();
        vm.prank(stranger);
        vm.deal(stranger, 1 ether);
        vm.expectRevert(ListingNotActive.selector);
        market.buy{value: ETH_PRICE}(0, ETH_PRICE, address(0), CID);
    }

    function test_RevertWhen_BuyingCancelledListing() public {
        uint256 listingId = _list(ETH_PRICE, address(0));
        vm.prank(seller);
        registry.cancelListing(listingId);
        vm.prank(buyer);
        vm.expectRevert(ListingNotActive.selector);
        market.buy{value: ETH_PRICE}(listingId, ETH_PRICE, address(0), CID);
    }

    function test_RevertWhen_WrongEthAmount() public {
        uint256 listingId = _list(ETH_PRICE, address(0));
        vm.prank(buyer);
        vm.expectRevert(MismatchTransferAmount.selector);
        market.buy{value: 0.5 ether}(listingId, ETH_PRICE, address(0), CID);
    }

    function test_RevertWhen_SendingEthForTokenListing() public {
        uint256 listingId = _list(DAI_PRICE, address(dai));
        vm.prank(buyer);
        vm.expectRevert(NoEthDuringTokenPayment.selector);
        market.buy{value: 1 ether}(listingId, DAI_PRICE, address(dai), CID);
    }

    function test_RevertWhen_TokenNotWhitelisted() public {
        address randomToken = makeAddr("randomToken");
        uint256 listingId = _list(100, randomToken);
        vm.prank(buyer);
        vm.expectRevert(ThisTokenIsNotAllowed.selector);
        market.buy(listingId, 100, randomToken, CID);
    }

    function test_FailedPaymentLeavesListingActive() public {
        uint256 listingId = _list(DAI_PRICE, address(dai));
        vm.prank(stranger); // no DAI, no approval
        vm.expectRevert();
        market.buy(listingId, DAI_PRICE, address(dai), CID);
        assertEq(uint8(registry.getListing(listingId).status), uint8(ListingRegistry.Status.Active));
    }

    // ---------- seller changes the listing just before the purchase ----------
    /// Before the fix the seller could raise the price and take the buyer's whole approval.
    function test_RevertWhen_SellerRaisesPriceBeforeBuy() public {
        uint256 listingId = _list(DAI_PRICE, address(dai));
        vm.prank(seller);
        registry.updateListing(listingId, 10_000e18, CID);

        vm.prank(buyer);
        vm.expectRevert(ListingChanged.selector);
        market.buy(listingId, DAI_PRICE, address(dai), CID);
        assertEq(dai.balanceOf(buyer), 10_000e18);
    }

    function test_RevertWhen_ListingUsesAnotherToken() public {
        uint256 listingId = _list(DAI_PRICE, address(dai));
        vm.prank(buyer);
        vm.expectRevert(ListingChanged.selector);
        market.buy(listingId, DAI_PRICE, address(usdt), CID);
    }

    function test_RevertWhen_SellerSwapsItemBeforeBuy() public {
        uint256 listingId = _list(DAI_PRICE, address(dai));
        vm.prank(seller);
        registry.updateListing(listingId, DAI_PRICE, "ipfs://QmOther");

        vm.prank(buyer);
        vm.expectRevert(ListingChanged.selector);
        market.buy(listingId, DAI_PRICE, address(dai), CID);
    }

    function test_BuyerPaysLowerPriceIfSellerDropsIt() public {
        uint256 listingId = _list(DAI_PRICE, address(dai));
        vm.prank(seller);
        registry.updateListing(listingId, DAI_PRICE / 2, CID);

        vm.prank(buyer);
        market.buy(listingId, DAI_PRICE, address(dai), CID);
        assertEq(dai.balanceOf(address(escrow)), DAI_PRICE / 2);
    }

    // ---------- confirming through the Marketplace (was broken before the fix) ----------
    function test_ConfirmReceiptThroughMarketplace() public {
        uint256 orderId = _buyEth();
        vm.prank(buyer);
        market.confirmReceipt(orderId);

        assertEq(uint8(_status(orderId)), uint8(Escrow.Status.Released));
        assertEq(escrow.withdrawable(seller, address(0)), ETH_PRICE);
    }

    function test_RevertWhen_NonBuyerConfirmsThroughMarketplace() public {
        uint256 orderId = _buyEth();
        vm.prank(seller);
        vm.expectRevert(NotBuyer.selector);
        market.confirmReceipt(orderId);
    }

    function test_DisputeThroughMarketplace() public {
        uint256 orderId = _buyEth();
        vm.prank(seller);
        market.disputeOrder(orderId);
        assertEq(uint8(_status(orderId)), uint8(Escrow.Status.Disputed));
    }

    function test_RevertWhen_StrangerDisputesThroughMarketplace() public {
        uint256 orderId = _buyEth();
        vm.prank(stranger);
        vm.expectRevert(NotOrderParticipant.selector);
        market.disputeOrder(orderId);
    }

    function test_RevertWhen_CallingForFunctionsDirectly() public {
        uint256 orderId = _buyEth();
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(NotMarketplace.selector, stranger));
        escrow.confirmDeliveryFor(orderId, buyer);
        vm.expectRevert(abi.encodeWithSelector(NotMarketplace.selector, stranger));
        escrow.raiseDisputeFor(orderId, buyer);
        vm.stopPrank();
    }

    // ---------- confirming directly on Escrow ----------
    function test_ConfirmDeliveryDirectly() public {
        uint256 orderId = _buyDai();
        vm.prank(buyer);
        escrow.confirmDelivery(orderId);
        vm.prank(seller);
        escrow.withdraw(address(dai));
        assertEq(dai.balanceOf(seller), DAI_PRICE);
    }

    function test_RevertWhen_ConfirmingTwice() public {
        uint256 orderId = _buyEth();
        vm.startPrank(buyer);
        escrow.confirmDelivery(orderId);
        vm.expectRevert(OrderNotLocked.selector);
        escrow.confirmDelivery(orderId);
        vm.stopPrank();
    }

    // ---------- auto release ----------
    function test_AutoReleaseAfterTimeout() public {
        uint256 orderId = _buyEth();
        vm.warp(block.timestamp + escrow.AUTO_RELEASE_TIMEOUT());
        vm.prank(stranger); // anyone can trigger it; funds still go to the seller
        escrow.autoRelease(orderId);
        assertEq(escrow.withdrawable(seller, address(0)), ETH_PRICE);
    }

    function test_RevertWhen_AutoReleaseTooEarly() public {
        uint256 orderId = _buyEth();
        vm.warp(block.timestamp + escrow.AUTO_RELEASE_TIMEOUT() - 1);
        vm.expectRevert(AutoReleaseTooEarly.selector);
        escrow.autoRelease(orderId);
    }

    function test_DisputeBlocksAutoRelease() public {
        uint256 orderId = _buyEth();
        vm.prank(buyer);
        escrow.raiseDispute(orderId);
        vm.warp(block.timestamp + escrow.AUTO_RELEASE_TIMEOUT());
        vm.expectRevert(OrderNotLocked.selector);
        escrow.autoRelease(orderId);
    }

    // ---------- withdrawals ----------
    function test_WithdrawEth() public {
        uint256 orderId = _buyEth();
        vm.prank(buyer);
        market.confirmReceipt(orderId);

        vm.prank(seller);
        escrow.withdraw(address(0));
        assertEq(seller.balance, ETH_PRICE);
        assertEq(escrow.withdrawable(seller, address(0)), 0);
    }

    function test_RevertWhen_NothingToWithdraw() public {
        vm.prank(seller);
        vm.expectRevert(NothingToWithdraw.selector);
        escrow.withdraw(address(0));
    }

    function test_ReentrancyCannotWithdrawTwice() public {
        ReentrantSeller attacker = new ReentrantSeller(escrow);
        vm.prank(address(attacker));
        uint256 listingId = registry.createListing(ETH_PRICE, address(0), CID);
        vm.prank(buyer);
        uint256 orderId = market.buy{value: ETH_PRICE}(listingId, ETH_PRICE, address(0), CID);
        // a second, honest sale keeps extra ETH in escrow for the attacker to target
        _buyEth();
        vm.prank(buyer);
        market.confirmReceipt(orderId);

        attacker.withdrawEth();

        assertEq(attacker.reentryAttempts(), 1);
        assertEq(address(attacker).balance, ETH_PRICE);
        assertEq(address(escrow).balance, ETH_PRICE);
    }

    // ---------- admin wiring ----------
    function test_WiringCanOnlyHappenOnce() public {
        vm.startPrank(owner);
        vm.expectRevert(MarketplaceAlreadySet.selector);
        escrow.setMarketplace(stranger);
        vm.expectRevert(ArbiterAlreadySet.selector);
        escrow.setArbiter(stranger);
        vm.stopPrank();
    }

    function test_RevertWhen_NonOwnerWires() public {
        Escrow fresh = new Escrow(address(usdc), address(usdt), address(dai));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(NotOwner.selector, stranger));
        fresh.setMarketplace(stranger);
    }

    function test_RevertWhen_NonArbiterResolves() public {
        uint256 orderId = _buyEth();
        vm.prank(buyer);
        escrow.raiseDispute(orderId);
        vm.prank(arbiters[0]); // individual arbiters must go through the DAO
        vm.expectRevert(abi.encodeWithSelector(NotArbiter.selector, arbiters[0]));
        escrow.resolveDispute(orderId, buyer);
    }

    // ---------- fuzz ----------
    /// Escrow always holds exactly what is still locked plus what is waiting to be withdrawn.
    function testFuzz_EscrowBalanceMatchesObligations(uint96 price, uint8 outcome) public {
        uint256 amount = bound(uint256(price), 1, 50 ether);
        uint256 listingId = _list(amount, address(0));
        vm.prank(buyer);
        uint256 orderId = market.buy{value: amount}(listingId, amount, address(0), CID);

        uint8 path = outcome % 3;
        if (path == 1) {
            vm.prank(buyer);
            market.confirmReceipt(orderId);
            assertEq(escrow.withdrawable(seller, address(0)), amount);
            vm.prank(seller);
            escrow.withdraw(address(0));
            assertEq(seller.balance, amount);
        } else if (path == 2) {
            vm.warp(block.timestamp + escrow.AUTO_RELEASE_TIMEOUT());
            escrow.autoRelease(orderId);
            assertEq(escrow.withdrawable(seller, address(0)), amount);
        }
        uint256 owed = escrow.withdrawable(seller, address(0));
        uint256 locked = _status(orderId) == Escrow.Status.Locked ? amount : 0;
        assertEq(address(escrow).balance, owed + locked);
    }
}
