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
        uint256 amount;
        uint256 rewardDebt;
        uint256 depositTime;
        uint256 lastClaimTime;
        uint256 lastUnstakeTime;
    }

    mapping(address => StakeInfo) public stakes;
    uint256 public totalStaked;
    uint256 public accRewardPerShare;
    uint256 public lastUpdate;
    uint256 public constant UNSTAKE_DELAY = 1 days;
    uint256 public constant PRECISION = 1e18;

    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);
    event Claimed(address indexed user, uint256 reward);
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

    function stake(uint256 amount) external {
        require(amount > 0, "Cannot stake 0");
        updatePool();

        StakeInfo storage user = stakes[msg.sender];
        if (user.amount > 0) {
            uint256 pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt;
            if (pending > 0) {
                nrx.transfer(msg.sender, pending);
                emit Claimed(msg.sender, pending);
            }
        }

        nrx.transferFrom(msg.sender, address(this), amount);
        user.amount += amount;
        user.rewardDebt = user.amount * accRewardPerShare / PRECISION;
        user.depositTime = block.timestamp;
        user.lastClaimTime = block.timestamp;
        totalStaked += amount;

        emit Staked(msg.sender, amount);
    }

    function unstake(uint256 amount) external {
        StakeInfo storage user = stakes[msg.sender];
        require(user.amount >= amount, "Not enough staked");
        require(block.timestamp >= user.lastUnstakeTime + UNSTAKE_DELAY, "Unstake cooldown: 24h not passed");

        updatePool();

        uint256 pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt;
        if (pending > 0) {
            nrx.transfer(msg.sender, pending);
            emit Claimed(msg.sender, pending);
        }

        user.amount -= amount;
        user.rewardDebt = user.amount * accRewardPerShare / PRECISION;
        totalStaked -= amount;
        user.lastUnstakeTime = block.timestamp;
        nrx.transfer(msg.sender, amount);

        emit Unstaked(msg.sender, amount);
    }

    function claim() external {
        StakeInfo storage user = stakes[msg.sender];
        require(user.amount > 0, "Nothing to claim");
        updatePool();

        uint256 pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt;
        require(pending > 0, "No reward");
        user.rewardDebt = user.amount * accRewardPerShare / PRECISION;
        user.lastClaimTime = block.timestamp;
        nrx.transfer(msg.sender, pending);

        emit Claimed(msg.sender, pending);
    }

    function updatePool() public {
        if (block.timestamp <= lastUpdate || totalStaked == 0) return;
        uint256 timeElapsed = block.timestamp - lastUpdate;
        uint256 reward = getDynamicAPY() * totalStaked * timeElapsed / 365 days / 1e18;
        accRewardPerShare += reward * PRECISION / totalStaked;
        lastUpdate = block.timestamp;
    }

    function getDynamicAPY() public view returns (uint256) {
        if (totalStaked == 0) {
            return 30e16; // 30%
        }

        // APY(s) = min(0.3, (0.028 / sqrt(s)) + 0.016)
        uint256 s = (totalStaked * 1e18) / (100_000_000 * 1e18); // s in natural scale

        uint256 sqrtS = sqrt(s); // now sqrtS has 1e9 scale

        // r(s) = 0.028 / sqrt(s) + 0.016
        uint256 numerator = 28e15 * 1e9; // Adjust to match sqrt scale
        uint256 rewardPart = numerator / sqrtS;
        uint256 base = 16e15;

        uint256 apy = rewardPart + base;

        if (apy > 30e16) apy = 30e16;
        return apy;
    }

    // Babylonian method for sqrt
    function sqrt(uint256 x) internal pure returns (uint256 y) {
        if (x == 0) return 0;
        uint256 z = (x + 1) / 2;
        y = x;
        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
    }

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

    function emergencyWithdraw(uint256 amount) external onlyOwner {
        require(amount > 0, "Amount must be greater than 0");
        uint256 contractBalance = nrx.balanceOf(address(this));
        require(amount <= contractBalance, "Insufficient contract balance");
        
        nrx.transfer(msg.sender, amount);
        emit EmergencyWithdrawal(msg.sender, amount, block.timestamp);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "New owner cannot be zero address");
        require(newOwner != owner, "New owner same as current owner");
        pendingOwner = newOwner;
        emit OwnershipTransferInitiated(owner, newOwner);
    }

    function acceptOwnership() external {
        require(msg.sender == pendingOwner, "Not pending owner");
        address previousOwner = owner;
        owner = pendingOwner;
        pendingOwner = address(0);
        emit OwnershipTransferred(previousOwner, owner);
    }

    function cancelOwnershipTransfer() external onlyOwner {
        require(pendingOwner != address(0), "No pending ownership transfer");
        emit OwnershipTransferInitiated(owner, address(0));
        pendingOwner = address(0);
    }

    function setENSName(string memory name) external onlyOwner {
        IReverseRegistrar(0xa58E81fe9b61B5c3fE2AFD33CF304c454AbFc7Cb).setName(name);
        emit ENSNameSet(name, msg.sender);
    }
}
