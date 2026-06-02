// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.28;

abstract contract FastLaneAuctionHandlerErrors {
    error RelayPermissionSenderNotOrigin();
    error RelayBidAmountIsZero();
    error RelayNotRepaid(uint256 bidAmount, uint256 actualAmount);
    error RelayCannotBeZero();
    error RelayCannotBeSelf();
    error RelayMustBeSelf();
    error RelayNotActiveValidator();
    error RelayProxyIsTimelocked();
    error RelayInvalidSender();
    error RelayProxyUpdateInvalid();
    error RelayUnapprovedReentrancy();
    error RelayShMonadDepositFailed();
    error RelayTaskSubmissionFailed();
    error RelayTargetBlockNumberExceeded();
    error RelayTxHashesCountIsZero();
    error RelayTxHashMustBeZero();
    error RelayTxHashesCountInvalid();
}
