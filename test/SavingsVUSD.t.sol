// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {SavingsVUSD} from "../src/SavingsVUSD.sol";

contract SavingsVUSDTest is Test {
    uint256 internal constant PERIOD = 7 days;

    ERC20Mock internal vusd;
    SavingsVUSD internal vault;
    address internal safe = makeAddr("safe");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    event RewardNotified(uint256 amount, uint256 lockedRewards, uint256 rewardEnd);
    event RewardPeriodUpdated(uint256 oldPeriod, uint256 newPeriod);
    event ExcessRecovered(address indexed to, uint256 amount);

    function setUp() public {
        vm.warp(1_000_000);
        vusd = new ERC20Mock();
        vault = new SavingsVUSD(IERC20(address(vusd)), safe, PERIOD);
        for (uint256 i = 0; i < 3; i++) {
            address who = [alice, bob, safe][i];
            vusd.mint(who, 1_000_000e18);
            vm.prank(who);
            vusd.approve(address(vault), type(uint256).max);
        }
    }

    function _deposit(address who, uint256 amount) internal returns (uint256 shares) {
        vm.prank(who);
        shares = vault.deposit(amount, who);
    }

    function _notify(uint256 amount) internal {
        vm.prank(safe);
        vault.notifyReward(amount);
    }

    // ---------- setup & metadata ----------

    function test_Metadata() public view {
        assertEq(vault.name(), "Savings vUSD");
        assertEq(vault.symbol(), "svUSD");
        assertEq(vault.decimals(), 24); // 18 (vUSD) + 6 (virtual-share offset)
        assertEq(vault.asset(), address(vusd));
        assertEq(vault.owner(), safe);
        assertEq(vault.rewardPeriod(), PERIOD);
    }

    function test_Constructor_RejectsPeriodOutOfBounds() public {
        vm.expectRevert(SavingsVUSD.InvalidRewardPeriod.selector);
        new SavingsVUSD(IERC20(address(vusd)), safe, 1 days - 1);
        vm.expectRevert(SavingsVUSD.InvalidRewardPeriod.selector);
        new SavingsVUSD(IERC20(address(vusd)), safe, 30 days + 1);
    }

    // ---------- deposits & withdrawals ----------

    function test_DepositAndRedeemOneToOneWithoutRewards() public {
        uint256 shares = _deposit(alice, 100e18);
        assertEq(shares, 100e18 * 1e6);
        assertEq(vault.totalAssets(), 100e18);
        assertEq(vault.convertToAssets(shares), 100e18);

        vm.prank(alice);
        uint256 assets = vault.redeem(shares, alice, alice);
        assertEq(assets, 100e18);
        assertEq(vusd.balanceOf(alice), 1_000_000e18);
    }

    function test_MintAndWithdraw() public {
        vm.prank(alice);
        uint256 assets = vault.mint(50e18 * 1e6, alice);
        assertEq(assets, 50e18);
        vm.prank(alice);
        vault.withdraw(50e18, alice, alice);
        assertEq(vault.balanceOf(alice), 0);
    }

    function test_Deposit_RevertsWhenWorthZeroShares() public {
        _deposit(alice, 1e18);
        _notify(1_000_000e18); // the share price will rise a lot
        vm.warp(block.timestamp + PERIOD);
        vm.prank(bob);
        vm.expectRevert(SavingsVUSD.ZeroShares.selector);
        vault.deposit(1, bob); // 1 wei is worth less than one share now
    }

    // ---------- pause ----------

    function test_Pause_BlocksDepositsNotWithdrawals() public {
        uint256 shares = _deposit(alice, 100e18);
        vm.prank(safe);
        vault.pause();

        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxMint(bob), 0);
        vm.prank(bob);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.deposit(1e18, bob);
        vm.prank(bob);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.mint(1e24, bob);

        vm.prank(alice);
        vault.redeem(shares, alice, alice); // withdrawals always work
        assertEq(vault.balanceOf(alice), 0);

        vm.prank(safe);
        vault.unpause();
        assertGt(vault.maxDeposit(bob), 0);
    }

    // ---------- uint128 accounting limit ----------

    function test_MaxDeposit_IsRoomLeftInAccounting() public {
        assertEq(vault.maxDeposit(alice), type(uint128).max);
        _deposit(alice, 100e18);
        _notify(10e18);
        assertEq(vault.maxDeposit(alice), type(uint128).max - 110e18); // rewards count too
    }

    function test_MaxDeposit_IsExactlyTheLimit() public {
        uint256 max = vault.maxDeposit(bob);
        vusd.mint(bob, max + 1);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, bob, max + 1, max));
        vault.deposit(max + 1, bob);

        vm.prank(bob);
        vault.deposit(max, bob); // the reported maximum itself works
        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxMint(bob), 0);
    }

    function test_MaxMint_NeverExceedsMaxDeposit() public {
        _deposit(alice, 1_000e18);
        _notify(70e18);
        vm.warp(block.timestamp + 3 days); // share price above 1
        uint256 maxShares = vault.maxMint(bob);
        uint256 assets = vault.previewMint(maxShares);
        assertLe(assets, vault.maxDeposit(bob));

        vusd.mint(bob, assets);
        vm.prank(bob);
        vault.mint(maxShares, bob); // the reported maximum itself works
    }

    function test_Pause_OnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.pause();
    }

    // ---------- rewards ----------

    function test_NotifyReward_VestsLinearly() public {
        _deposit(alice, 1_000e18);
        vm.expectEmit(address(vault));
        emit RewardNotified(70e18, 70e18, block.timestamp + PERIOD);
        _notify(70e18);

        assertEq(vault.totalAssets(), 1_000e18); // nothing vested yet
        assertEq(vault.rewardRate(), uint256(70e18) / PERIOD);
        vm.warp(block.timestamp + PERIOD / 2);
        assertApproxEqAbs(vault.totalAssets(), 1_035e18, 1); // half vested
        vm.warp(block.timestamp + PERIOD / 2);
        assertEq(vault.totalAssets(), 1_070e18); // fully vested
        assertEq(vault.unvestedRewards(), 0);
        assertEq(vault.rewardRate(), 0);
    }

    function test_NotifyReward_RollsUnvestedIntoNewStream() public {
        _deposit(alice, 1_000e18);
        _notify(70e18);
        vm.warp(block.timestamp + PERIOD / 2); // 35 vested, 35 still locked
        _notify(10e18);

        assertApproxEqAbs(vault.lockedRewards(), 45e18, 1);
        assertEq(vault.rewardEnd(), block.timestamp + PERIOD);
        vm.warp(block.timestamp + PERIOD);
        assertApproxEqAbs(vault.totalAssets(), 1_080e18, 1);
    }

    function test_NotifyReward_SplitsProRata() public {
        uint256 a = _deposit(alice, 1_000e18);
        uint256 b = _deposit(bob, 3_000e18);
        _notify(400e18);
        vm.warp(block.timestamp + PERIOD);

        assertApproxEqAbs(vault.convertToAssets(a), 1_100e18, 1e6);
        assertApproxEqAbs(vault.convertToAssets(b), 3_300e18, 1e6);
    }

    function test_NotifyReward_Reverts() public {
        vm.prank(safe);
        vm.expectRevert(SavingsVUSD.NoDepositors.selector);
        vault.notifyReward(1e18);

        _deposit(alice, 1e18);
        vm.prank(safe);
        vm.expectRevert(SavingsVUSD.ZeroAmount.selector);
        vault.notifyReward(0);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.notifyReward(1e18);
    }

    /// @dev Depositing right before a reward and withdrawing right after earns (almost) nothing.
    function test_JustInTimeDepositGetsNothing() public {
        _deposit(alice, 1_000e18);
        uint256 shares = _deposit(bob, 1_000_000e18 - 1); // whale enters right before the top-up
        _notify(100e18);
        vm.warp(block.timestamp + 1); // leaves one second later
        vm.prank(bob);
        uint256 out = vault.redeem(shares, bob, bob);

        uint256 profit = out > 1_000_000e18 - 1 ? out - (1_000_000e18 - 1) : 0;
        // At most the share of one second of vesting (100e18 / 7 days ≈ 1.65e14 vUSD/s).
        assertLt(profit, 2e14);
    }

    /// @dev Classic attack: tiny first deposit plus a donation to inflate the share price.
    /// Donations are ignored by the accounting, so the victim keeps their full deposit.
    function test_FirstDepositorDonationAttackFails() public {
        address attacker = makeAddr("attacker");
        vusd.mint(attacker, 10_000e18);
        vm.startPrank(attacker);
        vusd.approve(address(vault), type(uint256).max);
        vault.deposit(1, attacker);
        vusd.transfer(address(vault), 10_000e18 - 1); // donation: everything else
        vm.stopPrank();

        uint256 shares = _deposit(alice, 1_000e18);
        assertEq(vault.convertToAssets(shares), 1_000e18 - 0); // donation did not move the price
        assertGt(shares, 0);
    }

    // ---------- admin ----------

    function test_SetRewardPeriod() public {
        vm.expectEmit(address(vault));
        emit RewardPeriodUpdated(PERIOD, 14 days);
        vm.prank(safe);
        vault.setRewardPeriod(14 days);
        assertEq(vault.rewardPeriod(), 14 days);

        vm.prank(safe);
        vm.expectRevert(SavingsVUSD.InvalidRewardPeriod.selector);
        vault.setRewardPeriod(31 days);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.setRewardPeriod(14 days);
    }

    function test_RecoverExcess_OnlyTouchesDonations() public {
        _deposit(alice, 1_000e18);
        _notify(70e18);
        vm.prank(bob);
        vusd.transfer(address(vault), 5e18); // sent by mistake

        vm.expectEmit(address(vault));
        emit ExcessRecovered(bob, 5e18);
        vm.prank(safe);
        vault.recoverExcess(bob);
        assertEq(vusd.balanceOf(address(vault)), 1_070e18); // deposits and rewards untouched

        vm.prank(safe);
        vm.expectRevert(SavingsVUSD.ZeroAmount.selector);
        vault.recoverExcess(bob);
    }

    function test_RenounceOwnershipDisabled() public {
        vm.prank(safe);
        vm.expectRevert(SavingsVUSD.RenounceDisabled.selector);
        vault.renounceOwnership();
    }

    function test_OwnershipTransferIsTwoStep() public {
        vm.prank(safe);
        vault.transferOwnership(alice);
        assertEq(vault.owner(), safe);
        vm.prank(alice);
        vault.acceptOwnership();
        assertEq(vault.owner(), alice);
    }

    // ---------- gaps found by mutation testing ----------

    function test_Mutation_RewardPeriodBoundsAreInclusive() public {
        vm.startPrank(safe);
        vault.setRewardPeriod(1 days);
        assertEq(vault.rewardPeriod(), 1 days);
        vault.setRewardPeriod(30 days);
        assertEq(vault.rewardPeriod(), 30 days);
        vm.stopPrank();
    }

    function test_Mutation_RewardRateIsZeroAfterTheStreamEnds() public {
        _deposit(alice, 1_000e18);
        _notify(70e18);
        vm.warp(block.timestamp + PERIOD + 1);
        assertEq(vault.rewardRate(), 0);
        assertEq(vault.unvestedRewards(), 0);
    }

    /// @dev rewardRate must not depend on how large the timestamps are.
    function test_Mutation_RewardRateWithSmallTimestamps() public {
        vm.warp(1_000); // stream start smaller than the period itself
        _deposit(alice, 1_000e18);
        _notify(70e18);
        assertEq(vault.rewardRate(), uint256(70e18) / PERIOD);
    }

    function test_Mutation_ZeroDepositIsANoOp() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(0, alice);
        assertEq(shares, 0);
        assertEq(vault.totalSupply(), 0);
    }

    function test_Mutation_RecoverExcessLargerThanDeposits() public {
        _deposit(alice, 10e18);
        vm.prank(bob);
        vusd.transfer(address(vault), 100e18); // donation 10x the deposits
        vm.prank(safe);
        vault.recoverExcess(bob);
        assertEq(vusd.balanceOf(address(vault)), 10e18);
    }

    /// @dev Packed uint64 timestamps must keep working past 2106 (where uint32 would overflow).
    function test_Mutation_TimestampsBeyondUint32() public {
        vm.warp(uint256(type(uint32).max) + 1);
        _deposit(alice, 1_000e18);
        _notify(70e18);
        assertEq(vault.rewardStart(), uint256(type(uint32).max) + 1);
        assertEq(vault.rewardEnd(), uint256(type(uint32).max) + 1 + PERIOD);
        vm.warp(block.timestamp + PERIOD / 2);
        assertApproxEqAbs(vault.totalAssets(), 1_035e18, 1);
    }

    // ---------- fuzz ----------

    function testFuzz_RoundTripNeverProfitsWithoutRewards(uint256 amount) public {
        amount = bound(amount, 1, 1_000_000e18);
        uint256 shares = _deposit(alice, amount);
        vm.prank(alice);
        uint256 out = vault.redeem(shares, alice, alice);
        assertLe(out, amount); // rounding always favors the vault
    }

    function testFuzz_RewardsNeverExceedNotified(uint256 deposit, uint256 reward, uint256 elapsed) public {
        deposit = bound(deposit, 1e18, 500_000e18);
        reward = bound(reward, 1, 400_000e18);
        elapsed = bound(elapsed, 0, 60 days);
        uint256 shares = _deposit(alice, deposit);
        _notify(reward);
        vm.warp(block.timestamp + elapsed);

        uint256 value = vault.convertToAssets(shares);
        assertLe(value, deposit + reward);
        assertLe(vault.totalAssets(), vusd.balanceOf(address(vault)));
        if (elapsed >= PERIOD) assertApproxEqAbs(vault.totalAssets(), deposit + reward, 1);
    }
}
