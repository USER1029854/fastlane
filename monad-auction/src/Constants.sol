// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.28;

uint48 constant COMMIT_DURATION = 60;
uint256 constant PROTOCOL_REVENUE_DENOMINATOR = 10_000;
uint128 constant PROTOCOL_FEE_RATE = 1e17; // 10% shmonad protocol fee
uint128 constant MEV_FEE_RATE = 1000; // 10%
address constant PRECOMPILE_MONAD_STAKING = 0x0000000000000000000000000000000000001000;
