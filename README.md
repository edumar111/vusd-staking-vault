# vUSD Staking Vault (svUSD)

[![CI](https://github.com/edumar111/vusd-staking-vault/actions/workflows/test.yml/badge.svg)](https://github.com/edumar111/vusd-staking-vault/actions/workflows/test.yml)

**Stablecoin staking with real yield:** an ERC-4626 staking vault for **vUSD**, the stablecoin of [CollateralVault](https://github.com/edumar111/collateralVault) on **Arbitrum One**. Rewards stream linearly from protocol revenue and compound automatically into a liquid receipt token, svUSD.

**vUSD staking:** deposit vUSD, receive **svUSD**, and earn a share of the interest that CollateralVault borrowers pay. The yield is funded only by real protocol revenue, in the spirit of MakerDAO's sDAI: no new token is printed to pay it.

> **Unaudited demo.** The contract is extensively tested (unit, ERC-4626 property, fuzz, invariant, mutation and symbolic testing, plus fork tests against Arbitrum One) but has **not** been externally audited. Only deposit what you can afford to lose.

---

## Deployment (Arbitrum One)

| Contract | Address |
|---|---|
| **SavingsVUSD** (svUSD) | [`0x8b8BbFCFFe92140A63F10dC09B28fc516e179564`](https://arbiscan.io/address/0x8b8BbFCFFe92140A63F10dC09B28fc516e179564#code) |
| VaultUSD (vUSD, the deposited asset) | [`0xA07E235ed334e7ac3B1B1950496A6A45b68f780f`](https://arbiscan.io/address/0xA07E235ed334e7ac3B1B1950496A6A45b68f780f#code) |
| CollateralVault (mints vUSD) | [`0x4eF5d520A851f18f63dE3fe051592D981ED03F87`](https://arbiscan.io/address/0x4eF5d520A851f18f63dE3fe051592D981ED03F87#code) |
| VusdPsm (vUSD ↔ USDC 1:1, [repo](https://github.com/edumar111/vusd-psm-swap)) | [`0xF217783704cB00D3689Ea815a5923c72dd9Dd0DC`](https://arbiscan.io/address/0xF217783704cB00D3689Ea815a5923c72dd9Dd0DC#code) |
| **Owner / treasury** (2-of-3 Safe) | [`0x14aAD59c9451e179fbe1c9537655E6157424b051`](https://arbiscan.io/address/0x14aAD59c9451e179fbe1c9537655E6157424b051) |

Verified on Arbiscan; the on-chain bytecode matches this repository's build. Ownership was transferred to the Safe in two steps and accepted. Deployment record: [`deployments/42161.json`](deployments/42161.json) (L2 block 530,506,265). Reward period: **7 days**.

---

## Architecture

```mermaid
flowchart LR
    B[Borrower] -- "deposit ETH, borrow vUSD,<br/>repay with interest" --> CV[CollateralVault]
    CV -- "mint / burn" --> V[VaultUSD vUSD]
    CV -- "interest, minted as vUSD" --> S[Treasury Safe 2-of-3]
    S -- "notifyReward: part of the interest" --> SV[SavingsVUSD svUSD]
    U[Saver] -- "deposit vUSD / get svUSD" --> SV
    SV -- "redeem: vUSD + earnings" --> U
```

| Contract | Role |
|---|---|
| **CollateralVault** ([repo](https://github.com/edumar111/collateralVault)) | Lending protocol: users lock ETH and borrow vUSD, paying a 3.5% yearly stability fee. That interest is minted as vUSD to the treasury. |
| **VaultUSD (vUSD)** | Standard ERC-20 stablecoin (18 decimals). Only CollateralVault can mint and burn it. It is the **asset** of the savings vault. |
| **Treasury Safe** | 2-of-3 multisig that owns both vaults. It receives the interest, keeps a reserve, and periodically sends part of it to the savings vault as rewards. |
| **SavingsVUSD (svUSD)** | This repository. ERC-4626 vault: holds savers' vUSD and streams rewards to them. Its shares (svUSD, 24 decimals) grow in value as rewards vest. |

### Where the yield comes from
1. Borrowers pay interest on their vUSD loans; it accrues to the treasury Safe.
2. The Safe calls `notifyReward(amount)` with part of that interest. It keeps the rest as a reserve, which CollateralVault also uses so the last borrower can always close a position.
3. Each reward is **released linearly over 7 days**. Depositing right before a reward and withdrawing right after earns nothing; only time in the vault does.

Savers' yield can never exceed what borrowers actually pay, so the model stays sustainable.

### No separate "claim": rewards are inside the share price
svUSD is **auto-compounding**. Rewards are not paid out separately; they increase how much vUSD each svUSD is worth:

```
value of your svUSD = your shares × totalAssets() / totalSupply()
```

Example: you deposit 1,000 vUSD. The Safe adds a 70 vUSD reward and you are the only saver. After 7 days your svUSD is worth **1,070 vUSD**. Withdrawing *is* claiming: `redeem` returns your deposit plus everything earned, and `withdraw(70 vUSD)` takes only the earnings and leaves the rest saving. Earnings keep compounding, svUSD can be transferred (the earnings go with it), and any ERC-4626-aware wallet or protocol understands it.

### Is this staking?
Yes: it is **staking of vUSD**, in the form of a savings vault. You lock your vUSD in a contract and earn rewards for it. Compared with classic staking:

| | Classic staking | svUSD |
|---|---|---|
| Lock-up or unbonding period | Often | **None**: withdraw at any time |
| Rewards | Often a separate token, claimed manually | **vUSD itself**, compounded automatically into the share price |
| Where rewards come from | Often newly printed tokens (inflation) | **Real interest** paid by borrowers |
| Slashing (losing part of the stake) | Possible in network staking | **None** |
| Receipt token | Not always | **svUSD**, a transferable ERC-20 (like liquid staking tokens) |

### Staking mechanics: design choices
The design draws on the two main staking-reward models in DeFi and on the attacks known against them:

| Topic | Options in DeFi | Choice here, and why |
|---|---|---|
| **Reward accounting** | *Reward-per-token* (Synthetix `StakingRewards`): a global accumulator plus a checkpoint per staker, updated on every stake, withdraw and claim. *Exchange rate* (ERC-4626, sDAI, xSUSHI): rewards raise the value of each share | **Exchange rate.** No per-user state to keep in sync, so no checkpoint bugs. Rewards auto-compound and the receipt token is liquid and composable with any ERC-4626 integration |
| **Reward distribution** | Instant (the share price jumps on each top-up) or streamed over time | **Linear streaming** over `rewardPeriod` (1–30 days), like Synthetix's `rewardRate`/`periodFinish`. `totalAssets()` counts only vested rewards |
| **Overlapping rewards** | Reset the stream, or add the new reward on top of the remaining one | **Rollover:** the unvested remainder and the new amount stream together over a fresh period, so nothing is lost or released early |
| **Just-in-time staking** (stake right before a reward, unstake right after) | Lock-ups, withdrawal fees or streaming | **Streaming**, which defeats it without lock-ups: a JIT staker only earns for the seconds they stay |
| **Reward-stream griefing** (anyone stretching the stream with dust top-ups) | Restrict who may add rewards | `notifyReward` is **owner-only** (the treasury Safe) and requires stakers to exist |
| **Share inflation / first-depositor attack** | Dead shares, virtual shares, internal accounting | **Three defenses combined:** a 6-decimal virtual-share offset, internal accounting that ignores donations, and a revert on deposits worth 0 shares |
| **Source of yield** | Token emissions (inflationary) or protocol revenue | **Protocol revenue only:** the interest CollateralVault borrowers pay, so the yield is sustainable and capped by real income |

### How much do you earn per period?
The yield is **not fixed**: it depends on how much reward the Safe adds and on how much vUSD is staked.

**Per reward period (7 days):**
```
your earnings = reward of the period × your share of the vault
your share    = your svUSD / total svUSD
```
Example: the Safe adds **7 vUSD** for the week and the vault holds 1,000 vUSD. If you staked 100 vUSD (10% of the vault), you earn **0.7 vUSD that week**, released at 0.1 vUSD per day.

**Annual yield (APY), approximately:**
```
APY ≈ rewards added per year / vUSD staked in the vault
```
| Rewards per year | vUSD staked | Approximate APY |
|---|---|---|
| 31.5 vUSD | 500 | 6.3% |
| 31.5 vUSD | 1,000 | 3.15% |
| 31.5 vUSD | 200 | 15.75% |

**The ceiling:** savers can never earn more than borrowers pay. With CollateralVault's debt ceiling of 1,000 vUSD at a 3.5% stability fee, the protocol earns **at most 35 vUSD a year**. Sharing 90% of it (31.5 vUSD) and keeping 10% as a reserve gives the figures above. In equilibrium, savers stake until the APY matches what they can earn elsewhere in dollars (around 4–5% in late 2026), which is why the fee was set at 3.5%. The more vUSD is staked, the more the same reward is split, so the APY falls. These are symbolic amounts: the value of the project is the mechanism, not the money, and **no yield is promised**.

**Live rate, read from the chain:**
```
current APY ≈ rewardRate() × 31,536,000 / totalAssets()
```
`rewardRate()` is the vUSD released per second during the current period (0 when no reward is active) and 31,536,000 is the number of seconds in a year. The "Save" tab of the dApp will show this figure.

> **Current status:** no rewards have been added yet. The first one will come once there are borrowers paying interest and savers in the vault.

### Security design
| Risk | Defense |
|---|---|
| **First-depositor inflation attack** (donate to the vault so later depositors get 0 shares) | Internal accounting ignores vUSD sent directly; a 6-decimal virtual-share offset; deposits worth 0 shares revert |
| **Just-in-time reward capture** | Linear vesting of every reward |
| **Owner abuse** | The owner can only add rewards, set the reward period (1–30 days), pause **deposits** and recover vUSD sent by mistake (never depositors' funds). **Withdrawals can never be paused.** Renouncing ownership is disabled |
| **Rounding** | Always in favor of the vault |

---

## Usage

### 1. Get vUSD
Borrow it in the [CollateralVault dApp](https://collateral-vault-arbitrum.vercel.app): deposit ETH, borrow at least 10 vUSD. A "Save" tab for this vault is coming to the same dApp; until then, use Arbiscan as below.

### 2. Deposit (two transactions)
Amounts are in base units: vUSD has 18 decimals, so **10 vUSD = `10000000000000000000`**.

1. **Approve** the exact amount on the [vUSD contract → Write Contract](https://arbiscan.io/address/0xA07E235ed334e7ac3B1B1950496A6A45b68f780f#writeContract): `approve(spender = 0x8b8BbFCFFe92140A63F10dC09B28fc516e179564, amount = 10000000000000000000)`.
2. **Deposit** on the [SavingsVUSD contract → Write Contract](https://arbiscan.io/address/0x8b8BbFCFFe92140A63F10dC09B28fc516e179564#writeContract): `deposit(assets = 10000000000000000000, receiver = <your address>)`.

You receive svUSD. With 24 decimals, wallets show large share numbers: what matters is their **value in vUSD**.

### 3. Check your balance
On [Read Contract](https://arbiscan.io/address/0x8b8BbFCFFe92140A63F10dC09B28fc516e179564#readContract):
- `balanceOf(<your address>)`: your shares.
- `convertToAssets(<your shares>)`: what they are worth in vUSD now (divide by 10¹⁸).
- `maxWithdraw(<your address>)`: the vUSD you can withdraw.
- `rewardRate()` and `rewardEnd()`: vUSD released per second, and when the current reward period ends.

### 4. Withdraw (one transaction, no approval needed)
- **Everything:** `redeem(shares = <your balanceOf>, receiver = <your address>, owner = <your address>)`.
- **A vUSD amount** (for example, only your earnings): `withdraw(assets = <amount>, receiver = <your address>, owner = <your address>)`.

There are no lock-ups or withdrawal fees, and withdrawals work even if deposits are paused.

### From the command line
```shell
SV=0x8b8BbFCFFe92140A63F10dC09B28fc516e179564
VUSD=0xA07E235ed334e7ac3B1B1950496A6A45b68f780f
cast send $VUSD "approve(address,uint256)" $SV 10ether --account <wallet> --rpc-url arbitrum
cast send $SV "deposit(uint256,address)" 10ether <you> --account <wallet> --rpc-url arbitrum
cast call $SV "convertToAssets(uint256)(uint256)" $(cast call $SV "balanceOf(address)(uint256)" <you> --rpc-url arbitrum) --rpc-url arbitrum
cast send $SV "redeem(uint256,address,address)" <shares> <you> <you> --account <wallet> --rpc-url arbitrum
```
(`10ether` is cast shorthand for 10 × 10¹⁸.)

### For the owner (the Safe)
Add a reward from the Safe's Transaction Builder in one batch: `approve(SavingsVUSD, amount)` on vUSD, then `notifyReward(amount)` on SavingsVUSD. It requires at least one depositor, and the Safe should always keep a vUSD reserve for CollateralVault.

---

## Security

| Technique | Result |
|---|---|
| Unit, fuzz and fork tests | **62 tests**; **100% line, statement, branch and function coverage** |
| ERC-4626 compliance | a16z's [erc4626-tests](https://github.com/a16z/erc4626-tests) property suite: 26 properties, 50,000 inputs each in the deep campaign |
| Invariant testing | 5 invariants (vUSD conservation, solvency, supply, a share price that never decreases, bounded assets) over random deposits, mints, withdrawals, rewards, donations and time jumps; deep campaign of **200,000 calls** with 0 failures |
| Mutation testing (`slither-mutate`) | Every non-equivalent mutant killed; the gaps it exposed (exact period bounds, timestamps past 2106, zero deposits…) are closed by `test_Mutation_*` tests |
| Formal verification (Halmos) | 6 properties proven for all inputs: owner-only admin, ownership cannot be renounced, reward period bounds, donations never move the price, `recoverExcess` only takes donations, pause blocks deposits |
| Static analysis | Slither: 0 findings; `forge lint`: 0; Semgrep (Decurity rules): informational only |
| Manual review | Threat model and ERC-4626 checklist; no medium or high findings |
| Fork tests | Against the real vUSD and Safe, including a full rehearsal of the mainnet deployment |

### Known limitations
- **Rewards depend on the treasury:** they are topped up manually by the Safe, not streamed automatically from CollateralVault.
- **Orphaned rewards:** if every saver withdraws while a reward is still vesting, the unvested remainder stays locked in the vault (nobody gains or loses from it).
- **svUSD is only as sound as vUSD,** which depends on CollateralVault (capped at 1,000 vUSD of debt).
- **No timelock** on owner actions (bounded, and behind a 2-of-3 Safe). **Not upgradeable** by design.

---

## Development

```shell
git clone --recursive https://github.com/edumar111/vusd-staking-vault.git
cd vusd-staking-vault
forge build
forge test                    # fork tests are skipped unless ARBITRUM_RPC_URL is set
```

| Task | Command |
|---|---|
| Fork tests | set `ARBITRUM_RPC_URL` in `.env` (see `.env.example`), then `forge test --match-path 'test/fork/*'` |
| Deep fuzz campaign | `FOUNDRY_FUZZ_RUNS=50000 FOUNDRY_INVARIANT_RUNS=2000 FOUNDRY_INVARIANT_DEPTH=100 forge test --no-match-path 'test/fork/*'` (a16z `test_redeem`/`test_withdraw` also need `FOUNDRY_FUZZ_MAX_TEST_REJECTS=1000000`) |
| Coverage | `forge coverage --no-match-path 'test/{fork,gas}/*'` |
| Gas benchmark | `forge test --match-path test/gas/GasBenchmark.t.sol --isolate` (writes `snapshots/`) |
| Symbolic proofs | `FOUNDRY_DYNAMIC_TEST_LINKING=false halmos --contract SymbolicSavingsTest --solver z3` |
| Static analysis | `slither .` |

### Gas (optimizer on, 200 runs; each call as its own transaction)
| Operation | Gas |
|---|---|
| deposit (first / again / during a reward period) | 140,582 / 68,715 / 87,815 |
| withdraw (partial) / redeem (all) | 67,592 / 63,537 |
| notifyReward (first / next) | 60,477 / 59,510 |

State is packed into two storage slots: every deposit and withdrawal reads one, and only operations during a reward period read the second.

### Deploy
```shell
OWNER=<safe> forge script script/Deploy.s.sol --rpc-url arbitrum \
  --account deployer --sender <deployer> --broadcast --verify
```
The script starts a two-step ownership transfer to `OWNER` (refusing an address without code), takes an optional `REWARD_PERIOD_DAYS` (default 7) and writes `deployments/<chainId>.json` with the real L2 block.

## Repository layout
```
src/SavingsVUSD.sol          the vault
script/Deploy.s.sol          deployment script
test/
  SavingsVUSD.t.sol          unit, mutation-gap and fuzz tests
  ERC4626Properties.t.sol    a16z ERC-4626 property suite
  invariant/                 stateful fuzzing handler and invariants
  halmos/                    symbolic properties
  fork/                      Arbitrum One fork tests and deployment rehearsal
  gas/                       gas benchmark
deployments/                 deployment record
```

## License
MIT.
