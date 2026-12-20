// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {DAI} from "../src/tokens/DAI.sol";
import {
    ListingRegistry,
    ZeroPrice,
    NotSeller,
    NotMarketplace,
    ListingNotActive,
    ListingDoesNotExist,
    EmptyIpfsCID
} from "../src/ListingRegistry.sol";

contract ListingRegistryTest is Test {
    ListingRegistry public registry;
    DAI public dai;

    address public seller = address(0x1);
    address public marketplace = address(0x2);
    address public randomUser = address(0x3);

    function setUp() public {
        registry = new ListingRegistry();
        dai = new DAI(1000000 * 10 ** 18);
        registry.setMarketplace(marketplace);
    }

    function test_CreateListing_StoresCorrectData() public {
        vm.prank(seller);
        registry.createListing(100, address(dai), "12345");
        ListingRegistry.Data memory listing = registry.getListing(0);
        assertEq(listing.price, 100);
        assertEq(listing.tokenAddress, address(dai));
        assertEq(listing.ipfsCid, "12345");
    }

    function test_CreateListing_RevertsOnZeroPrice() public {
        vm.expectRevert(ZeroPrice.selector);
        vm.prank(seller);
        registry.createListing(0, address(dai), "12345");
    }

    function test_CancelListing_RevertsIfNotSeller() public {
        vm.prank(seller);
        registry.createListing(100, address(dai), "12345");
        vm.expectRevert(NotSeller.selector);
        vm.prank(randomUser);
        registry.cancelListing(0);
    }

    function test_SetStatus_RevertsIfNotMarketplace() public {
        vm.prank(seller);
        registry.createListing(100, address(dai), "12345");
        vm.expectPartialRevert(NotMarketplace.selector);
        vm.prank(randomUser);
        registry.setStatus(0, ListingRegistry.Status.Sold);
    }

    function test_UpdateListing_RevertsIfNotActive() public {
        vm.prank(seller);
        registry.createListing(100, address(dai), "12345");
        vm.prank(marketplace);
        registry.setStatus(0, ListingRegistry.Status.Sold);
        vm.expectRevert(ListingNotActive.selector);
        vm.prank(seller);
        registry.updateListing(0, 200, "67890");
    }

    function test_GetListing_RevertsIfNotExists() public {
        vm.expectRevert(ListingDoesNotExist.selector);
        registry.getListing(0);
    }

    function test_CreateListing_RevertsOnEmptyCid() public {
        vm.prank(seller);
        vm.expectRevert(EmptyIpfsCID.selector);
        registry.createListing(100, address(dai), "");
    }

    function test_UpdateListing_RevertsOnEmptyCid() public {
        vm.prank(seller);
        registry.createListing(100, address(dai), "12345");
        vm.prank(seller);
        vm.expectRevert(EmptyIpfsCID.selector);
        registry.updateListing(0, 200, "");
    }

    function test_UpdateListing_ChangesPriceAndCid() public {
        vm.prank(seller);
        registry.createListing(100, address(dai), "12345");
        vm.prank(seller);
        registry.updateListing(0, 200, "67890");
        ListingRegistry.Data memory d = registry.getListing(0);
        assertEq(d.price, 200);
        assertEq(d.ipfsCid, "67890");
    }

    function test_CancelListing() public {
        vm.prank(seller);
        registry.createListing(100, address(dai), "12345");
        vm.prank(seller);
        registry.cancelListing(0);
        assertEq(uint8(registry.getListing(0).status), uint8(ListingRegistry.Status.Cancelled));
    }
}
