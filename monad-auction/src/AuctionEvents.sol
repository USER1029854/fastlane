// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.28;

abstract contract FastLaneAuctionHandlerEvents {
    event RelayWithdrawStuckERC20(address indexed receiver, address indexed token, uint256 amount);
    event RelayWithdrawStuckNativeToken(address indexed receiver, uint256 amount);
    event RelayFeeCollected(address indexed payor, uint64 indexed validatorId, uint256 amount);
    event RelayBidFailed(address indexed searcher, bytes reason);
}
