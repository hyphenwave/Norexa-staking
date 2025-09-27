// SPDX-License-Identifier: MIT
pragma solidity ^0.8.21;

import "forge-std/Test.sol";
import "../src/NRXStakingv2.sol";
import "../src/MockNRX.sol";

contract NRXStakingTest is Test {
    NRXStaking public staking;
    MockNRX public nrx;
    
    address public owner = address(this);
    address public alice = address(0x1);
    address public bob = address(0x2);
    
    uint256 constant INITIAL_BALANCE = 1_000_000 * 1e18;
    uint256 constant STAKE_AMOUNT = 10_000 * 1e18;
    
    function setUp() public {
        nrx = new MockNRX();
        staking = new NRXStaking(IERC20(address(nrx)));
        
        // Mint tokens to test users
        nrx.mint(alice, INITIAL_BALANCE);
        nrx.mint(bob, INITIAL_BALANCE);
        nrx.mint(address(staking), INITIAL_BALANCE); // Reward pool
        
        // Approve staking contract
        vm.prank(alice);
        nrx.approve(address(staking), type(uint256).max);
        
        vm.prank(bob);
        nrx.approve(address(staking), type(uint256).max);
    }
    
    // ---------------- Basic Tests ----------------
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
    
    function testMultipleStakesCompoundsRewards() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);

        vm.warp(block.timestamp + 10 days);
        uint256 pending = staking.pendingReward(alice);

        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit NRXStaking.Compounded(alice, pending);
        staking.stake(STAKE_AMOUNT);

        (uint256 amount, , , ,) = staking.stakes(alice);
        assertEq(amount, STAKE_AMOUNT * 2 + pending);
    }
    
    // ---------------- Unstake Tests ----------------
    function testUnstake() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.warp(block.timestamp + 1 days + 1);

        uint256 pending = staking.pendingReward(alice);

        vm.prank(alice);
        staking.unstake(STAKE_AMOUNT / 2);

        (uint256 amount, , , ,) = staking.stakes(alice);

        // Expectation: Alice still has half stake + compounded rewards
        assertEq(amount, (STAKE_AMOUNT / 2) + pending, "Should keep half + compounded rewards");
    }
    
    function testUnstakeDelayEnforced() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(alice);
        staking.unstake(STAKE_AMOUNT / 2);
        
        vm.prank(alice);
        vm.expectRevert("Unstake cooldown: 24h not passed");
        staking.unstake(STAKE_AMOUNT / 2);
    }
    
    function testUnstakeMoreThanStakedReverts() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(alice);
        vm.expectRevert("Not enough staked");
        staking.unstake(STAKE_AMOUNT * 2);
    }
    
    // ---------------- Rewards ----------------
    function testRewardAccumulation() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.warp(block.timestamp + 30 days);
        
        uint256 pendingReward = staking.pendingReward(alice);
        assertGt(pendingReward, 0);
    }
    
    function testClaimToWallet() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.warp(block.timestamp + 30 days);
        uint256 pendingReward = staking.pendingReward(alice);
        uint256 balanceBefore = nrx.balanceOf(alice);
        
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit NRXStaking.ClaimedToWallet(alice, pendingReward);
        staking.claimToWallet();
        
        uint256 balanceAfter = nrx.balanceOf(alice);
        assertEq(balanceAfter - balanceBefore, pendingReward);
    }

    function testCompound() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);

        vm.warp(block.timestamp + 30 days);
        uint256 pendingReward = staking.pendingReward(alice);

        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit NRXStaking.Compounded(alice, pendingReward);
        staking.compound();

        (uint256 newAmount, , , ,) = staking.stakes(alice);
        assertEq(newAmount, STAKE_AMOUNT + pendingReward);
    }
    
    function testClaimWithNothingStakedReverts() public {
        vm.prank(alice);
        vm.expectRevert("Nothing to claim");
        staking.claimToWallet();
    }
    
    // ---------------- APY ----------------
    function testDynamicAPY() public {
        uint256 apy0 = staking.getDynamicAPY();
        assertEq(apy0, 30e16);

        nrx.mint(alice, 50_000_000 * 1e18);
        nrx.mint(bob, 50_000_000 * 1e18);
        
        vm.prank(alice);
        staking.stake(10_000_000 * 1e18);
        uint256 apy1 = staking.getDynamicAPY();
        assertLt(apy1, 30e16);
        
        vm.prank(bob);
        staking.stake(40_000_000 * 1e18);
        uint256 apy2 = staking.getDynamicAPY();
        assertLt(apy2, apy1);
    }
    
    // ---------------- Multi User ----------------
    function testMultiUserStakingRewards() public {
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        vm.prank(bob);
        staking.stake(STAKE_AMOUNT * 2);
        
        vm.warp(block.timestamp + 30 days);
        
        uint256 aliceReward = staking.pendingReward(alice);
        uint256 bobReward = staking.pendingReward(bob);
        
        assertApproxEqRel(bobReward, aliceReward * 2, 0.01e18);
    }
    
    // ---------------- Emergency Withdraw ----------------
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
    
    function testEmergencyWithdrawValidation() public {
        vm.expectRevert("Amount must be greater than 0");
        staking.emergencyWithdraw(0);
        
        uint256 excessAmount = nrx.balanceOf(address(staking)) + 1;
        vm.expectRevert("Insufficient contract balance");
        staking.emergencyWithdraw(excessAmount);
    }
    
    // ---------------- Ownership ----------------
    function testTransferOwnership() public {
        staking.transferOwnership(alice);
        assertEq(staking.pendingOwner(), alice);
        
        vm.prank(alice);
        staking.acceptOwnership();
        
        assertEq(staking.owner(), alice);
        assertEq(staking.pendingOwner(), address(0));
    }
    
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
        vm.prank(bob);
        vm.expectRevert("Not pending owner");
        staking.acceptOwnership();
    }

    function testCancelOwnershipTransfer() public {
        staking.transferOwnership(alice);
        staking.cancelOwnershipTransfer();
        assertEq(staking.pendingOwner(), address(0));
    }

    function testCancelOwnershipTransferWhenNoPendingReverts() public {
        vm.expectRevert("No pending ownership transfer");
        staking.cancelOwnershipTransfer();
    }

    // ---------------- ENS ----------------
    function testENSNameSetEvent() public {
        vm.mockCall(
            0xa58E81fe9b61B5c3fE2AFD33CF304c454AbFc7Cb,
            abi.encodeWithSignature("setName(string)", "nrxstaking.eth"),
            abi.encode(bytes32(0))
        );
        
        vm.expectEmit(false, true, false, true);
        emit NRXStaking.ENSNameSet("nrxstaking.eth", owner);
        staking.setENSName("nrxstaking.eth");
    }

    // ---------------- Pool Mechanics ----------------
    function testPoolUpdateMechanism() public {
        uint256 initialAccReward = staking.accRewardPerShare();
        
        vm.prank(alice);
        staking.stake(STAKE_AMOUNT);
        
        vm.warp(block.timestamp + 1 days);
        staking.updatePool();
        
        uint256 newAccReward = staking.accRewardPerShare();
        assertGt(newAccReward, initialAccReward);
    }

    function testConstructorValidation() public {
        vm.expectRevert("Invalid token address");
        new NRXStaking(IERC20(address(0)));
    }

    // ---------------- Event Declarations ----------------
    event OwnershipTransferInitiated(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event EmergencyWithdrawal(address indexed executor, uint256 amount, uint256 timestamp);
    event ENSNameSet(string name, address indexed setter);
}
