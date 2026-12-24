// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Escrow} from "./Escrow.sol";
import {ListingRegistry} from "./ListingRegistry.sol";

error ListingNotActive();
error ListingChanged();

/// @title Marketplace
/// @notice The orchestrator buyers and sellers interact with directly. Holds
///         no listing data and no funds itself — it only sequences calls
///         between ListingRegistry (what's for sale) and Escrow (where the
///         money lives). Keeping this contract thin is deliberate: it lets
///         each of the other two stay focused on a single responsibility.
/// @dev Deployment order: deploy ListingRegistry, deploy Escrow, then deploy
///      Marketplace with both addresses. Afterward, call
///      ListingRegistry.setMarketplace(address(marketplace)) and
///      Escrow.setMarketplace(address(marketplace)) once each, from their
///      respective owners, to finish wiring the whole system together.
contract Marketplace {
    /// @notice The deployed ListingRegistry this Marketplace reads and
    ///         writes listing state through.
    ListingRegistry public immutable LISTING_REGISTRY;

    /// @notice The deployed Escrow this Marketplace locks and releases
    ///         buyer funds through.
    Escrow public immutable ESCROW;

    /// @param _listingRegistry Address of the deployed ListingRegistry.
    /// @param _escrow Address of the deployed Escrow.
    constructor(address _listingRegistry, address _escrow) {
        LISTING_REGISTRY = ListingRegistry(_listingRegistry);
        ESCROW = Escrow(_escrow);
    }

    /// @notice Purchases a listing. Pays with native ETH (sent as msg.value)
    ///         or a whitelisted ERC20 (buyer must have approved Escrow
    ///         directly beforehand, since Escrow — not Marketplace — is the
    ///         contract that pulls the tokens).
    /// @dev Calls Escrow.lockFunds before ListingRegistry.setStatus. If
    ///      lockFunds fails (bad approval, wrong amount, disallowed token),
    ///      the whole transaction reverts atomically — the listing is never
    ///      left in an inconsistent state.
    ///
    ///      The buyer states the price and token they agreed to. A seller can
    ///      update a listing at any time, so without this check they could raise
    ///      the price just before the purchase and take up to the buyer's whole
    ///      token approval.
    /// @param listingId The listing being purchased.
    /// @param maxPrice The most the buyer agrees to pay, in units of `token`.
    /// @param token The payment token the buyer expects (address(0) for ETH).
    /// @param ipfsCid The metadata CID the buyer saw, so the item can't be swapped either.
    /// @return orderId The Escrow order created for this purchase.
    function buy(uint256 listingId, uint256 maxPrice, address token, string calldata ipfsCid)
        public
        payable
        returns (uint256 orderId)
    {
        ListingRegistry.Data memory listing = LISTING_REGISTRY.getListing(listingId);

        if (listing.status != ListingRegistry.Status.Active) {
            revert ListingNotActive();
        }
        if (
            listing.price > maxPrice || listing.tokenAddress != token
                || keccak256(bytes(listing.ipfsCid)) != keccak256(bytes(ipfsCid))
        ) revert ListingChanged();

        orderId = ESCROW.lockFunds{value: msg.value}(msg.sender, listing.seller, listing.price, listing.tokenAddress);

        LISTING_REGISTRY.setStatus(listingId, ListingRegistry.Status.Sold);
    }

    /// @notice Forwards to Escrow so the buyer can confirm delivery and
    ///         release payment to the seller. Passes msg.sender along, since
    ///         Escrow would otherwise see this contract as the caller; Escrow
    ///         still checks that it is the order's actual buyer.
    /// @param orderId The Escrow order to confirm.
    function confirmReceipt(uint256 orderId) public {
        ESCROW.confirmDeliveryFor(orderId, msg.sender);
    }

    /// @notice Forwards to Escrow so the buyer or seller can freeze an order
    ///         pending arbiter resolution. Escrow checks that the caller is
    ///         the order's buyer or seller.
    /// @param orderId The Escrow order to dispute.
    function disputeOrder(uint256 orderId) public {
        ESCROW.raiseDisputeFor(orderId, msg.sender);
    }
}
