// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import "forge-std/Test.sol";
import { VmSafe } from "forge-std/Vm.sol";
import { Test } from "forge-std/Test.sol";
import { IShMonad } from "@fastlane/contracts/shmonad/interfaces/IShMonad.sol";

// Other local imports
import { TestConstants } from "./TestConstants.sol";
import { FastLaneAuctionHandler } from "src/FastLaneAuctionHandler.sol";



contract BaseTest is TestConstants, Test
{
    uint256 constant SCALE = 1e18;
    address internal user = makeAddr("User");
    address deployer = TESTNET_FASTLANE_DEPLOYER; // owner
    address shMonad = TESTNET_SHMONAD_ADDRESS;
    address taskManager = TESTNET_TASK_MANAGER_ADDRESS;

    // Network configuration
    string internal networkRpcUrl = "MONAD_TESTNET_RPC_URL";
    uint256 internal forkBlock = MONAD_TESTNET_FORK_BLOCK;

    function setUp() public virtual {
        _configureNetwork();

        if (forkBlock != 0) {
            vm.createSelectFork(vm.envString(networkRpcUrl), forkBlock);
        } else {
            vm.createSelectFork(vm.envString(networkRpcUrl));
        }
    }

    // Virtual function to configure network - can be overridden by test contracts
    function _configureNetwork() internal virtual {
        // Default configuration is mainnet
        networkRpcUrl = "MONAD_TESTNET_RPC_URL";
        forkBlock = 0; // 0 means latest block
    }
}
