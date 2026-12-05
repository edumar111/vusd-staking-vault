// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {SavingsVUSD} from "../../src/SavingsVUSD.sol";
import {Handler} from "./Handler.sol";

/// forge-config: default.invariant.fail-on-revert = true
contract SavingsVUSDInvariantTest is Test {
    SavingsVUSD internal vault;
    ERC20Mock internal vusd;
    Handler internal handler;
    address internal owner = makeAddr("safe");

    function setUp() public {
        vm.warp(1_000_000);
        vusd = new ERC20Mock();
        vault = new SavingsVUSD(IERC20(address(vusd)), owner, 7 days);
        handler = new Handler(vault, vusd, owner);
        targetContract(address(handler));
    }

    /// @notice Every vUSD in the vault is accounted for: deposits + rewards + donations - withdrawals.
    function invariant_BalanceConservation() public view {
        assertEq(
            vusd.balanceOf(address(vault)),
            handler.ghostDeposited() + handler.ghostNotified() + handler.ghostDonated() - handler.ghostWithdrawn()
        );
    }

    /// @notice Donations never count toward the share price; unvested rewards don't either yet.
    function invariant_TotalAssetsBounded() public view {
        uint256 accounted = handler.ghostDeposited() + handler.ghostNotified() - handler.ghostWithdrawn();
        assertEq(vault.totalAssets() + vault.unvestedRewards(), accounted);
        assertLe(vault.unvestedRewards(), vault.lockedRewards());
    }

    /// @notice Solvent: all holders together can always redeem no more than the vault holds.
    function invariant_Solvent() public view {
        uint256 owed;
        for (uint256 i = 0; i < handler.actorCount(); i++) {
            owed += vault.convertToAssets(vault.balanceOf(handler.actors(i)));
        }
        assertLe(owed, vault.totalAssets());
        assertLe(vault.totalAssets(), vusd.balanceOf(address(vault)));
    }

    /// @notice Shares are only held by actors (no leakage).
    function invariant_SupplyMatchesBalances() public view {
        uint256 sum;
        for (uint256 i = 0; i < handler.actorCount(); i++) {
            sum += vault.balanceOf(handler.actors(i));
        }
        assertEq(vault.totalSupply(), sum);
    }

    /// @notice The value of one svUSD never goes down: deposits, withdrawals and donations cannot
    /// dilute holders, and rewards only add value.
    function invariant_SharePriceNeverDecreases() public view {
        assertFalse(handler.ghostPriceDecreased());
    }
}
