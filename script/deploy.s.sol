// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {ListingRegistry} from "../src/ListingRegistry.sol";
import {Escrow} from "../src/Escrow.sol";
import {Marketplace} from "../src/Marketplace.sol";
import {DAI} from "../src/tokens/DAI.sol";
import {USDC} from "../src/tokens/USDC.sol";
import {USDT} from "../src/tokens/USDT.sol";
import {ArbiterDAO} from "../src/ArbiterDAO.sol";

contract Deploy is Script {
    Escrow public escrow;
    ListingRegistry public listingRegistry;
    Marketplace public marketplace;
    ArbiterDAO public arbiterDao;
    DAI public dai;
    USDC public usdc;
    USDT public usdt;

    function run() public {
        vm.startBroadcast();
        dai = new DAI(1000000 * 10 ** 18);
        usdc = new USDC(1000000 * 10 ** 6);
        usdt = new USDT(1000000 * 10 ** 6);
        escrow = new Escrow(address(usdc), address(usdt), address(dai));
        listingRegistry = new ListingRegistry();
        marketplace = new Marketplace(address(listingRegistry), address(escrow));
        arbiterDao = new ArbiterDAO(address(escrow));

        listingRegistry.setMarketplace(address(marketplace));
        escrow.setMarketplace(address(marketplace));
        escrow.setArbiter(address(arbiterDao));

        vm.stopBroadcast();
    }
}
