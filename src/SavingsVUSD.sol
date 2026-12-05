// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title SavingsVUSD (svUSD)
/// @notice ERC-4626 savings vault for vUSD. Depositors earn a share of the interest that
/// CollateralVault borrowers pay: the treasury tops up rewards with notifyReward(), and each
/// top-up is released linearly over `rewardPeriod`, so svUSD is worth more and more vUSD.
/// Yield comes only from real protocol revenue, in the spirit of MakerDAO's sDAI.
/// @dev Design choices:
/// - Internal accounting: totalAssets() ignores vUSD sent directly to the vault, so donations
///   cannot move the share price. Combined with a virtual-share offset and a revert on
///   zero-share deposits, this defeats the first-depositor inflation attack.
/// - Linear vesting of rewards defeats "just-in-time" deposits that would otherwise capture a
///   reward by depositing right before a top-up and withdrawing right after.
/// - The owner (a 2-of-3 Safe) can pause deposits, but withdrawals can never be paused.
contract SavingsVUSD is ERC4626, Ownable2Step, Pausable {
    using SafeERC20 for IERC20;

    uint256 public constant MIN_REWARD_PERIOD = 1 days;
    uint256 public constant MAX_REWARD_PERIOD = 30 days;

    /// @notice Vesting length applied to the next notifyReward().
    uint256 public rewardPeriod;

    /// @notice Rewards still to vest when the current stream started.
    uint256 public lockedRewards;
    /// @notice Start and end of the current reward stream.
    uint256 public rewardStart;
    uint256 public rewardEnd;

    /// @dev vUSD the vault accounts for: deposits plus notified rewards, minus withdrawals.
    /// Includes rewards that have not vested yet. Excludes donations.
    uint256 private _accounted;

    event RewardNotified(uint256 amount, uint256 lockedRewards, uint256 rewardEnd);
    event RewardPeriodUpdated(uint256 oldPeriod, uint256 newPeriod);
    event ExcessRecovered(address indexed to, uint256 amount);

    error InvalidRewardPeriod();
    error ZeroAmount();
    error NoDepositors();
    error ZeroShares();
    error RenounceDisabled();

    /// @param vusd The vUSD token
    /// @param initialOwner Owner (the treasury Safe), set directly or via a two-step transfer
    /// @param initialRewardPeriod Vesting length for rewards, within the allowed bounds
    constructor(IERC20 vusd, address initialOwner, uint256 initialRewardPeriod)
        ERC20("Savings vUSD", "svUSD")
        ERC4626(vusd)
        Ownable(initialOwner)
    {
        _setRewardPeriod(initialRewardPeriod);
    }

    // ---------------------------------------------------------------------
    // ERC-4626
    // ---------------------------------------------------------------------

    /// @notice vUSD backing all shares: accounted vUSD minus rewards that have not vested yet.
    function totalAssets() public view override returns (uint256) {
        return _accounted - unvestedRewards();
    }

    /// @notice Zero while deposits are paused (ERC-4626 requires max* to reflect limits).
    function maxDeposit(address receiver) public view override returns (uint256) {
        return paused() ? 0 : super.maxDeposit(receiver);
    }

    function maxMint(address receiver) public view override returns (uint256) {
        return paused() ? 0 : super.maxMint(receiver);
    }

    /// @notice Deposits are pausable; checked first so the revert reason is EnforcedPause.
    function deposit(uint256 assets, address receiver) public override whenNotPaused returns (uint256) {
        return super.deposit(assets, receiver);
    }

    function mint(uint256 shares, address receiver) public override whenNotPaused returns (uint256) {
        return super.mint(shares, receiver);
    }

    /// @dev Refuses non-zero deposits worth zero shares (they would only donate to existing
    /// holders). A zero deposit stays a no-op, as ERC-4626 allows.
    // Called by OpenZeppelin's deposit()/mint() through virtual dispatch; Slither misses that.
    // slither-disable-next-line dead-code
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        // Shares come from internal accounting, which donations cannot move.
        // slither-disable-next-line incorrect-equality
        if (shares == 0 && assets != 0) revert ZeroShares();
        _accounted += assets;
        super._deposit(caller, receiver, assets, shares);
    }

    /// @dev Never paused: depositors can always take their vUSD back.
    function _withdraw(address caller, address receiver, address owner_, uint256 assets, uint256 shares)
        internal
        override
    {
        _accounted -= assets;
        super._withdraw(caller, receiver, owner_, assets, shares);
    }

    /// @dev Virtual shares (10**6 per asset unit) make inflating the share price uneconomical.
    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }

    // ---------------------------------------------------------------------
    // Rewards
    // ---------------------------------------------------------------------

    /// @notice Rewards notified but not vested yet. Rounded up, so totalAssets() rounds down.
    function unvestedRewards() public view returns (uint256) {
        // Rewards vest over days: a few seconds of timestamp drift changes nothing material.
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp >= rewardEnd) return 0;
        return Math.mulDiv(lockedRewards, rewardEnd - block.timestamp, rewardEnd - rewardStart, Math.Rounding.Ceil);
    }

    /// @notice vUSD per second currently being released to depositors (for APY displays).
    function rewardRate() external view returns (uint256) {
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp >= rewardEnd) return 0;
        return lockedRewards / (rewardEnd - rewardStart);
    }

    /// @notice Adds `amount` vUSD of rewards, released linearly over `rewardPeriod`. Any part of
    /// the previous reward that has not vested yet is rolled into the new stream.
    /// @dev Owner-only, so nobody can stretch an existing stream with dust top-ups. Reverts with
    /// no depositors: the first depositor would otherwise capture the whole reward.
    function notifyReward(uint256 amount) external onlyOwner {
        if (amount == 0) revert ZeroAmount();
        if (totalSupply() == 0) revert NoDepositors();

        uint256 locked = unvestedRewards() + amount;
        lockedRewards = locked;
        rewardStart = block.timestamp;
        rewardEnd = block.timestamp + rewardPeriod;
        _accounted += amount;
        emit RewardNotified(amount, locked, rewardEnd);

        IERC20(asset()).safeTransferFrom(msg.sender, address(this), amount);
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    /// @notice Sets the vesting length for future rewards (the current stream is unchanged).
    function setRewardPeriod(uint256 newPeriod) external onlyOwner {
        _setRewardPeriod(newPeriod);
    }

    /// @notice Pauses deposits. Withdrawals keep working.
    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Sends vUSD transferred to the vault by mistake (not deposited or notified) to `to`.
    /// Can never touch depositors' funds: only the balance above the accounted amount.
    function recoverExcess(address to) external onlyOwner {
        uint256 excess = IERC20(asset()).balanceOf(address(this)) - _accounted;
        // Sending dust only makes a non-zero excess the owner can recover: harmless.
        // slither-disable-next-line incorrect-equality
        if (excess == 0) revert ZeroAmount();
        emit ExcessRecovered(to, excess);
        IERC20(asset()).safeTransfer(to, excess);
    }

    /// @notice Disabled: without an owner, rewards could never be added again.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    function _setRewardPeriod(uint256 newPeriod) private {
        if (newPeriod < MIN_REWARD_PERIOD || newPeriod > MAX_REWARD_PERIOD) revert InvalidRewardPeriod();
        uint256 oldPeriod = rewardPeriod;
        rewardPeriod = newPeriod;
        emit RewardPeriodUpdated(oldPeriod, newPeriod);
    }
}
