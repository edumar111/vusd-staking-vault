// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {SavingsVUSD} from "../../src/SavingsVUSD.sol";

/// @notice Formal verification with Halmos (symbolic execution). Each `check_` function is
/// proven for ALL values of its parameters, not sampled. Run:
///   FOUNDRY_DYNAMIC_TEST_LINKING=false halmos --contract SymbolicSavingsTest --solver z3
/// The vault starts with a concrete depositor and a reward stream in progress; the inputs under
/// test are symbolic.
contract SymbolicSavingsTest is Test {
    uint256 internal constant PERIOD = 7 days;
    uint256 internal constant DEPOSIT = 1_000e18;
    uint256 internal constant REWARD = 70e18;
    uint256 internal constant START = 1_000_000;

    ERC20Mock internal vusd;
    SavingsVUSD internal vault;
    address internal alice = address(0xA11CE);
    address internal owner;

    function setUp() public {
        owner = address(this);
        vusd = new ERC20Mock();
        vault = new SavingsVUSD(vusd, owner, PERIOD);

        vm.warp(START);
        vusd.mint(alice, DEPOSIT);
        vm.startPrank(alice);
        vusd.approve(address(vault), DEPOSIT);
        vault.deposit(DEPOSIT, alice);
        vm.stopPrank();

        vusd.mint(owner, REWARD);
        vusd.approve(address(vault), REWARD);
        vault.notifyReward(REWARD);
    }

    /// @notice Access control: no address other than the owner can call an admin function.
    function check_AdminFunctionsAreOwnerOnly(address caller, uint256 value, uint8 which) public {
        vm.assume(caller != owner);
        bytes memory data;
        uint256 w = which % 5;
        if (w == 0) data = abi.encodeCall(SavingsVUSD.notifyReward, (value));
        else if (w == 1) data = abi.encodeCall(SavingsVUSD.setRewardPeriod, (value));
        else if (w == 2) data = abi.encodeCall(SavingsVUSD.pause, ());
        else if (w == 3) data = abi.encodeCall(SavingsVUSD.recoverExcess, (address(uint160(value))));
        else data = abi.encodeCall(SavingsVUSD.renounceOwnership, ());

        vm.prank(caller);
        (bool ok,) = address(vault).call(data);
        assert(!ok);
    }

    /// @notice Ownership can never be renounced, not even by the owner.
    function check_RenounceAlwaysReverts(address caller) public {
        vm.prank(caller);
        (bool ok,) = address(vault).call(abi.encodeCall(SavingsVUSD.renounceOwnership, ()));
        assert(!ok);
        assert(vault.owner() == owner);
    }

    /// @notice setRewardPeriod succeeds exactly for periods within [1 day, 30 days].
    function check_RewardPeriodBounds(uint256 period) public {
        bool inRange = period >= 1 days && period <= 30 days;
        (bool ok,) = address(vault).call(abi.encodeCall(SavingsVUSD.setRewardPeriod, (period)));
        assert(ok == inRange);
        if (ok) assert(vault.rewardPeriod() == period);
    }

    /// @notice A donation (vUSD sent directly) never moves totalAssets or the share price.
    function check_DonationDoesNotMovePrice(uint256 donation, uint256 elapsed) public {
        vm.assume(donation <= 1e30);
        vm.assume(elapsed <= 60 days);
        vm.warp(START + elapsed);
        uint256 assetsBefore = vault.totalAssets();
        uint256 supplyBefore = vault.totalSupply();

        vusd.mint(address(vault), donation);

        assert(vault.totalAssets() == assetsBefore);
        assert(vault.totalSupply() == supplyBefore);
    }

    /// @notice recoverExcess takes exactly the donated excess and nothing that backs shares.
    function check_RecoverExcessOnlyTakesDonations(uint256 donation, uint256 elapsed) public {
        vm.assume(donation > 0 && donation <= 1e30);
        vm.assume(elapsed <= 60 days);
        vm.warp(START + elapsed);
        vusd.mint(address(vault), donation);
        uint256 assetsBefore = vault.totalAssets();
        uint256 balanceBefore = vusd.balanceOf(address(vault));
        address to = address(0xBEEF);

        vault.recoverExcess(to);

        assert(vusd.balanceOf(to) == donation);
        assert(vusd.balanceOf(address(vault)) == balanceBefore - donation);
        assert(vault.totalAssets() == assetsBefore);
        assert(vault.totalAssets() <= vusd.balanceOf(address(vault)));
    }

    /// @notice Released rewards grow with time and never exceed what was notified; once the
    /// period ends, everything is released.
    function check_VestingIsBoundedAndMonotonic(uint256 t1, uint256 t2) public {
        vm.assume(t1 <= t2 && t2 <= 365 days);
        vm.warp(START + t1);
        uint256 assets1 = vault.totalAssets();
        uint256 unvested1 = vault.unvestedRewards();
        vm.warp(START + t2);
        uint256 assets2 = vault.totalAssets();

        assert(unvested1 <= REWARD);
        assert(assets1 >= DEPOSIT);
        assert(assets2 >= assets1);
        assert(assets2 <= DEPOSIT + REWARD);
        if (t2 >= PERIOD) assert(assets2 == DEPOSIT + REWARD);
    }

    /// @notice A new reward adds nothing to totalAssets at the moment it is notified (it only
    /// vests over time), so depositing right before it gives no instant gain.
    function check_NotifyRewardHasNoInstantEffect(uint256 amount, uint256 elapsed) public {
        vm.assume(amount > 0 && amount <= 1e30);
        vm.assume(elapsed <= 60 days);
        vm.warp(START + elapsed);
        uint256 assetsBefore = vault.totalAssets();

        vusd.mint(owner, amount);
        vusd.approve(address(vault), amount);
        vault.notifyReward(amount);

        // Rolling the unvested remainder into a new stream can round down by at most 1 wei.
        uint256 assetsAfter = vault.totalAssets();
        assert(assetsAfter <= assetsBefore && assetsBefore - assetsAfter <= 1);
    }

    /// @notice While paused, deposits and mints are refused and max* report zero.
    function check_PauseBlocksDeposits(address caller, uint256 assets) public {
        vault.pause();
        assert(vault.maxDeposit(caller) == 0);
        assert(vault.maxMint(caller) == 0);

        vm.prank(caller);
        (bool ok,) = address(vault).call(abi.encodeCall(SavingsVUSD.deposit, (assets, caller)));
        assert(!ok);
        vm.prank(caller);
        (ok,) = address(vault).call(abi.encodeCall(SavingsVUSD.mint, (assets, caller)));
        assert(!ok);
    }

    /// @notice A pause never traps funds: a depositor can always redeem all their shares.
    function check_PauseNeverBlocksWithdrawals(uint256 elapsed) public {
        vm.assume(elapsed <= 60 days);
        vm.warp(START + elapsed);
        vault.pause();
        uint256 shares = vault.balanceOf(alice);
        uint256 expected = vault.previewRedeem(shares);

        vm.prank(alice);
        uint256 assets = vault.redeem(shares, alice, alice);

        assert(assets == expected);
        assert(vusd.balanceOf(alice) == assets);
        assert(assets >= DEPOSIT - 1);
    }
}
