// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {SavingsVUSD} from "../../src/SavingsVUSD.sol";

/// @notice Realistic user flows for gas measurement. Run with:
///   forge test --match-path test/gas/GasBenchmark.t.sol --isolate
/// `--isolate` executes every top-level call as its own transaction, so the numbers include
/// the 21,000 base cost, calldata and cold storage, as on-chain. Results go to snapshots/.
contract GasBenchmarkTest is Test {
    ERC20Mock internal vusd;
    SavingsVUSD internal vault;
    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        vm.warp(1_000_000);
        vusd = new ERC20Mock();
        vault = new SavingsVUSD(vusd, owner, 7 days);
        vusd.mint(alice, 1_000e18);
        vusd.mint(bob, 1_000e18);
        vusd.mint(owner, 100e18);
        vm.prank(alice);
        vusd.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        vusd.approve(address(vault), type(uint256).max);
        vm.prank(owner);
        vusd.approve(address(vault), type(uint256).max);
    }

    /// @dev deposit -> reward -> deposit during the stream -> second reward (rolls over)
    /// -> partial withdraw -> full redeem
    function test_Gas_SaverLifecycle() public {
        vm.startSnapshotGas("deposit_first");
        vm.prank(alice);
        vault.deposit(500e18, alice); // first deposit into an empty vault
        vm.stopSnapshotGas();

        vm.startSnapshotGas("notifyReward_first");
        vm.prank(owner);
        vault.notifyReward(10e18);
        vm.stopSnapshotGas();

        vm.warp(block.timestamp + 1 days);
        vm.startSnapshotGas("deposit_during_stream");
        vm.prank(bob);
        vault.deposit(300e18, bob); // new holder while rewards vest
        vm.stopSnapshotGas();

        vm.warp(block.timestamp + 1 days);
        vm.startSnapshotGas("deposit_again");
        vm.prank(alice);
        vault.deposit(100e18, alice);
        vm.stopSnapshotGas();

        vm.warp(block.timestamp + 1 days);
        vm.startSnapshotGas("notifyReward_rollover");
        vm.prank(owner);
        vault.notifyReward(10e18); // rolls the unvested part into a new stream
        vm.stopSnapshotGas();

        vm.warp(block.timestamp + 1 days);
        vm.startSnapshotGas("withdraw_partial");
        vm.prank(alice);
        vault.withdraw(50e18, alice, alice);
        vm.stopSnapshotGas();

        vm.warp(block.timestamp + 10 days); // stream finished
        uint256 shares = vault.balanceOf(bob);
        vm.startSnapshotGas("redeem_all_after_stream");
        vm.prank(bob);
        vault.redeem(shares, bob, bob);
        vm.stopSnapshotGas();
    }
}
