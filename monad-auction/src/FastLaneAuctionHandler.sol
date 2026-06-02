// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.28;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { SafeTransferLib } from "@solady/utils/SafeTransferLib.sol";
import { SafeCastLib } from "@solady/utils/SafeCastLib.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { IShMonad } from "@fastlane/contracts/shmonad/interfaces/IShMonad.sol";
import { IMonadStaking } from "@fastlane/contracts/shmonad/interfaces/IMonadStaking.sol";

import { FastLaneAuctionHandlerEvents } from "./AuctionEvents.sol";
import { FastLaneAuctionHandlerErrors } from "./AuctionErrors.sol";

import { BidType, BidData, ISearcherContract } from "./Types.sol";

import { COMMIT_DURATION, PRECOMPILE_MONAD_STAKING, PROTOCOL_FEE_RATE } from "./Constants.sol";

using SafeTransferLib for address;
using SafeCastLib for uint256;

contract FastLaneAuctionHandler is FastLaneAuctionHandlerEvents, FastLaneAuctionHandlerErrors, Ownable {
    /// @notice The shMonad contract address
    address public immutable SHMONAD;

    /// @notice The policy ID for the shMonad commitment
    uint64 public immutable POLICY_ID;

    /// @notice Map key is either target block number for ToB or target tx hash for bundle
    mapping(bytes32 => BidData) public bids;

    bytes32 private constant UNLOCKED = bytes32(uint256(1));

    bytes32 private lock = UNLOCKED;

    constructor(address _shMonad) Ownable(msg.sender) {
        require(_shMonad != address(0), RelayCannotBeZero());

        SHMONAD = _shMonad;

        (uint64 policyID) = IShMonad(_shMonad).createPolicy(COMMIT_DURATION);
        POLICY_ID = policyID;
    }

    /// @notice Submits a flash bid
    /// @dev Will revert if: already won, minimum bid not respected, or not from EOA
    /// @param bidAmount Amount committed to be repaid
    /// @param txHashes Target Transaction hashes
    /// @param targetBlockNumber Target block number
    /// @param executeOnLoss If true, execute even if searcher lost auction
    /// @param payBidOnFail bid paid through committed shmon
    /// @param searcherToAddress Searcher contract address to be called on its `fastLaneCall` function
    /// @param searcherCallData callData to be passed to
    /// `_searcherToAddress.fastLaneCall(_bidAmount,msg.sender,callData)`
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
        payable
        nonReentrant
    {
        require(targetBlockNumber >= block.number, RelayTargetBlockNumberExceeded());
        require(bidAmount > 0, RelayBidAmountIsZero());

        BidData memory _bid = _getValidatedBid(bidAmount, txHashes, executeOnLoss);

        if (_bid.executable) {
            try this.bidWrapper{ value: msg.value }(
                msg.sender, bidAmount, payBidOnFail, searcherToAddress, searcherCallData
            ) {
                _markResult(_bid, bidAmount, txHashes, true);
            } catch (bytes memory reason) {
                emit RelayBidFailed(msg.sender, reason);
                _markResult(_bid, bidAmount, txHashes, false);
                if (msg.value > 0) msg.sender.safeTransferETH(msg.value);
            }
        } else {
            _markResult(_bid, bidAmount, txHashes, false);
            if (msg.value > 0) msg.sender.safeTransferETH(msg.value);
        }
    }

    function bidWrapper(
        address msgSender,
        uint256 bidAmount, // Value commited to be paid at the end of execution
        bool payBidOnFail,
        address searcherToAddress,
        bytes calldata searcherCallData
    )
        external
        payable
    {
        // This is meant to be called inside of a try/catch by address(this)
        require(msg.sender == address(this), RelayMustBeSelf());

        // Store the current balance, excluding msg.value, and store the gas left
        uint256 _balanceBefore = address(this).balance - msg.value;

        // Call the searcher's contract (see searcher_contract.sol for example of call receiver)
        // And forward msg.value
        (bool _success, bytes memory _retData) = ISearcherContract(searcherToAddress).fastLaneCall{ value: msg.value }(
            msgSender, bidAmount, searcherCallData
        );

        // if searcher failed and payBidOnFail is false, revert
        if (!_success && !payBidOnFail) {
            assembly {
                revert(
                    // Start of revert data bytes. The 0x20 offset is always the same.
                    add(_retData, 0x20),
                    // Length of revert data.
                    mload(_retData)
                )
            }
        }

        // Verify that the searcher paid the amount they bid & emit the event
        uint256 _bidReceived = address(this).balance - _balanceBefore;
        if (_bidReceived > bidAmount) {
            // overpaid, refund the surplus to the searcher
            msgSender.safeTransferETH(_bidReceived - bidAmount);
            _bidReceived = bidAmount;
        }

        // bidReceived is less than or equal to bidAmount
        _payValidator(msgSender, bidAmount, _bidReceived, payBidOnFail);
    }

    receive() external payable { }

    fallback() external payable { }

    /**
     * |
     * |    Internal Bid Helper Functions  |
     * |__________________________________
     */
    function _payValidator(address _msgSender, uint256 _bidAmount, uint256 _bidReceived, bool _payBidOnFail) internal {
        if (_payBidOnFail && _bidReceived < _bidAmount) {
            IShMonad(SHMONAD)
                .agentWithdrawFromCommitted(POLICY_ID, _msgSender, address(this), _bidAmount - _bidReceived, 0, true);
            _bidReceived = _bidAmount;
        }

        require(_bidReceived == _bidAmount, RelayNotRepaid(_bidAmount, _bidReceived));

        uint64 validatorId = IMonadStaking(PRECOMPILE_MONAD_STAKING).getProposerValId();
        // Send full reward through shmonad; protocol fee taken inside shmonad and MEV rewards are handled there.
        try IShMonad(SHMONAD).sendValidatorRewards{ value: _bidAmount }(validatorId, PROTOCOL_FEE_RATE) { }
        catch {
            SafeTransferLib.safeTransferETH(block.coinbase, _bidAmount);
        }
        emit RelayFeeCollected(_msgSender, validatorId, _bidAmount);
    }

    /// @notice Validates incoming bid
    /// @dev validates whether bid is for top of block or a bundler.
    /// @param bidAmount Amount committed to be repaid
    /// @param txHashes Target Transaction hashes
    /// @param executeOnLoss If true, execute even if searcher lost auction
    function _getValidatedBid(
        uint256 bidAmount,
        bytes32[] calldata txHashes,
        bool executeOnLoss
    )
        internal
        returns (BidData memory)
    {
        uint256 _txHashesCount = txHashes.length;
        require(_txHashesCount > 0, RelayTxHashesCountIsZero());

        // For first version, the last tx hash must be the zero hash
        // Subject to change in future versions
        require(txHashes[_txHashesCount - 1] == bytes32(0), RelayTxHashMustBeZero());

        uint128 bidAmount128 = (bidAmount).toUint128();

        // top of block
        if (_txHashesCount == 1) {
            // Get the existing top bid (if one exists)
            bytes32 _bidKey = keccak256(abi.encode(BidType.TopOfBlock, block.number));

            BidData memory _existingBid = bids[_bidKey];

            // Check if this is the highest
            if (_existingBid.bidCount == 0) {
                return BidData({
                    amount: bidAmount128,
                    blockNumber: uint64(block.number),
                    bidType: BidType.TopOfBlock,
                    bidCount: 0,
                    executable: true,
                    won: false
                });

                // Check the existing bid
            } else {
                return BidData({
                    amount: bidAmount128,
                    blockNumber: uint64(block.number),
                    bidType: BidType.TopOfBlock,
                    bidCount: _existingBid.bidCount,
                    executable: !_existingBid.won || executeOnLoss,
                    won: _existingBid.won
                });
            }
            // backrun bundle
        } else if (_txHashesCount == 2) {
            BidData memory _bid = BidData({
                amount: bidAmount128,
                blockNumber: uint64(block.number),
                bidType: BidType.Bundle,
                bidCount: 0,
                executable: true,
                won: false
            });

            for (uint256 i; i < _txHashesCount - 1; i++) {
                bytes32 _txHash = txHashes[i];

                BidData memory _existingBid = bids[_txHash];

                if (_existingBid.bidCount == 0) continue;

                // Determine if this is executable
                if (!_bid.won && _existingBid.won) {
                    _bid.won = true;
                    _bid.executable = executeOnLoss;
                }
            }

            return _bid;
        } else {
            revert RelayTxHashesCountInvalid();

            // Will add future orderings in a later version
        }
    }

    function _markResult(BidData memory bid, uint256 bidAmount, bytes32[] calldata txHashes, bool success) internal {
        if (bid.bidType == BidType.TopOfBlock) {
            // Get the bid key
            bytes32 _bidKey = keccak256(abi.encode(BidType.TopOfBlock, block.number));
            BidData memory _existingBid = bids[_bidKey];

            // only update the existing bid if nobody won yet
            if (!_existingBid.won) {
                _existingBid = bid;
                _existingBid.won = success;
            }
            _existingBid.bidCount += 1;

            // Store the updated bid data
            bids[_bidKey] = _existingBid;
        } else {
            uint256 _txHashesCount = txHashes.length;

            for (uint256 i; i < _txHashesCount - 1; i++) {
                bytes32 _txHash = txHashes[i];

                BidData memory _existingBid = bids[_txHash];

                // only update the existing bid if nobody won yet
                if (!_existingBid.won) {
                    _existingBid = bid;
                    _existingBid.won = success;
                }

                _existingBid.bidCount += 1;

                // Store the updated bid data
                bids[_txHash] = _existingBid;
            }
        }

        bid.won = success;
    }

    /**
     * |
     * |             Maintenance           |
     * |__________________________________
     */

    /// @notice Syncs stuck monad to calling validator
    /// @dev In the event something went really wrong / vuln report
    function withdrawStuckNativeToken() external onlyOwner nonReentrant {
        uint256 _currentBalance = address(this).balance;

        if (_currentBalance > 0) {
            msg.sender.safeTransferETH(_currentBalance);
            emit RelayWithdrawStuckNativeToken(msg.sender, _currentBalance);
        }
    }

    /// @notice Withdraws stuck ERC20
    /// @dev In the event people send ERC20 instead of MON we can send them back
    /// @param _tokenAddress Address of the stuck token
    function withdrawStuckERC20(address _tokenAddress) external onlyOwner nonReentrant {
        uint256 oopsTokenBalance = IERC20(_tokenAddress).balanceOf(address(this));

        if (oopsTokenBalance > 0) {
            SafeTransferLib.safeTransfer(_tokenAddress, msg.sender, oopsTokenBalance);
            emit RelayWithdrawStuckERC20(msg.sender, _tokenAddress, oopsTokenBalance);
        }
    }

    /**
     * |
     * |             Modifiers             |
     * |__________________________________
     */
    modifier nonReentrant() {
        require(lock == UNLOCKED, RelayUnapprovedReentrancy());

        lock = bytes32(uint256(uint160(address(msg.sender))));
        _;
        lock = UNLOCKED;
    }
}
