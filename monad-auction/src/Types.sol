// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.28;

/// @notice Validator Data Struct
/// @dev Subject to BLOCK_TIMELOCK for changes
/// @param proxy Who to pay for this validator
/// @param timeUpdated Last time a change was requested for this validator proxy
/// @param blockOfLastWithdrawal Last time a withdrawal was initiated
struct ValidatorData {
    address proxy;
    uint64 blockOfLastWithdraw;
    bool active;
    uint256 timeUpdated;
}

enum BidType {
    Null,
    TopOfBlock,
    Bundle,
    Request,
    Other
}

struct BidData {
    uint128 amount;
    uint64 blockNumber;
    BidType bidType;
    uint16 bidCount;
    bool executable;
    bool won;
}

interface ISearcherContract {
    function fastLaneCall(address, uint256, bytes calldata) external payable returns (bool, bytes memory);
}
