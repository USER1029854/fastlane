//SPDX-License-Identifier: BUSL-1.1
pragma solidity >=0.8.28 <0.9.0;

import { MockMonadStakingPrecompile } from "@fastlane/contracts/shmonad/mocks/MockMonadStakingPrecompile.sol";

/// @notice Minimal mock of the ShMonad contract used for unit tests.
/// - createPolicy: returns incremental policy IDs
/// - sendValidatorRewards: forwards feeRate share of msg.value to validator auth address
/// - agentWithdrawFromCommitted: reverts by default (no backing state in this mock)
contract MockShMonad {
    MockMonadStakingPrecompile public stakingPrecompile;

    constructor(address _stakingPrecompile) {
        stakingPrecompile = MockMonadStakingPrecompile(_stakingPrecompile);
    }

    uint64 private _nextPolicyId;

    function createPolicy(uint48) external returns (uint64 policyID) {
        policyID = ++_nextPolicyId;
    }

    function sendValidatorRewards(uint64 validatorId, uint256) external payable {
        // transfer to coinbase
        bool success = stakingPrecompile.externalReward{ value: msg.value }(validatorId);
        require(success, "Failed to transfer validator rewards to coinbase");
    }

    function agentWithdrawFromCommitted(uint64, address, address to, uint256 amount, uint256, bool) external {
        // transfer to to address
        (bool success,) = payable(to).call{ value: amount }("");
        require(success, "Failed to transfer funds to to address");
    }
}
