# vUSD Savings Vault

An ERC-4626 savings vault for **vUSD**, the stablecoin of [CollateralVault](https://github.com/edumar111/collateralVault) on Arbitrum One.

Deposit vUSD, receive **svUSD**, and earn a share of the interest that CollateralVault borrowers pay — a sustainable yield funded only by real protocol revenue, in the spirit of MakerDAO's sDAI.

> **Status: in development.** Nothing is deployed yet.

## Planned design
- **ERC-4626** vault (OpenZeppelin v5) over vUSD, with a virtual-share offset against the first-depositor inflation attack.
- **Rewards stream linearly** over a fixed period after each top-up, so depositing right before a reward and withdrawing right after earns nothing.
- Rewards are funded by the CollateralVault treasury (a 2-of-3 Safe) from accrued interest, keeping a reserve.
- **Withdrawals can never be paused**; the owner can only pause deposits and top up rewards.

## Development
```shell
git clone --recursive https://github.com/edumar111/vusd-savings-vault.git
cd vusd-savings-vault
forge build
forge test
```

## License
MIT.
