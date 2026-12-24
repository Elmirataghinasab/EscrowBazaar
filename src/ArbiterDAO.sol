// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Escrow} from "./Escrow.sol";

/// -----------------------------------------------------------------------
/// Errors
/// -----------------------------------------------------------------------

error OnlyArbiterCanVote();
error NotOwner(address caller);
error OrderAlreadyResolved();
error YouHaveAlreadyVoted();
error InvalidWinnerAddress();
error AlreadyArbiter();
error NotAnArbiter();
error ZeroAddress();
error OrderNotInDispute();
error NotEnoughVotes();

/// @title ArbiterDAO
/// @notice N-of-M multisig-style dispute resolution for Escrow. Replaces a
///         single trusted arbiter address with a small group of arbiters
///         who vote on disputed orders. Once a candidate crosses the vote
///         threshold, this contract calls Escrow.resolveDispute() itself.
/// @dev Deploy this after Escrow, add arbiters via addArbiter(), then call
///      Escrow.setArbiter(address(arbiterDAO)) once from Escrow's owner so
///      Escrow's resolveDispute() only accepts calls from this contract.
///      This is a v1 design: owner-managed membership rather than a fully
///      decentralized governance token, which is a reasonable centralization
///      trade-off to note for a portfolio-scale project.
contract ArbiterDAO {
    /// -----------------------------------------------------------------------
    /// Events
    /// -----------------------------------------------------------------------
    event ArbiterAdded(address indexed arbiter);
    event ArbiterRemoved(address indexed arbiter);
    event VoteCast(uint256 indexed orderId, address indexed arbiter, address indexed winner);
    event DisputeResolved(uint256 indexed orderId, address indexed winner);

    /// -----------------------------------------------------------------------
    /// State
    /// -----------------------------------------------------------------------

    /// @notice The Escrow contract this DAO resolves disputes on behalf of.
    Escrow public immutable ESCROW;

    /// @notice The address that deployed this contract. Only role that can
    ///         add or remove arbiters.
    address public immutable OWNER;

    /// @notice Current size of the arbiter set. Used to compute the live
    ///         vote threshold, since membership can change over time.
    uint256 public totalArbiters;

    /// @notice arbiter => currently a member of the DAO?
    mapping(address => bool) public isArbiter;

    /// @notice orderId => arbiter => has this arbiter already voted on this order?
    mapping(uint256 => mapping(address => bool)) public hasVoted;

    /// @notice orderId => arbiter => the candidate they voted for.
    mapping(uint256 => mapping(address => address)) public voteOf;

    /// @dev orderId => everyone who voted on it, so votes can be recounted
    ///      against the current arbiter set. Grows by one per arbiter at most.
    mapping(uint256 => address[]) private voters;

    /// @notice orderId => has this dispute already been finalized?
    mapping(uint256 => bool) public resolved;

    /// -----------------------------------------------------------------------
    /// Constructor
    /// -----------------------------------------------------------------------

    /// @param _escrow Address of the deployed Escrow contract.
    constructor(address _escrow) {
        ESCROW = Escrow(_escrow);
        OWNER = msg.sender;
    }

    /// -----------------------------------------------------------------------
    /// Modifiers
    /// -----------------------------------------------------------------------

    modifier onlyArbiter(address arbiter) {
        _onlyArbiter(arbiter);
        _;
    }

    function _onlyArbiter(address arbiter) internal view {
        if (!isArbiter[arbiter]) revert OnlyArbiterCanVote();
    }

    modifier onlyOwner() {
        _onlyOwner();
        _;
    }

    function _onlyOwner() internal view {
        if (msg.sender != OWNER) revert NotOwner(msg.sender);
    }

    /// -----------------------------------------------------------------------
    /// Owner actions
    /// -----------------------------------------------------------------------

    /// @notice Grants an address arbiter (voting) rights.
    /// @param arbiter The address to add.
    function addArbiter(address arbiter) public onlyOwner {
        if (arbiter == address(0)) revert ZeroAddress();
        if (isArbiter[arbiter]) revert AlreadyArbiter();
        isArbiter[arbiter] = true;
        totalArbiters++;
        emit ArbiterAdded(arbiter);
    }

    /// @notice Revokes an address's arbiter rights.
    /// @param arbiter The address to remove.
    function removeArbiter(address arbiter) public onlyOwner {
        if (!isArbiter[arbiter]) revert NotAnArbiter();
        isArbiter[arbiter] = false;
        totalArbiters--;
        emit ArbiterRemoved(arbiter);
    }

    /// -----------------------------------------------------------------------
    /// Views
    /// -----------------------------------------------------------------------

    /// @notice Votes a candidate needs to win a dispute right now: 75% of the
    ///         arbiters, rounded up (1 of 1, 2 of 2, 3 of 3, 3 of 4, 4 of 5 ...).
    function threshold() public view returns (uint256) {
        return totalArbiters - (totalArbiters / 4);
    }

    /// @notice Votes a candidate has right now. Only current arbiters count: a
    ///         vote stops counting if its arbiter is removed.
    function voteCount(uint256 orderId, address candidate) public view returns (uint256 count) {
        address[] storage orderVoters = voters[orderId];
        uint256 length = orderVoters.length;
        for (uint256 i = 0; i < length; i++) {
            address voter = orderVoters[i];
            if (isArbiter[voter] && voteOf[orderId][voter] == candidate) count++;
        }
    }

    /// -----------------------------------------------------------------------
    /// Arbiter actions
    /// -----------------------------------------------------------------------

    /// @notice Casts a vote for who should win a disputed Escrow order. Once
    ///         a candidate's vote count crosses the live threshold, this
    ///         contract immediately calls Escrow.resolveDispute() with that
    ///         candidate as the winner.
    /// @dev winner is validated against Escrow's own stored buyer/seller for
    ///      this order before the vote is recorded, so arbiters can't waste
    ///      votes on an address that resolveDispute would reject anyway.
    /// @param orderId The disputed Escrow order being voted on.
    /// @param winner The candidate this arbiter is voting for — must be the
    ///        order's buyer or seller.
    function vote(uint256 orderId, address winner) public onlyArbiter(msg.sender) {
        (address buyer, address seller,,, Escrow.Status status,) = ESCROW.orderIdToDetail(orderId);

        if (resolved[orderId]) revert OrderAlreadyResolved();
        if (status != Escrow.Status.Disputed) revert OrderNotInDispute();
        if (winner != buyer && winner != seller) revert InvalidWinnerAddress();
        if (hasVoted[orderId][msg.sender]) revert YouHaveAlreadyVoted();

        hasVoted[orderId][msg.sender] = true;
        voteOf[orderId][msg.sender] = winner;
        voters[orderId].push(msg.sender);
        emit VoteCast(orderId, msg.sender, winner);

        // Live threshold, not a stored value — recomputed every vote so it
        // always reflects the current arbiter set, even if members were
        // added or removed between votes on this order.
        if (voteCount(orderId, winner) >= threshold()) _resolve(orderId, winner);
    }

    /// @notice Finishes a dispute that already has enough votes. Needed when the
    ///         threshold drops because an arbiter was removed: nobody may be left
    ///         to cast another vote. Callable by anyone, since the votes decide.
    /// @param orderId The disputed Escrow order.
    /// @param winner The candidate that has reached the threshold.
    function finalize(uint256 orderId, address winner) public {
        if (resolved[orderId]) revert OrderAlreadyResolved();
        uint256 votes = voteCount(orderId, winner);
        // With no arbiters the threshold is 0, so zero votes must never win.
        if (votes == 0 || votes < threshold()) revert NotEnoughVotes();
        _resolve(orderId, winner);
    }

    function _resolve(uint256 orderId, address winner) internal {
        resolved[orderId] = true;
        ESCROW.resolveDispute(orderId, winner);
        emit DisputeResolved(orderId, winner);
    }
}
