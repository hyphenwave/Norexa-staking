// SPDX-License-Identifier: MIT
pragma solidity ^0.8.21;

import "forge-std/Test.sol";
import "../src/NRXStaking.sol";
import "../src/MockNRX.sol";

contract NRXStakingTest is Test {
    NRXStaking public staking;
    MockNRX public nrx;
    
    address public owner = address(this);
    address public alice = address(0x1);
    address public bob = address(0x2);
    
    uint256 constant INITIAL_BALANCE = 1000000 * 1e18;
    uint256 constant STAKE_AMOUNT = 10000 * 1e18;
    
    function setUp() public {
        nrx = new MockNRX();
        staking = new NRXStaking(IERC20(address(nrx)));
        
        // Mint tokens to test users
        nrx.mint(alice, INITIAL_BALANCE);
        nrx.mint(bob, INITIAL_BALANCE);
        nrx.mint(address(staking), INITIAL_BALANCE); // For rewards
        
        // Approve staking contract
        vm.prank(alice);
        nrx.approve(address(staking), type(uint256).max);
        
        vm.prank(bob);
        nrx.approve(address(staking), type(uint256).max);
    }
    
    function testInitialState() public {
        assertEq(staking.owner(), owner);
        assertEq(staking.totalStaked(), 0);
        assertEq(address(staking.nrx()), address(nrx));
    }
    
    function testStake() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        assertEq(staking.totalStaked(), STAKE_AMOUNT);
        (uint256 amount, , , ,) = staking.stakes(alice);
        assertEq(amount, STAKE_AMOUNT);
        assertEq(nrx.balanceOf(alice), INITIAL_BALANCE - STAKE_AMOUNT);
    }
    
    function testStakeZeroReverts() public {
        vm.prank(alice);
        vm.expectRevert("Cannot stake 0");
        staking.stake(0);
    }
    
    function testMultipleStakes() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        assertEq(staking.totalStaked(), STAKE_AMOUNT * 2);
        (uint256 amount, , , ,) = staking.stakes(alice);
        assertEq(amount, STAKE_AMOUNT * 2);
    }
    
    function testUnstake() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Move time forward to bypass unstake delay
        vm.warp(block.timestamp + 1 days + 1);
        
        vm.prank(alice);
        staking.unstake(STAKE_AMOUNT / 2);
        
        assertEq(staking.totalStaked(), STAKE_AMOUNT / 2);
        (uint256 amount, , , ,) = staking.stakes(alice);
        assertEq(amount, STAKE_AMOUNT / 2);
    }
    
    function testUnstakeDelayEnforced() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Wait for initial unstake delay (24h from first stake)
        vm.warp(block.timestamp + 1 days + 1);
        
        vm.prank(alice);
        staking.unstake(STAKE_AMOUNT / 2);
        
        // Try to unstake again immediately
        vm.prank(alice);
        vm.expectRevert("Unstake cooldown: 24h not passed");
        staking.unstake(STAKE_AMOUNT / 2);
        
        // Move time forward and try again
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(alice);
        staking.unstake(STAKE_AMOUNT / 2);
        
        assertEq(staking.totalStaked(), 0);
    }
    
    function testUnstakeMoreThanStakedReverts() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.warp(block.timestamp + 1 days + 1);
        
        vm.prank(alice);
        vm.expectRevert("Not enough staked");
        staking.unstake(STAKE_AMOUNT * 2);
    }
    
    function testRewardAccumulation() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Move time forward
        vm.warp(block.timestamp + 30 days);
        
        uint256 pendingReward = staking.pendingReward(alice);
        assertGt(pendingReward, 0, "Should have accumulated rewards");
    }
    
    function testClaim() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Move time forward
        vm.warp(block.timestamp + 30 days);
        
        uint256 pendingReward = staking.pendingReward(alice);
        uint256 balanceBefore = nrx.balanceOf(alice);
        
        vm.prank(alice);
        staking.claim();
        
        uint256 balanceAfter = nrx.balanceOf(alice);
        assertEq(balanceAfter - balanceBefore, pendingReward, "Should receive pending rewards");
    }
    
    function testClaimWithNothingStakedReverts() public {
        vm.prank(alice);
        vm.expectRevert("Nothing to claim");
        staking.claim();
    }
    
    function testDynamicAPY() public {
        // Test APY at different staking levels
        uint256 apy0 = staking.getDynamicAPY();
        assertEq(apy0, 30e16, "APY should be 30% when nothing staked");
        
        // Note: The APY formula uses totalStaked / 100_000_000 * 1e18 to calculate 's'
        // With small amounts like 100k tokens, 's' is very small (0.001)
        // This makes sqrt(s) small and APY high, hitting the 30% cap
        
        // We need to stake amounts closer to 100M tokens to see APY changes
        // Let's test with smaller increments and mint more tokens
        nrx.mint(alice, 50_000_000 * 1e18);
        nrx.mint(bob, 50_000_000 * 1e18);
        
        // Stake 10M tokens (10% of base amount)
        vm.prank(alice);
        staking.stake(10_000_000 * 1e18);
        
        uint256 apy1 = staking.getDynamicAPY();
        // With 10M staked, s = 0.1, sqrt(s) ≈ 0.316
        // APY should be around 0.028/0.316 + 0.016 ≈ 0.104 (10.4%)
        assertLt(apy1, 30e16, "APY should decrease with 10M staked");
        assertGt(apy1, 5e16, "APY should be reasonable with 10M staked");
        
        // Stake more to reach 50M total
        vm.prank(bob);
        staking.stake(40_000_000 * 1e18);
        
        uint256 apy2 = staking.getDynamicAPY();
        // With 50M staked, s = 0.5, sqrt(s) ≈ 0.707
        // APY should be around 0.028/0.707 + 0.016 ≈ 0.056 (5.6%)
        assertLt(apy2, apy1, "APY should decrease further with 50M staked");
        assertGt(apy2, 16e15, "APY should still be above base rate");
    }
    
    function testMultiUserStaking() public {
        // Alice stakes
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Bob stakes
        vm.prank(bob);
        staking.stake(STAKE_AMOUNT * 2);
        
        assertEq(staking.totalStaked(), STAKE_AMOUNT * 3);
        
        // Move time forward
        vm.warp(block.timestamp + 30 days);
        
        // Check rewards are proportional
        uint256 aliceReward = staking.pendingReward(alice);
        uint256 bobReward = staking.pendingReward(bob);
        
        // Bob should have approximately 2x Alice's rewards
        assertApproxEqRel(bobReward, aliceReward * 2, 0.01e18, "Rewards should be proportional to stake");
    }
    
    function testEmergencyWithdraw() public {
        uint256 contractBalance = nrx.balanceOf(address(staking));
        uint256 ownerBalanceBefore = nrx.balanceOf(owner);
        
        staking.emergencyWithdraw(contractBalance / 2);
        
        assertEq(nrx.balanceOf(owner), ownerBalanceBefore + contractBalance / 2);
    }
    
    function testEmergencyWithdrawOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert("Not authorized");
        staking.emergencyWithdraw(1000);
    }
    
    function testTransferOwnership() public {
        // Initiate ownership transfer
        staking.transferOwnership(alice);
        
        // Owner should still be the original owner
        assertEq(staking.owner(), owner);
        assertEq(staking.pendingOwner(), alice);
        
        // Alice accepts ownership
        vm.prank(alice);
        staking.acceptOwnership();
        
        // Now alice should be the owner
        assertEq(staking.owner(), alice);
        assertEq(staking.pendingOwner(), address(0));
        
        // Old owner can't call owner functions
        vm.expectRevert("Not authorized");
        staking.emergencyWithdraw(1000);
        
        // New owner can
        vm.prank(alice);
        staking.emergencyWithdraw(1000);
    }
    
    function testStakeAndUnstakeFlow() public {
        // Alice stakes
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Move time forward to accumulate rewards
        vm.warp(block.timestamp + 30 days);
        
        uint256 pendingBefore = staking.pendingReward(alice);
        uint256 aliceBalanceBefore = nrx.balanceOf(alice);
        
        // Unstake with rewards
        vm.prank(alice);
        staking.unstake(STAKE_AMOUNT);
        
        uint256 aliceBalanceAfter = nrx.balanceOf(alice);
        
        // Should receive stake + rewards
        assertEq(aliceBalanceAfter, aliceBalanceBefore + STAKE_AMOUNT + pendingBefore);
        assertEq(staking.totalStaked(), 0);
    }
    
    function testRewardDebtTracking() public {
        // Alice stakes
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Move time forward
        vm.warp(block.timestamp + 30 days);
        
        // Claim rewards
        vm.prank(alice);
        staking.claim();
        
        // Check that pending reward is now 0
        assertEq(staking.pendingReward(alice), 0, "Pending reward should be 0 after claim");
        
        // Move time forward again
        vm.warp(block.timestamp + 30 days);
        
        // Should have new rewards
        assertGt(staking.pendingReward(alice), 0, "Should accumulate new rewards");
    }
    
    function testPoolUpdateMechanism() public {
        uint256 initialAccReward = staking.accRewardPerShare();
        
        // Stake to enable rewards
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        // Move time forward
        vm.warp(block.timestamp + 1 days);
        
        // Trigger pool update
        staking.updatePool();
        
        uint256 newAccReward = staking.accRewardPerShare();
        assertGt(newAccReward, initialAccReward, "Accumulated reward per share should increase");
    }

    // New security tests
    function testTransferOwnershipToZeroAddressReverts() public {
        vm.expectRevert("New owner cannot be zero address");
        staking.transferOwnership(address(0));
    }

    function testTransferOwnershipToSameAddressReverts() public {
        vm.expectRevert("New owner same as current owner");
        staking.transferOwnership(owner);
    }

    function testOnlyPendingOwnerCanAccept() public {
        staking.transferOwnership(alice);
        
        // Bob tries to accept
        vm.prank(bob);
        vm.expectRevert("Not pending owner");
        staking.acceptOwnership();
        
        // Alice can accept
        vm.prank(alice);
        staking.acceptOwnership();
        assertEq(staking.owner(), alice);
    }

    function testCancelOwnershipTransfer() public {
        staking.transferOwnership(alice);
        assertEq(staking.pendingOwner(), alice);
        
        staking.cancelOwnershipTransfer();
        assertEq(staking.pendingOwner(), address(0));
        
        // Alice can no longer accept
        vm.prank(alice);
        vm.expectRevert("Not pending owner");
        staking.acceptOwnership();
    }

    function testCancelOwnershipTransferWhenNoPendingReverts() public {
        vm.expectRevert("No pending ownership transfer");
        staking.cancelOwnershipTransfer();
    }

    function testEmergencyWithdrawValidation() public {
        // Test zero amount
        vm.expectRevert("Amount must be greater than 0");
        staking.emergencyWithdraw(0);
        
        // Test amount exceeds balance
        uint256 excessAmount = nrx.balanceOf(address(staking)) + 1;
        vm.expectRevert("Insufficient contract balance");
        staking.emergencyWithdraw(excessAmount);
    }

    function testEventsEmitted() public {
        // Test OwnershipTransferInitiated event
        vm.expectEmit(true, true, false, true);
        emit OwnershipTransferInitiated(owner, alice);
        staking.transferOwnership(alice);
        
        // Test OwnershipTransferred event
        vm.prank(alice);
        vm.expectEmit(true, true, false, true);
        emit OwnershipTransferred(owner, alice);
        staking.acceptOwnership();
        
        // Test EmergencyWithdrawal event
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit EmergencyWithdrawal(alice, 1000, block.timestamp);
        staking.emergencyWithdraw(1000);
    }

    function testENSNameSetEvent() public {
        // Mock the ENS reverse registrar call to prevent revert
        vm.mockCall(
            0xa58E81fe9b61B5c3fE2AFD33CF304c454AbFc7Cb,
            abi.encodeWithSignature("setName(string)", "nrxstaking.eth"),
            abi.encode(bytes32(0))
        );
        
        vm.expectEmit(false, true, false, true);
        emit ENSNameSet("nrxstaking.eth", owner);
        staking.setENSName("nrxstaking.eth");
    }

    function testConstructorValidation() public {
        // Test deploying with zero address token
        vm.expectRevert("Invalid token address");
        new NRXStaking(IERC20(address(0)));
    }

    // Events for testing
    event OwnershipTransferInitiated(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event EmergencyWithdrawal(address indexed executor, uint256 amount, uint256 timestamp);
    event ENSNameSet(string name, address indexed setter);
}