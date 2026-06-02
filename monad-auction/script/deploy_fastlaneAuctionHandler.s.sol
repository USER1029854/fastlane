// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.28;

import "forge-std/Test.sol";

import { FastLaneAuctionHandler } from "src/FastLaneAuctionHandler.sol";

contract DeployFastLaneAuctionHandlerScript is Test {
    function run() external {
        console.log("\n=== DEPLOYING FastLane Auction Handler ===\n");

        address deployer = tx.origin;

        console.log("Deployer address: \t\t\t\t", deployer);

        address shMonad;

        if (vm.envBool("IS_TESTNET")) {
            shMonad = vm.envAddress("SHMONAD_ADDRESS_TESTNET");
        } else {
            shMonad = vm.envAddress("SHMONAD_ADDRESS_MAINNET");
        }

        require(shMonad != address(0), "SHMONAD_ADDRESS is not set");

        console.log("Using SHMONAD deployed at: \t\t\t", shMonad);
        console.log("\n");

        console.log("Deploying from deployer Account...");

        vm.startBroadcast(deployer);

        //  constructor(address shMonad)
        FastLaneAuctionHandler fastLaneAuctionHandler = new FastLaneAuctionHandler(shMonad);

        vm.stopBroadcast();

        console.log("Contracts deployed by deployer:");
        console.log("FastLane Auction Handler: \t\t", address(fastLaneAuctionHandler));
        console.log("\n");
    }
}
