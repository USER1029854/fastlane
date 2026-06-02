// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import "forge-std/Test.sol";

import { BaseTest } from "./BaseTest.t.sol";
import { FastLaneAuctionHandler } from "../src/FastLaneAuctionHandler.sol";
import { FastLaneAuctionHandlerEvents } from "../src/AuctionEvents.sol";
import { FastLaneAuctionHandlerErrors } from "../src/AuctionErrors.sol";
import { BidType } from "../src/Types.sol";
import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { MockMonadStakingPrecompile } from "@fastlane/contracts/shmonad/mocks/MockMonadStakingPrecompile.sol";
import { IMonadStaking } from "@fastlane/contracts/shmonad/interfaces/IMonadStaking.sol";
import { MockShMonad } from "../src/mocks/MockShMonad.sol";
import { STAKING } from "@fastlane/contracts/shmonad/Constants.sol";
contract MockSearcherContract {
    bool public shouldFail;

    
    constructor(bool _shouldFail) {
        shouldFail = _shouldFail;
    }
    
    function fastLaneCall(address sender, uint256 bidAmount, bytes calldata data) external payable returns (bool, bytes memory) {
        if (shouldFail) {
            return (false, bytes("Mock searcher failed"));
        }
        
        // Pay back the bid amount to simulate a successful execution
        if (bidAmount > 0) {
            (bool success,) = payable(msg.sender).call{value: bidAmount}("");
            require(success, "Transfer failed");
        }
        
        return (true, abi.encode("Mock searcher succeeded"));
    }

    receive() external payable {}
}

contract SpySearcherContract {
    bool public wasCalled;
    bool public shouldRepay;
    uint256 public lastBidAmount;

    constructor(bool _shouldRepay) {
        shouldRepay = _shouldRepay;
    }

    function fastLaneCall(address, uint256 bidAmount, bytes calldata) external payable returns (bool, bytes memory) {
        wasCalled = true;
        lastBidAmount = bidAmount;

        if (shouldRepay && bidAmount > 0) {
            (bool success,) = payable(msg.sender).call{ value: bidAmount }("");
            require(success, "Spy repayment failed");
        }

        return (true, bytes("Spy searcher executed"));
    }

    receive() external payable {}
}

contract PartialRepaySearcherContract {
    uint256 public repayAmount;

    constructor(uint256 _repayAmount) {
        repayAmount = _repayAmount;
    }

    function fastLaneCall(address, uint256, bytes calldata) external payable returns (bool, bytes memory) {
        if (repayAmount > 0) {
            (bool success,) = payable(msg.sender).call{ value: repayAmount }("");
            require(success, "Partial repay failed");
        }

        return (true, bytes("Partial repay searcher executed"));
    }

    receive() external payable {}
}

contract TestERC20 is ERC20 {
    constructor() ERC20("MockToken", "MOCK") { }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract FastLaneAuctionHandlerTest is BaseTest, FastLaneAuctionHandlerEvents {
    address public constant STAKING_ADDRESS = 0x0000000000000000000000000000000000001000;
    FastLaneAuctionHandler public handler;
    address public searcher;
    // Removed: dedicated validator/mockERC20 state; tests use local addresses
    MockSearcherContract public mockContract;
    MockSearcherContract public failingMockContract;
    // IMonadStaking public stakingContract;
    MockShMonad public mockShMonad;

    function setUp() public override {
        super.setUp();
        
        // Create test addresses
        searcher = makeAddr("searcher");
        // stakingContract = new IMonadStaking();
        
        // Deploy mock shMonad and install mock Monad Staking precompile code at the precompile address
        mockShMonad = new MockShMonad(STAKING_ADDRESS);
        {
            MockMonadStakingPrecompile impl = new MockMonadStakingPrecompile();
            bytes memory runtime = address(impl).code;
            vm.etch(STAKING_ADDRESS, runtime);
        }

        // Deploy the actual FastLaneAuctionHandler with mock shMonad
        vm.startPrank(deployer);
        handler = new FastLaneAuctionHandler(address(mockShMonad));
        vm.stopPrank();
        
        // Deploy mock searcher contracts
        mockContract = new MockSearcherContract(false); // Will succeed
        failingMockContract = new MockSearcherContract(true); // Will fail
        
        // Fund accounts
        vm.deal(searcher, 100 ether);
        vm.deal(address(mockContract), 10 ether);
        vm.deal(address(failingMockContract), 10 ether);
        // Prefund mock shMonad to satisfy agentWithdrawFromCommitted during payBidOnFail tests
        vm.deal(address(mockShMonad), 1_000 ether);
        
        // No persistent validator balance tracking needed

    }

    function _registerValidator(address auth) internal returns (uint64 valId) {
        // Register a validator ID for the given coinbase
        valId = MockMonadStakingPrecompile(STAKING_ADDRESS).registerValidator(auth);
        // Self-delegate to join the validator set so externalReward succeeds
        vm.deal(auth, 1 ether);
        vm.prank(auth);
        STAKING.delegate{ value: 1 ether }(valId);
        // Advance epoch to activate delegated stake
        MockMonadStakingPrecompile(STAKING_ADDRESS).harnessSyscallOnEpochChange(false);
    }
    
    function testMaintenanceFunctions() public {
        // Set up excess ETH in contract
        vm.deal(address(handler), 10 ether);
        
        // Test that maintenance functions work for active validators
        vm.startPrank(deployer, deployer);
        uint256 balanceBefore = address(deployer).balance;
        handler.withdrawStuckNativeToken();
        uint256 balanceAfter = address(deployer).balance;
        
        // The validator should receive the excess ETH
        assertGt(balanceAfter, balanceBefore, "Deployer should receive excess ETH");
        vm.stopPrank();
    }
    
    function testFlashExecutionBid() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;
        
        vm.prank(searcher, searcher);
        
        // Test top of block bid: one zero tx hash sentinel
        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);
        
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
        
        // Verify that the test validator received the validator share via shMonad
        // Claim rewards to realize payment to the validator
        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        // MockShMonad routes full amount via externalReward; feeRate not applied in mock
        assertEq(receivedAmount, 1 ether, "Validator should receive full bid amount via claimRewards");
    }
    
    function testFlashExecutionBidWithTransactionHashes() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;
        
        vm.prank(searcher, searcher);
        
        // Test backrun bundle: first is target tx hash, second is zero sentinel
        bytes32[] memory txHashes = new bytes32[](2);
        txHashes[0] = keccak256("test_tx_hash");
        txHashes[1] = bytes32(0);
        
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
        
        // Verify that the test validator received the validator share via shMonad
        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        assertEq(receivedAmount, 1 ether, "Validator should receive full bid amount via claimRewards");
        
        // Verify bid was recorded
        (uint128 amount, uint64 blockNumber, , uint16 bidCount, , ) = handler.bids(txHashes[0]);
        assertEq(amount, 1 ether, "Bid should be recorded with the correct amount");
    }
    
    function testSearcherContractFailure() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;
        
        vm.prank(searcher, searcher);
        
        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);
        
        // Test with failing searcher contract
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(failingMockContract),
            ""
        );
        
        // The bid should fail but not revert the transaction
        // Since payBidOnFail is false, no external reward is credited
        vm.prank(testValidator);
        bool success = STAKING.claimRewards(valId);
        assertTrue(success, "claimRewards should succeed even if no rewards");
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        assertEq(receivedAmount, 0, "Validator should not receive payment when searcher fails");
    }
    
    function testPayBidOnFail() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;

        vm.prank(searcher, searcher);

        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);

        // With payBidOnFail true, the handler should pull the shortfall via shMonad and still pay
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            true,
            address(failingMockContract),
            ""
        );

        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        assertEq(receivedAmount, 1 ether, "Validator should be paid full bid via claimRewards on fail when payBidOnFail");
    }
    
    // Removed testOnlyEOAModifier since we removed the onlyEOA modifier
    
    function testReceiveAndFallback() public {
        // Test that the contract can receive ETH
        uint256 balanceBefore = address(handler).balance;
        
        vm.deal(address(this), 1 ether);
        (bool success,) = address(handler).call{value: 1 ether}("");
        
        assertTrue(success, "Contract should receive ETH");
        assertEq(address(handler).balance, balanceBefore + 1 ether, "Contract balance should increase");
    }
    
    function testEventEmissions() public {
        // Test that events are properly emitted from AuctionEvents.sol
        
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        vm.prank(searcher, searcher);
        
        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);
        
        // Expect the RelayFeeCollected event to be emitted (only payor is indexed)
        vm.expectEmit(true, false, false, true);
        emit RelayFeeCollected(searcher, valId, 1 ether);
        
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
    }
    
    function testDirectValidatorPayment() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;
        
        vm.prank(searcher, searcher);
        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);
        
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
        
        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        assertEq(receivedAmount, 1 ether, "Validator should receive full bid amount via claimRewards");
    }
    
    function testBidValidation() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;
        
        vm.prank(searcher, searcher);
        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);
        
        // Test with valid bid
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
        
        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        assertEq(receivedAmount, 1 ether, "Validator should receive full bid amount via claimRewards");
        
        // Test with invalid target block number (should revert)
        vm.prank(searcher, searcher);
        vm.expectRevert(); // Should revert with RelayTargetBlockNumberExceeded
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number - 1, // Invalid: target block in the past
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
        
        // Test with zero bid amount (should revert)
        vm.prank(searcher, searcher);
        vm.expectRevert(); // Should revert with RelayBidAmountIsZero
        handler.flashExecutionBid{value: 1 ether}(
            0, // Invalid: zero bid amount
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
    }
    
    function testBidDataStorage() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        uint256 balanceBefore = testValidator.balance;
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;
        
        vm.prank(searcher, searcher);
        bytes32[] memory txHashes = new bytes32[](2);
        txHashes[0] = keccak256("test_tx_hash");
        txHashes[1] = bytes32(0);
        uint256 bidAmount = 10 ether;

        handler.flashExecutionBid{value: 1 ether}(
            bidAmount,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
        
        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        assertEq(receivedAmount, bidAmount, "Validator should receive full bid amount via claimRewards");
        
        // Verify bid data was stored
        (uint128 amount, uint64 blockNumber, , uint16 bidCount, , ) = handler.bids(txHashes[0]);
        assertGt(amount, 0, "Bid amount should be stored");
        assertEq(blockNumber, block.number, "Block number should match");
        assertGt(bidCount, 0, "Bid count should be greater than 0");
    }
    
    function testTopOfBlockBid() public {
        // Set a specific address as the block producer (coinbase) and register as validator
        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        
        // Get initial balance of the test validator
        uint256 initialValidatorBalance = testValidator.balance;
        
        vm.prank(searcher, searcher);
        bytes32[] memory txHashes = new bytes32[](1); // ToB sentinel array
        txHashes[0] = bytes32(0);
        
        handler.flashExecutionBid{value: 1 ether}(
            1 ether,
            txHashes,
            block.number + 1, // targetBlockNumber
            false, // executeOnLoss
            false, // payBidOnFail
            address(mockContract),
            ""
        );
        
        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 finalValidatorBalance = testValidator.balance;
        uint256 receivedAmount = finalValidatorBalance - initialValidatorBalance;
        assertEq(receivedAmount, 1 ether, "Validator should receive full bid amount via claimRewards");
        
        // Verify top of block bid was stored
        bytes32 bidKey = keccak256(abi.encode(BidType.TopOfBlock, block.number));
        (uint128 amount, uint64 blockNumber, , uint16 bidCount, , ) = handler.bids(bidKey);
        assertGt(amount, 0, "Top of block bid amount should be stored");
        assertEq(blockNumber, block.number, "Block number should match");
        assertGt(bidCount, 0, "Bid count should be greater than 0");
    }

    function testTopOfBlockSecondBidRefundsWhenWinnerExists() public {
        vm.txGasPrice(0);

        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);

        vm.prank(searcher);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(mockContract),
            ""
        );

        bytes32 bidKey = keccak256(abi.encode(BidType.TopOfBlock, block.number));
        (, , , uint16 initialBidCount, , bool initialWon) = handler.bids(bidKey);
        assertTrue(initialWon, "First bid should record a win");
        assertGt(initialBidCount, 0, "First bid should set a positive count");

        SpySearcherContract spy = new SpySearcherContract(true);
        vm.deal(address(spy), 1 ether);

        uint256 searcherBalanceBefore = searcher.balance;

        vm.prank(searcher);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(spy),
            ""
        );

        assertFalse(spy.wasCalled(), "Should not call searcher when top bid already won");
        assertEq(searcher.balance, searcherBalanceBefore, "Searcher should be refunded if execution skips");

        (, , , uint16 finalBidCount, , bool finalWon) = handler.bids(bidKey);
        assertEq(finalBidCount, initialBidCount + 1, "Bid count should increment");
        assertTrue(finalWon, "Existing winning bid should remain recorded as won");
    }

    function testExecuteOnLossTriggersSearcherAfterWin() public {
        vm.txGasPrice(0);

        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);

        vm.prank(searcher);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(mockContract),
            ""
        );

        // Realize first bid so the next claim only captures the second
        vm.prank(testValidator);
        STAKING.claimRewards(valId);

        SpySearcherContract spy = new SpySearcherContract(true);
        vm.deal(address(spy), 1 ether);

        bytes32 bidKey = keccak256(abi.encode(BidType.TopOfBlock, block.number));
        (, , , uint16 preBidCount, , bool preWon) = handler.bids(bidKey);
        assertTrue(preWon, "First bid should have won before execute-on-loss");

        uint256 validatorBalanceBefore = testValidator.balance;

        vm.prank(searcher);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            true,
            false,
            address(spy),
            ""
        );

        assertTrue(spy.wasCalled(), "Searcher should be invoked when executeOnLoss is true");

        vm.prank(testValidator);
        STAKING.claimRewards(valId);
        uint256 validatorBalanceAfter = testValidator.balance;
        assertEq(validatorBalanceAfter - validatorBalanceBefore, 1 ether, "Validator should still receive full bid via claimRewards");

        (, , , uint16 bidCount, , bool won) = handler.bids(bidKey);
        assertEq(bidCount, preBidCount + 1, "Execute-on-loss attempt should bump bid count");
        assertTrue(won, "Winning status should remain true");
    }

    function testFlashExecutionBidMarksFailureOnPartialRepay() public {
        vm.txGasPrice(0);

        address testValidator = makeAddr("testValidator");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);
        PartialRepaySearcherContract partialSearcher = new PartialRepaySearcherContract(0.05 ether);
        vm.deal(address(partialSearcher), 1 ether);

        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = bytes32(0);

        uint256 validatorBalanceBefore = testValidator.balance;
        uint256 searcherBalanceBefore = searcher.balance;

        vm.prank(searcher);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(partialSearcher),
            ""
        );

        assertEq(testValidator.balance, validatorBalanceBefore, "Validator should not receive funds on partial repay");
        assertEq(searcher.balance, searcherBalanceBefore, "Searcher should receive refund on failure");

        bytes32 bidKey = keccak256(abi.encode(BidType.TopOfBlock, block.number));
        (, , , uint16 bidCount, , bool won) = handler.bids(bidKey);
        assertFalse(won, "Bid should be recorded as failed");
        assertGt(bidCount, 0, "Failure should still increment bid count");
    }

    function testBidWrapperOnlyCallableBySelf() public {
        vm.expectRevert(abi.encodeWithSignature("RelayMustBeSelf()"));
        handler.bidWrapper(searcher, 1 ether, false, address(mockContract), "");
    }

    function testNonOwnerCannotWithdrawNativeToken() public {
        vm.deal(address(handler), 1 ether);

        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", searcher));
        vm.prank(searcher);
        handler.withdrawStuckNativeToken();
    }

    function testWithdrawStuckERC20() public {
        TestERC20 token = new TestERC20();
        token.mint(address(handler), 1_000 ether);

        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", searcher));
        vm.prank(searcher);
        handler.withdrawStuckERC20(address(token));

        vm.startPrank(deployer, deployer);
        handler.withdrawStuckERC20(address(token));
        vm.stopPrank();

        assertEq(token.balanceOf(deployer), 1_000 ether, "Owner should receive the withdrawn tokens");
        assertEq(token.balanceOf(address(handler)), 0, "Handler should no longer hold the ERC20");
    }

    // -------------------------------
    // Invalid txHashes shape tests
    // -------------------------------

    function testBackrunZeroInFirstPositionReverts() public {
        address testValidator = makeAddr("testValidatorWrong1");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        bytes32[] memory txHashes = new bytes32[](2);
        txHashes[0] = bytes32(0); // wrong: zero must be last
        txHashes[1] = keccak256("tx1");

        vm.prank(searcher, searcher);
        vm.expectRevert(FastLaneAuctionHandlerErrors.RelayTxHashMustBeZero.selector);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(mockContract),
            ""
        );
    }

    function testBackrunNoZeroSentinelReverts() public {
        address testValidator = makeAddr("testValidatorWrong2");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        bytes32[] memory txHashes = new bytes32[](2);
        txHashes[0] = keccak256("tx1");
        txHashes[1] = keccak256("tx2"); // wrong: last must be zero

        vm.prank(searcher, searcher);
        vm.expectRevert(FastLaneAuctionHandlerErrors.RelayTxHashMustBeZero.selector);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(mockContract),
            ""
        );
    }

    function testBackrunZeroNotLastRevertsEvenWithExecuteOnLoss() public {
        address testValidator = makeAddr("testValidatorWrong3");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        bytes32[] memory txHashes = new bytes32[](2);
        txHashes[0] = bytes32(0); // wrong placement
        txHashes[1] = keccak256("tx1");

        vm.prank(searcher, searcher);
        vm.expectRevert(FastLaneAuctionHandlerErrors.RelayTxHashMustBeZero.selector);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            true, // executeOnLoss shouldn't matter
            false,
            address(mockContract),
            ""
        );
    }

    function testNoTxHashesProvidedReverts() public {
        address testValidator = makeAddr("testValidatorZeroLen");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        bytes32[] memory txHashes = new bytes32[](0);

        vm.prank(searcher, searcher);
        vm.expectRevert(FastLaneAuctionHandlerErrors.RelayTxHashesCountIsZero.selector);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(mockContract),
            ""
        );
    }

    function testTxHashesLengthThreeReverts() public {
        address testValidator = makeAddr("testValidatorLen3");
        vm.coinbase(testValidator);
        uint64 valId = _registerValidator(testValidator);

        bytes32[] memory txHashes = new bytes32[](3);
        // Use a valid zero sentinel in the last position so we hit the length check
        txHashes[0] = keccak256("tx1");
        txHashes[1] = keccak256("tx2");
        txHashes[2] = bytes32(0); // length 3 with trailing zero should revert with count invalid

        vm.prank(searcher, searcher);
        vm.expectRevert(FastLaneAuctionHandlerErrors.RelayTxHashesCountInvalid.selector);
        handler.flashExecutionBid{ value: 1 ether }(
            1 ether,
            txHashes,
            block.number + 1,
            false,
            false,
            address(mockContract),
            ""
        );
    }
}
