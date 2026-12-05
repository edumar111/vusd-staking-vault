// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC4626Test} from "erc4626-tests/ERC4626.test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {SavingsVUSD} from "../src/SavingsVUSD.sol";

/// @notice a16z's generalized ERC-4626 property tests (round trips, preview accuracy,
/// balance and allowance updates, max* never reverting, caller-independent conversions).
contract SavingsVUSDPropertiesTest is ERC4626Test {
    ERC20Mock internal vusd;
    SavingsVUSD internal vault;

    function setUp() public override {
        vusd = new ERC20Mock();
        vault = new SavingsVUSD(IERC20(address(vusd)), address(this), 7 days);
        _underlying_ = address(vusd);
        _vault_ = address(vault);
        _delta_ = 0;
        _vaultMayBeEmpty = true;
        _unlimitedAmount = false;
    }

    /// @dev a16z's harness mints fully random uint256 amounts to four users, which overflows the
    /// token supply and discards almost every input via vm.assume. Bounding them to realistic
    /// sizes (far above any real supply) keeps the same properties while wasting no runs.
    function setUpVault(Init memory init) public override {
        for (uint256 i = 0; i < N; i++) {
            init.share[i] = bound(init.share[i], 0, 1e30);
            init.asset[i] = bound(init.asset[i], 0, 1e30);
        }
        super.setUpVault(init);
    }

    /// @dev The default simulates yield by minting to (or burning from) the vault. This vault
    /// ignores direct transfers by design and can never lose assets, so yield is simulated the
    /// only way it happens here: a notified reward, fully vested.
    function setUpYield(Init memory init) public override {
        if (init.yield <= 0 || vault.totalSupply() == 0) return;
        uint256 amount = bound(uint256(init.yield), 1, 1e30);
        vusd.mint(address(this), amount);
        vusd.approve(address(vault), amount);
        vault.notifyReward(amount);
        vm.warp(block.timestamp + vault.rewardPeriod());
    }
}
