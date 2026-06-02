// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.28;

import { ValidatorData, BidType, BidData } from "../Types.sol";

interface IFastLaneAuctionHandler {
    // Events from AuctionEvents.sol
    event RelayFeeCollected(address indexed payor, uint64 indexed validatorId, uint256 amount);
    event RelayWithdrawStuckERC20(address indexed receiver, address indexed token, uint256 amount);
    event RelayWithdrawStuckNativeToken(address indexed receiver, uint256 amount);

    // State variables
    function bids(bytes32) external view returns (BidData memory);

    // Main functions
    function flashExecutionBid(
        uint256 bidAmount,
        bytes32[] calldata txHashes,
        uint256 targetBlockNumber,
        bool executeOnLoss,
        bool payBidOnFail,
        address searcherToAddress,
        bytes calldata searcherCallData
    )
        external
        payable;

    function bidWrapper(
        address msgSender,
        uint256 bidAmount,
        bool payBidOnFail,
        address searcherToAddress,
        bytes calldata searcherCallData
    )
        external
        payable;

    // Maintenance functions
    function withdrawStuckNativeToken() external;
    function withdrawStuckERC20(address _tokenAddress) external;
}
