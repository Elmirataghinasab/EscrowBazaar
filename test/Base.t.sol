// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Escrow} from "../src/Escrow.sol";
import {ListingRegistry} from "../src/ListingRegistry.sol";
import {Marketplace} from "../src/Marketplace.sol";
import {ArbiterDAO} from "../src/ArbiterDAO.sol";
import {DAI} from "../src/tokens/DAI.sol";
import {USDC} from "../src/tokens/USDC.sol";
import {NoReturnUSDT} from "./mocks/TestHelpers.sol";

/// Deploys and wires the whole system the same way script/deploy.s.sol does,
/// with a USDT that behaves like mainnet USDT (no return values).
abstract contract BaseTest is Test {
    Escrow escrow;
    ListingRegistry registry;
    Marketplace market;
    ArbiterDAO dao;
    DAI dai;
    USDC usdc;
    NoReturnUSDT usdt;

    address owner = makeAddr("owner");
    address buyer = makeAddr("buyer");
    address seller = makeAddr("seller");
    address stranger = makeAddr("stranger");
    address[] arbiters;

    string constant CID = "ipfs://QmListing";
    uint256 constant ETH_PRICE = 1 ether;
    uint256 constant DAI_PRICE = 250e18;
    uint256 constant USDT_PRICE = 99e6;

    function setUp() public virtual {
        vm.startPrank(owner);
        dai = new DAI(0);
        usdc = new USDC(0);
        usdt = new NoReturnUSDT();
        escrow = new Escrow(address(usdc), address(usdt), address(dai));
        registry = new ListingRegistry();
        market = new Marketplace(address(registry), address(escrow));
        dao = new ArbiterDAO(address(escrow));

        registry.setMarketplace(address(market));
        escrow.setMarketplace(address(market));
        escrow.setArbiter(address(dao));

        for (uint256 i = 0; i < 4; i++) {
            address a = makeAddr(string(abi.encodePacked("arbiter", vm.toString(i))));
            dao.addArbiter(a);
            arbiters.push(a);
        }
        vm.stopPrank();

        vm.deal(buyer, 100 ether);
        deal(address(dai), buyer, 10_000e18);
        usdt.mint(buyer, 10_000e6);

        vm.startPrank(buyer);
        dai.approve(address(escrow), type(uint256).max);
        usdt.approve(address(escrow), type(uint256).max);
        vm.stopPrank();
    }

    // ---------- helpers ----------
    function _list(uint256 price, address token) internal returns (uint256 listingId) {
        vm.prank(seller);
        listingId = registry.createListing(price, token, CID);
    }

    function _buyEth() internal returns (uint256 orderId) {
        uint256 listingId = _list(ETH_PRICE, address(0));
        vm.prank(buyer);
        orderId = market.buy{value: ETH_PRICE}(listingId, ETH_PRICE, address(0), CID);
    }

    function _buyDai() internal returns (uint256 orderId) {
        uint256 listingId = _list(DAI_PRICE, address(dai));
        vm.prank(buyer);
        orderId = market.buy(listingId, DAI_PRICE, address(dai), CID);
    }

    function _status(uint256 orderId) internal view returns (Escrow.Status status) {
        (,,,, status,) = escrow.orderIdToDetail(orderId);
    }
}
