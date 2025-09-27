// SPDX-License-Identifier: MIT
pragma solidity ^0.8.21;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
}

interface IReverseRegistrar {
    function setName(string memory name) external returns (bytes32);
}

contract NRXStaking {
    IERC20 public immutable nrx;
    address public owner;
    address public pendingOwner;

    struct StakeInfo {
        uint256 amount;         // total staked amount including compounded rewards
        uint256 rewardDebt;     // accounting variable to track user rewards
        uint256 depositTime;    // timestamp of last deposit
        uint256 lastClaimTime;  // timestamp of last claim or compound
        uint256 lastUnstakeTime;// timestamp of last unstake action
    }

    mapping(address => StakeInfo) public stakes;
    uint256 public totalStaked;
    uint256 public accRewardPerShare; // accumulated reward per share, scaled by PRECISION
    uint256 public lastUpdate;
    uint256 public constant UNSTAKE_DELAY = 1 days; // cooldown between unstake actions
    uint256 public constant PRECISION = 1e18;

    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);
    event ClaimedToWallet(address indexed user, uint256 reward);
    event Compounded(address indexed user, uint256 reward);
    event OwnershipTransferInitiated(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event EmergencyWithdrawal(address indexed executor, uint256 amount, uint256 timestamp);
    event ENSNameSet(string name, address indexed setter);

    modifier onlyOwner() {
        require(msg.sender == owner, "Not authorized");
        _;
    }

    constructor(IERC20 _nrx) {
        require(address(_nrx) != address(0), "Invalid token address");
        nrx = _nrx;
        owner = msg.sender;
        lastUpdate = block.timestamp;
        emit OwnershipTransferred(address(0), msg.sender);
    }

    /// @notice Stake tokens into the contract
    function stake(uint256 amount) external {
        require(amount > 0, "Cannot stake 0");
        updatePool();

        StakeInfo storage user = stakes[msg.sender];

        // Compound any pending rewards before new stake
        if (user.amount > 0) {
            uint256 pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt;
            if (pending > 0) {
                user.amount += pending;
                totalStaked += pending;
                emit Compounded(msg.sender, pending);
            }
        }

        // Transfer new tokens into the contract
        nrx.transferFrom(msg.sender, address(this), amount);

        // Update user info
        user.amount += amount;
        user.rewardDebt = user.amount * accRewardPerShare / PRECISION;
        user.depositTime = block.timestamp;
        user.lastClaimTime = block.timestamp;
        totalStaked += amount;

        emit Staked(msg.sender, amount);
    }

    /// @notice Unstake tokens from the contract
    function unstake(uint256 amount) external {
        StakeInfo storage user = stakes[msg.sender];
        require(user.amount >= amount, "Not enough staked");
        require(block.timestamp >= user.lastUnstakeTime + UNSTAKE_DELAY, "Unstake cooldown: 24h not passed");

        updatePool();

        // Compound any pending rewards before unstaking
        uint256 pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt;
        if (pending > 0) {
            user.amount += pending;
            totalStaked += pending;
            emit Compounded(msg.sender, pending);
        }

        // Update balances
        user.amount -= amount;
        user.rewardDebt = user.amount * accRewardPerShare / PRECISION;
        totalStaked -= amount;
        user.lastUnstakeTime = block.timestamp;

        // Transfer unstaked tokens to user
        nrx.transfer(msg.sender, amount);

        emit Unstaked(msg.sender, amount);
    }

    /// @notice Claim rewards directly to wallet (do not compound)
    function claimToWallet() external {
        StakeInfo storage user = stakes[msg.sender];
        require(user.amount > 0, "Nothing to claim");
        updatePool();

        uint256 pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt;
        require(pending > 0, "No reward");

        user.rewardDebt = user.amount * accRewardPerShare / PRECISION;
        user.lastClaimTime = block.timestamp;

        nrx.transfer(msg.sender, pending);

        emit ClaimedToWallet(msg.sender, pending);
    }

    /// @notice Compound rewards into staking balance
    function compound() external {
        StakeInfo storage user = stakes[msg.sender];
        require(user.amount > 0, "Nothing to compound");
        updatePool();

        uint256 pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt;
        require(pending > 0, "No reward");

        user.amount += pending;
        totalStaked += pending;
        user.rewardDebt = user.amount * accRewardPerShare / PRECISION;
        user.lastClaimTime = block.timestamp;

        emit Compounded(msg.sender, pending);
    }

    /// @notice Update global reward variables
    function updatePool() public {
        if (block.timestamp <= lastUpdate || totalStaked == 0) return;
        uint256 timeElapsed = block.timestamp - lastUpdate;
        uint256 reward = getDynamicAPY() * totalStaked * timeElapsed / 365 days / 1e18;
        accRewardPerShare += reward * PRECISION / totalStaked;
        lastUpdate = block.timestamp;
    }

    /// @notice Dynamic APY formula depending on total staked
    function getDynamicAPY() public view returns (uint256) {
        if (totalStaked == 0) {
            return 30e16; // default 30%
        }

        // Formula: APY(s) = min(0.3, (0.028 / sqrt(s)) + 0.016)
        uint256 s = (totalStaked * 1e18) / (100_000_000 * 1e18);

        uint256 sqrtS = sqrt(s);

        uint256 numerator = 28e15 * 1e9;
        uint256 rewardPart = numerator / sqrtS;
        uint256 base = 16e15;

        uint256 apy = rewardPart + base;
        if (apy > 30e16) apy = 30e16;
        return apy;
    }

    /// @notice Babylonian method square root
    function sqrt(uint256 x) internal pure returns (uint256 y) {
        if (x == 0) return 0;
        uint256 z = (x + 1) / 2;
        y = x;
        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
    }

    /// @notice View function to check pending rewards for a user
    function pendingReward(address userAddr) external view returns (uint256) {
        StakeInfo storage user = stakes[userAddr];
        if (user.amount == 0) return 0;

        uint256 tempAccReward = accRewardPerShare;
        if (block.timestamp > lastUpdate && totalStaked > 0) {
            uint256 timeElapsed = block.timestamp - lastUpdate;
            uint256 reward = getDynamicAPY() * totalStaked * timeElapsed / 365 days / 1e18;
            tempAccReward += reward * PRECISION / totalStaked;
        }

        return (user.amount * tempAccReward / PRECISION) - user.rewardDebt;
    }

    /// @notice Emergency withdraw NRX tokens from contract
    function emergencyWithdraw(uint256 amount) external onlyOwner {
        require(amount > 0, "Amount must be greater than 0");
        uint256 contractBalance = nrx.balanceOf(address(this));
        require(amount <= contractBalance, "Insufficient contract balance");
        
        nrx.transfer(msg.sender, amount);
        emit EmergencyWithdrawal(msg.sender, amount, block.timestamp);
    }

    /// @notice Initiate ownership transfer (two-step)
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "New owner cannot be zero address");
        require(newOwner != owner, "New owner same as current owner");
        pendingOwner = newOwner;
        emit OwnershipTransferInitiated(owner, newOwner);
    }

    /// @notice Accept ownership after transfer initiated
    function acceptOwnership() external {
        require(msg.sender == pendingOwner, "Not pending owner");
        address previousOwner = owner;
        owner = pendingOwner;
        pendingOwner = address(0);
        emit OwnershipTransferred(previousOwner, owner);
    }

    /// @notice Cancel ownership transfer
    function cancelOwnershipTransfer() external onlyOwner {
        require(pendingOwner != address(0), "No pending ownership transfer");
        emit OwnershipTransferInitiated(owner, address(0));
        pendingOwner = address(0);
    }

    /// @notice Set ENS reverse record for contract
    function setENSName(string memory name) external onlyOwner {
        IReverseRegistrar(0xa58E81fe9b61B5c3fE2AFD33CF304c454AbFc7Cb).setName(name);
        emit ENSNameSet(name, msg.sender);
    }
}
