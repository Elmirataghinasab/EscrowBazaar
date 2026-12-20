// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// -----------------------------------------------------------------------
/// Errors
/// -----------------------------------------------------------------------

error NotMarketplace(address caller);
error MarketplaceAlreadySet();
error NotOwner(address caller);
error NotArbiter(address caller);
error ArbiterAlreadySet();
error MismatchTransferAmount();
error NoEthDuringTokenPayment();
error ThisTokenIsNotAllowed();
error TransactionFailed();
error OrderNotLocked();
error OrderNotDisputed();
error OrderDoesNotExist();
error NotBuyer();
error NotOrderParticipant();
error InvalidWinner();
error AutoReleaseTooEarly();
error NothingToWithdraw();

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title Escrow
/// @notice Holds buyer funds for the duration of a marketplace order and
///         releases them once delivery is confirmed, a timeout passes, or a
///         dispute is resolved by the arbiter. Uses a pull-payment pattern —
///         funds are credited to a withdrawable balance, never pushed
///         directly to a recipient — to avoid reentrancy from a malicious
///         recipient contract.
/// @dev Deployment order: deploy Escrow (passing the three whitelisted
///      stablecoin addresses into the constructor), deploy Marketplace
///      (passing Escrow's address in), then call setMarketplace() once.
///      setArbiter() is wired up separately and will later point at an
///      ArbiterDAO contract instead of a single trusted address.
contract Escrow {
    using SafeERC20 for IERC20;

    /// -----------------------------------------------------------------------
    /// Types
    /// -----------------------------------------------------------------------

    /// @notice Lifecycle state of an order.
    enum Status {
        Locked,
        Released,
        Disputed,
        Refunded
    }

    /// @notice All data stored on-chain for a single order.
    struct OrderDetail {
        address buyer;
        address seller;
        uint256 amount;
        address token; // address(0) means native ETH
        Status status;
        uint256 lockedAt;
    }

    /// -----------------------------------------------------------------------
    /// Events
    /// -----------------------------------------------------------------------

    event MarketplaceSet(address indexed marketplaceAddress);
    event ArbiterSet(address indexed arbiterAddress);
    event OrderLocked(
        uint256 indexed orderId, address indexed buyer, address indexed seller, uint256 amount, address token
    );

    /// @notice Fired whenever an order's funds are released to a recipient —
    ///         via normal delivery confirmation, auto-release, or dispute
    ///         resolution in the seller's favor.
    event OrderReleased(address indexed receiver, uint256 indexed orderId);

    /// @notice Fired only when a dispute is resolved in the buyer's favor.
    event OrderRefunded(address indexed receiver, uint256 indexed orderId);

    event OrderDisputed(uint256 indexed orderId);
    event Withdrawn(address indexed user, address indexed token, uint256 amount);

    /// -----------------------------------------------------------------------
    /// State
    /// -----------------------------------------------------------------------

    /// @notice The only address allowed to call lockFunds(). Wired up once
    ///         after deployment via setMarketplace().
    address public marketplaceCore;

    /// @notice The address that deployed this contract. Only role that can
    ///         call setMarketplace() and setArbiter().
    address public immutable OWNER;

    /// @notice The address allowed to call resolveDispute(). For v1 this is
    ///         a single trusted address; a production deployment would point
    ///         this at a multisig or an ArbiterDAO contract instead.
    address public arbiter;

    /// @dev Auto-incrementing counter used to generate new order IDs.
    uint256 private nextOrderId;

    /// @notice How long an order can sit Locked before anyone can trigger
    ///         autoRelease() on the buyer's behalf.
    uint256 public constant AUTO_RELEASE_TIMEOUT = 14 days;

    /// @notice Whitelisted ERC20 tokens accepted as payment, besides native
    ///         ETH. Hardcoded once in the constructor — intentionally not
    ///         owner-editable after deployment.
    mapping(address => bool) public allowedTokens;

    /// @notice orderId => full order data.
    mapping(uint256 => OrderDetail) public orderIdToDetail;

    /// @notice user => token => amount they can withdraw. address(0) as the
    ///         token key means native ETH. Kept as a nested mapping (rather
    ///         than a flat balance) because a single address can be owed
    ///         different amounts in different currencies across orders.
    mapping(address => mapping(address => uint256)) public withdrawable;

    /// -----------------------------------------------------------------------
    /// Constructor
    /// -----------------------------------------------------------------------

    /// @param usdc Address of the whitelisted USDC token contract.
    /// @param usdt Address of the whitelisted USDT token contract.
    /// @param dai Address of the whitelisted DAI token contract.
    constructor(address usdc, address usdt, address dai) {
        OWNER = msg.sender;
        allowedTokens[usdc] = true;
        allowedTokens[usdt] = true;
        allowedTokens[dai] = true;
    }

    /// -----------------------------------------------------------------------
    /// Modifiers
    /// -----------------------------------------------------------------------

    modifier onlyMarketplace() {
        _onlyMarketplace();
        _;
    }

    function _onlyMarketplace() internal view {
        if (msg.sender != marketplaceCore) revert NotMarketplace(msg.sender);
    }

    modifier onlyOwner() {
        _onlyOwner();
        _;
    }

    function _onlyOwner() internal view {
        if (msg.sender != OWNER) revert NotOwner(msg.sender);
    }

    modifier onlyArbiter() {
        _onlyArbiter();
        _;
    }

    function _onlyArbiter() internal view {
        if (msg.sender != arbiter) revert NotArbiter(msg.sender);
    }

    /// @dev An order is considered non-existent if its buyer is still the
    ///      zero address — the default value for a struct slot that was
    ///      never written to.
    modifier orderExists(uint256 orderId) {
        _orderExists(orderId);
        _;
    }

    function _orderExists(uint256 orderId) internal view {
        if (orderIdToDetail[orderId].buyer == address(0)) revert OrderDoesNotExist();
    }

    /// -----------------------------------------------------------------------
    /// Marketplace-only actions
    /// -----------------------------------------------------------------------

    /// @notice Locks a buyer's payment for a new order. Pulls native ETH via
    ///         msg.value or an ERC20 token via transferFrom.
    /// @param buyer The buyer whose funds are being locked.
    /// @param seller The seller who will receive payment once released.
    /// @param amount The order amount.
    /// @param token address(0) for native ETH, otherwise a whitelisted token.
    /// @return orderId The ID assigned to the new order.
    function lockFunds(address buyer, address seller, uint256 amount, address token)
        public
        payable
        onlyMarketplace
        returns (uint256 orderId)
    {
        if (token == address(0)) {
            if (msg.value != amount) revert MismatchTransferAmount();
        } else {
            if (msg.value != 0) revert NoEthDuringTokenPayment();
            if (!allowedTokens[token]) revert ThisTokenIsNotAllowed();

            // SafeERC20 also supports tokens like USDT that don't return a bool.
            IERC20(token).safeTransferFrom(buyer, address(this), amount);
        }

        orderId = nextOrderId;

        orderIdToDetail[orderId] = OrderDetail({
            buyer: buyer, seller: seller, amount: amount, token: token, status: Status.Locked, lockedAt: block.timestamp
        });

        emit OrderLocked(orderId, buyer, seller, amount, token);
        nextOrderId++;
    }

    /// -----------------------------------------------------------------------
    /// Buyer / seller actions
    /// -----------------------------------------------------------------------

    /// @notice Buyer confirms the order was fulfilled, releasing payment to
    ///         the seller's withdrawable balance.
    /// @param orderId The order to confirm.
    function confirmDelivery(uint256 orderId) public orderExists(orderId) {
        _confirmDelivery(orderId, msg.sender);
    }

    /// @notice Same as confirmDelivery, called by the Marketplace on behalf
    ///         of the user who called it. Without this, Escrow would see the
    ///         Marketplace (not the buyer) as msg.sender and always revert.
    /// @param orderId The order to confirm.
    /// @param caller The user who called the Marketplace.
    function confirmDeliveryFor(uint256 orderId, address caller) public onlyMarketplace orderExists(orderId) {
        _confirmDelivery(orderId, caller);
    }

    /// @notice Releases payment to the seller after the timeout has passed,
    ///         even without explicit buyer confirmation. Callable by anyone
    ///         — the payout destination is always the order's stored seller,
    ///         so the caller has no control over where funds go.
    /// @param orderId The order to release.
    function autoRelease(uint256 orderId) public orderExists(orderId) {
        OrderDetail storage order = orderIdToDetail[orderId];

        if (block.timestamp < order.lockedAt + AUTO_RELEASE_TIMEOUT) revert AutoReleaseTooEarly();
        if (order.status != Status.Locked) revert OrderNotLocked();

        payOut(orderId, order.seller, Status.Released);
    }

    /// @notice Freezes a Locked order so it can no longer be released via
    ///         confirmDelivery or autoRelease, pending arbiter resolution.
    /// @param orderId The order to dispute.
    function raiseDispute(uint256 orderId) public orderExists(orderId) {
        _raiseDispute(orderId, msg.sender);
    }

    /// @notice Same as raiseDispute, called by the Marketplace on behalf of
    ///         the user who called it.
    /// @param orderId The order to dispute.
    /// @param caller The user who called the Marketplace.
    function raiseDisputeFor(uint256 orderId, address caller) public onlyMarketplace orderExists(orderId) {
        _raiseDispute(orderId, caller);
    }

    /// -----------------------------------------------------------------------
    /// Arbiter-only actions
    /// -----------------------------------------------------------------------

    /// @notice Resolves a disputed order in favor of the buyer or the seller.
    /// @dev winner must be one of the order's two original parties — the
    ///      arbiter cannot redirect funds to an arbitrary address.
    /// @param orderId The disputed order to resolve.
    /// @param winner Either the order's buyer (refund) or seller (release).
    function resolveDispute(uint256 orderId, address winner) public orderExists(orderId) onlyArbiter {
        OrderDetail storage order = orderIdToDetail[orderId];

        if (order.status != Status.Disputed) revert OrderNotDisputed();
        if (winner != order.seller && winner != order.buyer) revert InvalidWinner();

        if (winner == order.buyer) {
            payOut(orderId, winner, Status.Refunded);
        } else {
            payOut(orderId, winner, Status.Released);
        }
    }

    /// -----------------------------------------------------------------------
    /// Internal helpers
    /// -----------------------------------------------------------------------

    function _confirmDelivery(uint256 orderId, address caller) internal {
        OrderDetail storage order = orderIdToDetail[orderId];

        if (caller != order.buyer) revert NotBuyer();
        if (order.status != Status.Locked) revert OrderNotLocked();

        payOut(orderId, order.seller, Status.Released);
    }

    function _raiseDispute(uint256 orderId, address caller) internal {
        OrderDetail storage order = orderIdToDetail[orderId];

        if (caller != order.seller && caller != order.buyer) revert NotOrderParticipant();
        if (order.status != Status.Locked) revert OrderNotLocked();

        order.status = Status.Disputed;
        emit OrderDisputed(orderId);
    }

    /// @dev Shared payout logic for confirmDelivery, autoRelease, and
    ///      resolveDispute. Credits the receiver's withdrawable balance in
    ///      the order's original token and updates the order's final status.
    ///      Internal only — must never be exposed publicly, since it performs
    ///      no access control or status checks of its own; callers are
    ///      responsible for validating before calling this.
    function payOut(uint256 orderId, address receiver, Status finalStatus) internal {
        OrderDetail storage order = orderIdToDetail[orderId];

        withdrawable[receiver][order.token] += order.amount;
        order.status = finalStatus;

        if (finalStatus == Status.Refunded) {
            emit OrderRefunded(receiver, orderId);
        } else {
            emit OrderReleased(receiver, orderId);
        }
    }

    /// -----------------------------------------------------------------------
    /// Withdrawals
    /// -----------------------------------------------------------------------

    /// @notice Withdraws the caller's full withdrawable balance in a given
    ///         token. Always withdraws everything owed in that token — there
    ///         is no legitimate reason to leave partial escrow payouts
    ///         uncollected, so no amount parameter is exposed.
    /// @param token address(0) to withdraw native ETH, otherwise an ERC20.
    function withdraw(address token) public {
        uint256 amount = withdrawable[msg.sender][token];
        if (amount == 0) revert NothingToWithdraw();

        // Effects before interactions: zero the balance before sending funds
        // so a malicious recipient re-entering during the transfer sees a
        // balance of zero and cannot withdraw twice.
        withdrawable[msg.sender][token] = 0;

        if (token == address(0)) {
            (bool success,) = msg.sender.call{value: amount}("");
            if (!success) revert TransactionFailed();
        } else {
            IERC20(token).safeTransfer(msg.sender, amount);
        }

        emit Withdrawn(msg.sender, token, amount);
    }

    /// -----------------------------------------------------------------------
    /// Admin
    /// -----------------------------------------------------------------------

    /// @notice Wires up the Marketplace contract address. Callable exactly
    ///         once by the owner.
    /// @param marketplaceCoreAddress Address of the deployed Marketplace contract.
    function setMarketplace(address marketplaceCoreAddress) public onlyOwner {
        if (marketplaceCore != address(0)) revert MarketplaceAlreadySet();

        marketplaceCore = marketplaceCoreAddress;
        emit MarketplaceSet(marketplaceCoreAddress);
    }

    /// @notice Sets the arbiter address. Callable exactly once by the owner.
    ///         Intended to later point at an ArbiterDAO contract instead of
    ///         a single trusted address.
    /// @param arbiterAddress Address (or contract) granted dispute-resolution rights.
    function setArbiter(address arbiterAddress) public onlyOwner {
        if (arbiter != address(0)) revert ArbiterAlreadySet();

        arbiter = arbiterAddress;
        emit ArbiterSet(arbiterAddress);
    }
}
