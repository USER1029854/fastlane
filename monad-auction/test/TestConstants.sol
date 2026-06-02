// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// For any shared test constants (not specific to a protocol's setup)
contract TestConstants {
    // Chain Fork Settings
    uint256 internal constant MONAD_TESTNET_FORK_BLOCK = 8_149_082;

    // SHMONAD
    address internal constant TESTNET_FASTLANE_DEPLOYER = 0x78C5d8DF575098a97A3bD1f8DCCEb22D71F3a474; // fastlane
    // deployer
    address internal constant TESTNET_SHMONAD_ADDRESS = 0x3a98250F98Dd388C211206983453837C8365BDc1; // testnet shMonad

    // TASK MANAGER
    address internal constant TESTNET_TASK_MANAGER_ADDRESS = 0x5277C4c882BA9425E6615955b17Af34030432f27; // testnet task
    // manager
}
