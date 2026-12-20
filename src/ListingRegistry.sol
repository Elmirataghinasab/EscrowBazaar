// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// -----------------------------------------------------------------------
/// Errors
/// -----------------------------------------------------------------------

error NotOwner(address caller);
error NotMarketplace(address caller);
error MarketplaceAlreadySet();
error NotSeller();
error ListingNotActive();
error ZeroPrice();
error ListingDoesNotExist();
error EmptyIpfsCID();

/// @title ListingRegistry
/// @notice Stores marketplace listings and their metadata. Holds no funds and
///         knows nothing about escrow or payments — the Marketplace contract
///         is the only one allowed to change a listing's status, and it only
///         does so after payment has been locked in Escrow.
/// @dev Deployment order matters: deploy ListingRegistry first, then deploy
///      Marketplace (passing this contract's address into its constructor),
///      then call setMarketplace() once from the owner to finish wiring them
///      together. This avoids a circular constructor dependency.
contract ListingRegistry {
    /// -----------------------------------------------------------------------
    /// Types
    /// -----------------------------------------------------------------------
    /// @notice Lifecycle state of a listing.
    /// @dev Enum values map to uint8 in declaration order: Active = 0,
    ///      Sold = 1, Cancelled = 2. A never-created listing defaults to
    ///      Active (0), which is why we use `seller == address(0)` — not
    ///      status — to detect non-existent listings.
    enum Status {
        Active,
        Sold,
        Cancelled
    }

    /// @notice All data stored on-chain for a single listing.
    /// @dev The actual title/description/images live off-chain on IPFS —
    ///      only the CID pointer is stored here, since strings are
    ///      expensive to keep in contract storage.
    struct Data {
        address seller;
        address tokenAddress; // address(0) means the listing is priced in native ETH
        uint256 price;
        string ipfsCid;
        Status status;
    }

    /// -----------------------------------------------------------------------
    /// Events
    /// -----------------------------------------------------------------------

    event ListingCreated(uint256 indexed listingId);
    event ListingUpdated(uint256 indexed listingId);
    event ListingCancelled(uint256 indexed listingId);
    event ListingStatusChanged(uint256 indexed listingId);
    event MarketplaceSet(address indexed marketplaceAddress);

    /// -----------------------------------------------------------------------
    /// State
    /// -----------------------------------------------------------------------

    /// @notice The only address allowed to call setStatus(). Wired up once
    ///         after deployment via setMarketplace().
    address public marketplaceCore;

    /// @notice The address that deployed this contract. Only role that can
    ///         call setMarketplace().
    address public immutable OWNER;

    /// @dev Auto-incrementing counter used to generate new listing IDs.
    uint256 private lastListingId;

    /// @notice listingId => full listing data.
    mapping(uint256 => Data) public listingIdToData;

    /// -----------------------------------------------------------------------
    /// Constructor
    /// -----------------------------------------------------------------------

    constructor() {
        OWNER = msg.sender;
    }

    /// -----------------------------------------------------------------------
    /// Modifiers
    /// -----------------------------------------------------------------------
    /// @dev Each modifier below just calls a matching internal `_xxx()`
    ///      function and then continues (`_;`). Modifiers get their logic
    ///      copy-pasted inline at every function that uses them, so when a
    ///      modifier is reused across several functions, wrapping the check
    ///      in an internal function keeps that logic in one place in the
    ///      bytecode instead of duplicating it at each call site.

    modifier onlyOwner() {
        _onlyOwner();
        _;
    }

    function _onlyOwner() internal view {
        if (msg.sender != OWNER) revert NotOwner(msg.sender);
    }

    modifier onlyMarketplace() {
        _onlyMarketplace();
        _;
    }

    function _onlyMarketplace() internal view {
        if (msg.sender != marketplaceCore) revert NotMarketplace(msg.sender);
    }

    /// @dev A listing is considered non-existent if its seller is still the
    ///      zero address — the default value for a struct slot that was
    ///      never written to. No real transaction can have
    ///      msg.sender == address(0), so this can't false-positive.
    modifier listingExists(uint256 listingId) {
        _listingExists(listingId);
        _;
    }

    function _listingExists(uint256 listingId) internal view {
        if (listingIdToData[listingId].seller == address(0)) revert ListingDoesNotExist();
    }

    /// -----------------------------------------------------------------------
    /// Seller actions
    /// -----------------------------------------------------------------------

    /// @notice Creates a new listing owned by the caller.
    /// @param price Sale price. Must be non-zero.
    /// @param token Token used for payment; address(0) means native ETH.
    /// @param ipfsCid IPFS content ID pointing to off-chain listing metadata.
    /// @return listingId The ID assigned to the new listing.
    function createListing(uint256 price, address token, string calldata ipfsCid) public returns (uint256 listingId) {
        if (price == 0) revert ZeroPrice();
        if (bytes(ipfsCid).length == 0) revert EmptyIpfsCID();

        listingId = lastListingId;

        listingIdToData[listingId] =
            Data({seller: msg.sender, tokenAddress: token, price: price, ipfsCid: ipfsCid, status: Status.Active});

        emit ListingCreated(listingId);
        lastListingId++;
    }

    /// @notice Cancels an active listing. Only the original seller may call this.
    /// @param listingId The listing to cancel.
    function cancelListing(uint256 listingId) public listingExists(listingId) {
        if (msg.sender != listingIdToData[listingId].seller) revert NotSeller();
        if (listingIdToData[listingId].status != Status.Active) revert ListingNotActive();

        listingIdToData[listingId].status = Status.Cancelled;
        emit ListingCancelled(listingId);
    }

    /// @notice Updates the price and/or metadata of an active listing.
    /// @dev Only price and ipfsCid are mutable here — seller, tokenAddress,
    ///      and status are intentionally left untouched.
    /// @param listingId The listing to update.
    /// @param newPrice The new price. Must be non-zero.
    /// @param newCid The new IPFS CID for updated metadata.
    function updateListing(uint256 listingId, uint256 newPrice, string calldata newCid)
        public
        listingExists(listingId)
    {
        if (newPrice == 0) revert ZeroPrice();
        if (bytes(newCid).length == 0) revert EmptyIpfsCID();
        if (msg.sender != listingIdToData[listingId].seller) revert NotSeller();
        if (listingIdToData[listingId].status != Status.Active) revert ListingNotActive();

        listingIdToData[listingId].price = newPrice;
        listingIdToData[listingId].ipfsCid = newCid;

        emit ListingUpdated(listingId);
    }

    /// -----------------------------------------------------------------------
    /// Marketplace-only actions
    /// -----------------------------------------------------------------------

    /// @notice Changes a listing's status. Only callable by the Marketplace
    ///         contract, typically right after it has confirmed payment was
    ///         locked in Escrow. Sellers cannot call this directly — that
    ///         would let them mark a listing Sold without anyone paying.
    /// @param listingId The listing to update.
    /// @param newStatus The new status to set.
    function setStatus(uint256 listingId, Status newStatus) public onlyMarketplace listingExists(listingId) {
        listingIdToData[listingId].status = newStatus;
        emit ListingStatusChanged(listingId);
    }

    /// -----------------------------------------------------------------------
    /// Views
    /// -----------------------------------------------------------------------

    /// @notice Returns the full stored data for a listing.
    /// @param listingId The listing to look up.
    function getListing(uint256 listingId) public view listingExists(listingId) returns (Data memory) {
        return listingIdToData[listingId];
    }

    /// -----------------------------------------------------------------------
    /// Admin
    /// -----------------------------------------------------------------------

    /// @notice Wires up the Marketplace contract address. Callable exactly
    ///         once by the owner. Deploy Registry, then Marketplace (passing
    ///         Registry's address into its constructor), then call this.
    /// @param marketplaceCoreAddress Address of the deployed Marketplace contract.
    function setMarketplace(address marketplaceCoreAddress) public onlyOwner {
        if (marketplaceCore != address(0)) revert MarketplaceAlreadySet();

        marketplaceCore = marketplaceCoreAddress;
        emit MarketplaceSet(marketplaceCoreAddress);
    }
}
