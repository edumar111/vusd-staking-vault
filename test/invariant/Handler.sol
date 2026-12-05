// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {SavingsVUSD} from "../../src/SavingsVUSD.sol";

/// @notice Random but valid actions on the savings vault from a fixed set of actors.
contract Handler is Test {
    SavingsVUSD public immutable vault;
    ERC20Mock public immutable vusd;
    address public immutable owner;
    address[] public actors;

    // Ghost accounting
    uint256 public ghostDeposited;
    uint256 public ghostWithdrawn;
    uint256 public ghostNotified;
    uint256 public ghostDonated;
    uint256 public ghostLastPrice; // vUSD per 1e24 shares (one whole svUSD)
    bool public ghostPriceDecreased;

    constructor(SavingsVUSD vault_, ERC20Mock vusd_, address owner_) {
        vault = vault_;
        vusd = vusd_;
        owner = owner_;
        for (uint256 i = 0; i < 4; i++) {
            address a = makeAddr(string.concat("actor", vm.toString(i)));
            actors.push(a);
            vm.prank(a);
            vusd.approve(address(vault), type(uint256).max);
        }
        vm.prank(owner);
        vusd.approve(address(vault), type(uint256).max);
        ghostLastPrice = vault.convertToAssets(1e24);
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function deposit(uint256 seed, uint256 assets) external {
        address a = _actor(seed);
        uint256 max = vault.maxDeposit(a);
        if (max == 0) return;
        assets = bound(assets, 1, max < 1_000_000e18 ? max : 1_000_000e18);
        if (vault.previewDeposit(assets) == 0) return; // would revert with ZeroShares
        vusd.mint(a, assets);
        vm.prank(a);
        vault.deposit(assets, a);
        ghostDeposited += assets;
        _checkPrice();
    }

    function mint(uint256 seed, uint256 shares) external {
        address a = _actor(seed);
        uint256 max = vault.maxMint(a);
        if (max == 0) return;
        shares = bound(shares, 1, max < 1_000_000e24 ? max : 1_000_000e24);
        uint256 assets = vault.previewMint(shares);
        if (assets == 0) return;
        vusd.mint(a, assets);
        vm.prank(a);
        vault.mint(shares, a);
        ghostDeposited += assets;
        _checkPrice();
    }

    function withdraw(uint256 seed, uint256 assets) external {
        address a = _actor(seed);
        uint256 max = vault.maxWithdraw(a);
        if (max == 0) return;
        assets = bound(assets, 1, max);
        vm.prank(a);
        vault.withdraw(assets, a, a);
        ghostWithdrawn += assets;
        _checkPrice();
    }

    function redeem(uint256 seed, uint256 shares) external {
        address a = _actor(seed);
        uint256 max = vault.maxRedeem(a);
        if (max == 0) return;
        shares = bound(shares, 1, max);
        vm.prank(a);
        uint256 assets = vault.redeem(shares, a, a);
        ghostWithdrawn += assets;
        _checkPrice();
    }

    function notifyReward(uint256 amount) external {
        if (vault.totalSupply() == 0) return;
        uint256 room = vault.maxDeposit(owner); // rewards share the uint128 accounting limit
        if (room == 0) return;
        amount = bound(amount, 1, room < 100_000e18 ? room : 100_000e18);
        vusd.mint(owner, amount);
        vm.prank(owner);
        vault.notifyReward(amount);
        ghostNotified += amount;
        _checkPrice();
    }

    function donate(uint256 seed, uint256 amount) external {
        amount = bound(amount, 1, 100_000e18);
        address a = _actor(seed);
        vusd.mint(a, amount);
        vm.prank(a);
        vusd.transfer(address(vault), amount);
        ghostDonated += amount;
        _checkPrice();
    }

    function skipTime(uint256 seconds_) external {
        vm.warp(block.timestamp + bound(seconds_, 1, 10 days));
        _checkPrice();
    }

    function _checkPrice() internal {
        uint256 price = vault.convertToAssets(1e24);
        if (price < ghostLastPrice) ghostPriceDecreased = true;
        ghostLastPrice = price;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[bound(seed, 0, actors.length - 1)];
    }
}
