// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SavingsVUSD} from "../../src/SavingsVUSD.sol";

/// @notice Runs against the real vUSD and the real treasury Safe on an Arbitrum One fork.
/// Skipped unless ARBITRUM_RPC_URL is set.
contract ArbitrumForkTest is Test {
    IERC20 internal constant VUSD = IERC20(0xA07E235ed334e7ac3B1B1950496A6A45b68f780f);
    address internal constant SAFE = 0x14aAD59c9451e179fbe1c9537655E6157424b051;

    SavingsVUSD internal vault;
    address internal alice = makeAddr("alice");

    function setUp() public {
        string memory rpc = vm.envOr("ARBITRUM_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.createSelectFork(rpc);
        vault = new SavingsVUSD(VUSD, SAFE, 7 days);
    }

    function test_Fork_RealTokenMetadata() public view {
        assertEq(IERC20Metadata(address(VUSD)).symbol(), "vUSD");
        assertEq(IERC20Metadata(address(VUSD)).decimals(), 18);
        assertEq(vault.asset(), address(VUSD));
        assertEq(vault.owner(), SAFE);
    }

    function test_Fork_DepositRewardRedeemWithRealVusd() public {
        deal(address(VUSD), alice, 100e18);
        deal(address(VUSD), SAFE, 10e18);

        vm.startPrank(alice);
        VUSD.approve(address(vault), 100e18);
        uint256 shares = vault.deposit(100e18, alice);
        vm.stopPrank();

        vm.startPrank(SAFE); // what the Safe's transaction would execute
        VUSD.approve(address(vault), 10e18);
        vault.notifyReward(10e18);
        vm.stopPrank();

        vm.warp(block.timestamp + 7 days);
        vm.prank(alice);
        uint256 out = vault.redeem(shares, alice, alice);
        assertApproxEqAbs(out, 110e18, 1e6);
        assertEq(VUSD.balanceOf(alice), out);
    }
}
