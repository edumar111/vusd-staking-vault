// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {SavingsVUSD} from "../../src/SavingsVUSD.sol";
import {Deploy} from "../../script/Deploy.s.sol";

/// @notice Rehearses the mainnet deployment on an Arbitrum One fork: the real script, the real
/// vUSD and the real treasury Safe, through acceptance and a first reward cycle.
/// Skipped unless ARBITRUM_RPC_URL is set.
contract DeployRehearsalTest is Test {
    IERC20 internal constant VUSD = IERC20(0xA07E235ed334e7ac3B1B1950496A6A45b68f780f);
    address internal constant SAFE = 0x14aAD59c9451e179fbe1c9537655E6157424b051;
    address internal constant DEPLOYER = 0x5A685864f789f24d81a8a98D3629B1FaeD820cdB;

    Deploy internal script;
    address internal alice = makeAddr("alice");

    function setUp() public {
        string memory rpc = vm.envOr("ARBITRUM_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.createSelectFork(rpc);
        script = new Deploy();
    }

    function _deploy() internal returns (SavingsVUSD) {
        return script.deploy(DEPLOYER, Deploy.Params({owner: SAFE, rewardPeriod: 7 days}));
    }

    function test_Fork_DeployStartsTwoStepTransferToSafe() public {
        SavingsVUSD vault = _deploy();
        assertEq(vault.asset(), address(VUSD));
        assertEq(vault.owner(), DEPLOYER);
        assertEq(vault.pendingOwner(), SAFE);
        assertEq(vault.rewardPeriod(), 7 days);
        assertEq(vault.decimals(), 24);
    }

    function test_Fork_FullLifecycleAfterSafeAccepts() public {
        SavingsVUSD vault = _deploy();

        vm.prank(SAFE);
        vault.acceptOwnership();
        assertEq(vault.owner(), SAFE);
        assertEq(vault.pendingOwner(), address(0));

        // The deployer has no admin power left.
        vm.prank(DEPLOYER);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, DEPLOYER));
        vault.pause();

        // Rewards need a depositor first.
        deal(address(VUSD), SAFE, 5e18);
        vm.startPrank(SAFE);
        VUSD.approve(address(vault), 5e18);
        vm.expectRevert(SavingsVUSD.NoDepositors.selector);
        vault.notifyReward(5e18);
        vm.stopPrank();

        deal(address(VUSD), alice, 20e18);
        vm.startPrank(alice);
        VUSD.approve(address(vault), 20e18);
        uint256 shares = vault.deposit(20e18, alice);
        vm.stopPrank();

        // First reward from the Safe: approve the exact amount, then notifyReward.
        vm.startPrank(SAFE);
        VUSD.approve(address(vault), 5e18);
        vault.notifyReward(5e18);
        vm.stopPrank();
        assertEq(VUSD.allowance(SAFE, address(vault)), 0);

        vm.warp(block.timestamp + 7 days);
        vm.prank(alice);
        uint256 out = vault.redeem(shares, alice, alice);
        assertApproxEqAbs(out, 25e18, 1e6);
    }

    function test_Fork_RejectsOwnerWithoutCode() public {
        vm.expectRevert("Deploy: OWNER is not a contract (Safe)");
        script.deploy(DEPLOYER, Deploy.Params({owner: makeAddr("typo"), rewardPeriod: 7 days}));
    }

    function test_Fork_RejectsInvalidRewardPeriod() public {
        vm.expectRevert(SavingsVUSD.InvalidRewardPeriod.selector);
        script.deploy(DEPLOYER, Deploy.Params({owner: SAFE, rewardPeriod: 31 days}));
    }
}
