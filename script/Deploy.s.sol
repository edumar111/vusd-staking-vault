// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SavingsVUSD} from "../src/SavingsVUSD.sol";

/// @notice Deploys SavingsVUSD over the live vUSD on Arbitrum One.
///
/// Environment (all optional):
///   OWNER              - final owner, normally the treasury Safe. Gets a pending two-step
///                        transfer it must accept with acceptOwnership(), so a wrong address
///                        can never take control. Defaults to the deployer (no transfer).
///   REWARD_PERIOD_DAYS - vesting length of each reward, 1 to 30 days. Defaults to 7.
///
/// Usage:
///   forge script script/Deploy.s.sol --rpc-url arbitrum --sender <deployer>             # simulate
///   forge script script/Deploy.s.sol --rpc-url arbitrum --account deployer \
///     --sender <deployer> --broadcast --verify
contract Deploy is Script {
    /// @notice vUSD of the active CollateralVault (v2) on Arbitrum One.
    address public constant VUSD_ARBITRUM_ONE = 0xA07E235ed334e7ac3B1B1950496A6A45b68f780f;
    uint256 public constant DEFAULT_REWARD_PERIOD = 7 days;

    struct Params {
        address owner;
        uint256 rewardPeriod; // seconds
    }

    /// @notice Entry point for `forge script`: deploys from the --sender account with
    /// parameters read from the environment.
    function run() external returns (SavingsVUSD) {
        return deploy(msg.sender, paramsFromEnv(msg.sender));
    }

    /// @notice OWNER and REWARD_PERIOD_DAYS with their defaults. Tests pass Params directly:
    /// environment variables are process-wide and tests run in parallel.
    function paramsFromEnv(address deployer) public view returns (Params memory p) {
        p.owner = vm.envOr("OWNER", deployer);
        p.rewardPeriod = vm.envOr("REWARD_PERIOD_DAYS", DEFAULT_REWARD_PERIOD / 1 days) * 1 days;
    }

    /// @notice Deploys from `deployer`. Public so tests can call it without pranks.
    function deploy(address deployer, Params memory p) public returns (SavingsVUSD vault) {
        address vusd = vusdAddress(block.chainid);
        // A typo in OWNER must not hand the vault to an address without a Safe behind it.
        if (p.owner != deployer) require(p.owner.code.length > 0, "Deploy: OWNER is not a contract (Safe)");

        vm.startBroadcast(deployer);
        vault = new SavingsVUSD(IERC20(vusd), deployer, p.rewardPeriod);
        if (p.owner != deployer) vault.transferOwnership(p.owner);
        vm.stopBroadcast();

        _checkDeployment(vault, vusd, deployer, p);
        _log(vault, deployer, p);
        // Only record real deployments, not simulations or tests.
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) _writeDeployment(vault, p);
    }

    function vusdAddress(uint256 chainId) public pure returns (address) {
        if (chainId == 42161) return VUSD_ARBITRUM_ONE;
        revert("Deploy: unsupported chain");
    }

    function _checkDeployment(SavingsVUSD vault, address vusd, address deployer, Params memory p) internal view {
        require(vault.asset() == vusd, "wrong asset");
        require(keccak256(bytes(IERC20Metadata(vusd).symbol())) == keccak256("vUSD"), "asset is not vUSD");
        require(vault.decimals() == 24, "unexpected decimals");
        require(vault.rewardPeriod() == p.rewardPeriod, "wrong reward period");
        require(vault.totalSupply() == 0 && vault.totalAssets() == 0, "vault not empty");
        require(!vault.paused(), "paused");
        require(vault.owner() == deployer, "owner changed before acceptance");
        if (p.owner != deployer) require(vault.pendingOwner() == p.owner, "transfer not started");
    }

    function _log(SavingsVUSD vault, address deployer, Params memory p) internal view {
        console.log("Chain id:          ", block.chainid);
        console.log("Deployer:          ", deployer);
        console.log("SavingsVUSD:       ", address(vault));
        console.log("Asset (vUSD):      ", vault.asset());
        console.log("Owner (pending):   ", p.owner);
        console.log("Reward period (d): ", p.rewardPeriod / 1 days);
        if (p.owner != deployer) {
            console.log("NEXT STEP: call acceptOwnership() on SavingsVUSD from the owner (Safe).");
        }
    }

    /// @dev The chain's own block number, asked from the RPC node: inside the EVM, Arbitrum's
    /// block.number is the L1 block. It is the head when the script ran, so the vault was
    /// created at or after it: a safe `fromBlock` for indexing its events.
    function _l2BlockNumber() internal returns (uint256 n) {
        bytes memory raw = vm.rpc("eth_blockNumber", "[]");
        for (uint256 i = 0; i < raw.length; i++) {
            n = (n << 8) | uint8(raw[i]);
        }
    }

    function _writeDeployment(SavingsVUSD vault, Params memory p) internal {
        string memory key = "deployment";
        vm.serializeUint(key, "chainId", block.chainid);
        // On Arbitrum, block.number is the L1 (Ethereum) block. Record both, clearly named.
        vm.serializeUint(key, "l1BlockNumber", block.number);
        vm.serializeUint(key, "l2BlockNumber", _l2BlockNumber());
        vm.serializeAddress(key, "savingsVUSD", address(vault));
        vm.serializeAddress(key, "vaultUSD", vault.asset());
        vm.serializeUint(key, "rewardPeriod", p.rewardPeriod);
        string memory json = vm.serializeAddress(key, "owner", p.owner);

        string memory path = string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json");
        vm.writeJson(json, path);
        console.log("Saved to:          ", path);
    }
}
