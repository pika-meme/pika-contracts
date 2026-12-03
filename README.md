# Pika contracts on OpenFour

[中文](README.zh-CN.md)

Protocol **12**, contracts **v13.7.0**, exported from `johnyjt/pika` commit `45738b9d`.
This repository contains the source and focused tests submitted for OpenFour review, and the BSC mainnet deployment
(next section). It does not contain production credentials, server code, or operational tooling. The descriptions below
refer to this source snapshot.

## BSC mainnet deployment (2026-11-12)

Deployed with `run()` of `script/DeployPikaMainnet.s.sol` from the `v13.0.0` contract sources. The deployment script
changed in two ways after `v13.0.0` (end of this section); the contract sources did not, so there is no new tag. All 36
transactions succeeded, blocks 133174813–133174956. The runtime bytecode of the four reviewed contracts on chain equals
this repository's `npx hardhat compile` output (solc 0.8.24, paris, viaIR, 200 runs) byte for byte, apart from the
immutables written at construction. Every address, role and transaction hash is in
[deployments/pika-bsc-mainnet-2026-11-12.json](deployments/pika-bsc-mainnet-2026-11-12.json).

**For Four.meme to list in the mainnet Registry:**

| Call | Entry |
| --- | --- |
| `upsertTokenImpl` | `token.pika` → `0x8157708A9dd2e49B7fF50DA75F64AD61A481E800` (`PikaToken`) |
| `upsertModule` | `module.token.pika` (kind 0) → `0x072B4B72E984FF312E7e6Ed6f94AEa3c08d3F5ab` (`PikaTokenModule`) |
| `upsertModule` | `module.migrate.pika_infinity` (kind 4) → `0xC95941Be322bA976547aA7950743f5c149Cdaa9F` (`PikaMigrateModule`) |
| `upsertPreset` | vault / curve / trade: the listed standard `VAULT_BASIC` / `CURVE_BONDING` / `TRADE_SIMPLE`; `customDataId` 0; validator the hub `0x08C9768cf1DfddD5CB6de41052D338954Bd9e7e7`; author `0xcc9C0956fF06efE7CA9F6B44fF68B2161C0Aa877`; `active`, `createEnabled` |
| `FeeRouter.setPresetFeeConfig` | protocol 0.5% + developer 0.5% (as Creator Incentives), partner share 50% |

The preset id is `1778027615737` (author `0xcc9C0956fF06efE7CA9F6B44fF68B2161C0Aa877`). On 2026-11-13 the Safe ran the hub's `setPreset(1778027615737, true)` through the owner timelock (tx [`0xb40370ca…3c545f`](https://bscscan.com/tx/0xb40370cabaec45272b606d18f72af5a26317a2d7a3d67d4ddf6527f2a43c545f), block 133283662); creation opens once Four.meme lists the preset in the Registry.

**Other contracts**: owner timelock `0xf466Eaf2E084794d29F1dfAaa845886578EbC8e9`, template upgrade timelock
`0x0539668f5B8820c2d2151a035C848Ba5F836619C` (both delays 0; proposer, executor and canceller are the 2-of-3 Safe
`0xcc9C0956fF06efE7CA9F6B44fF68B2161C0Aa877`, also the treasury and the guardian), `PikaGuard`
`0x90497a59EEb0B577AbaDC5d5Cb6033a1578EC8C8`, app registry `0x93c666e75b5c3770bF08cA908c1C725138ae4f20` (keeper: the
deployer `0x954BEcdbCf363e143A013169cc5168Fcd270Ba25`), burn sink `0x4C79D5e1A2e939d840912c7a4F2bD472E9b43c42`,
dividend sink `0x39e6101A68547B458eEd54D5f83617F77844f3dd`, liquidity sink
`0xC573F6DC36fEFbE427710001C35131fc6ECB070E`, router `0xf626d0228A4c27072774C1660d3141ADCD000584`, hook
`0x1A6F3c958d8E98d478eA382a2622A786A3195739`, order deployer `0x3020d22129FCC0c5092a7F035F7d7FBdc80b7996`, trade lens
`0xD514b39216C3BaafbE05f98bd16F25E5c8Bb928E`; the position manager is Pancake's `CLPositionManager`
`0x55f4c8abA71A1e923edC303eb4fEfF14608cC226`. OpenFour mainnet Registry `0x912CEf0C3aE9Ab6eB3Ec87cab69371cFb317Ab94`,
Core `0xebe7b6C1089D9F72aD07f34E36d898e44E5e27f3`.

**Deployment-script changes after `v13.0.0`** (only `script/DeployPikaMainnet.s.sol` and
`test/fork/DeployPikaMainnet.t.sol`): the CONFIG holds the addresses above; the pre-flight checks let the guardian be
one of the Safes (never the deployer or the keeper) and let the keeper be the deployer, which keeps only the keeper role
after the deployment; the fork test covers that shape. The mainnet fork tests pass.

**Not deployed: the v13.1.0 additions, their v13.2.0 to v13.5.0 and v13.7.0 fixes and v13.6.0's dividend template v16.** The hook's trade feed and the FOMOX / LUCKYX
templates (see "v13.1.0 changes since v13.0.0" and the two sections after it) are not deployed on mainnet; a BSC testnet
deployment of the v13.1.0 version exists for trials only. The mainnet hook above is the v13.0.0 hook without the
feed, the app registry lists only the three default templates, and no live contract has been changed for them.

## Review scope

| Contract | Role | Source |
| --- | --- | --- |
| `PikaToken` | Fixed-supply token implementation, cloned by Core (EIP-1167); tag `token.pika` | `src/pika-launch/PikaToken.sol` |
| `PikaTokenModule` | Initializes the token; tag `module.token.pika` | `src/pika-launch/openfour/PikaTokenModule.sol` |
| `PikaMigrateModule` | Moves a sold-out launch into Infinity; tag `module.migrate.pika_infinity` | `src/pika-launch/openfour/PikaMigrateModule.sol` |
| `PikaLaunchFactory` | Preset validator, trusted launch registry, graduation hub | `src/pika-launch/PikaLaunchFactory.sol` |

OpenFour supplies the registered `module.vault.standard` (`VAULT_BASIC`), `module.curve.bonding`
(`CURVE_BONDING`) and `module.trade.simple` (`TRADE_SIMPLE`) modules. There is no custom-data module.
Core, Registry, Tools, FeeRouter, the production curve and trade module are external dependencies, not audited source
in this repository. Their public interfaces and the reference standard vault are included under `src/openfour/`.

All Pika outer-market code is included so the review can follow the four reviewed contracts' complete call graph:

- `src/pika-market/`: Infinity hook (with the per-trade app feed since v13.1.0) and limit-order manager.
- `src/pika-apps/`: App registry; burn, dividend and liquidity templates; since v13.1.0 the optional FOMOX and LUCKYX
  prize templates, their shared base and the trade-app interface `interfaces/IPikaTradeApps.sol`.
- `src/common/`: guardian seat, fee math and burned-liquidity minting.
- `src/pika-launch/`: hub, token, modules, router, order-manager deployer and trade lens.
- `script/`: only the deployment scripts/helpers used by the fork tests.
- `lib/`: pinned git submodules; OpenZeppelin is **5.4.0** for Pika, while the vendored OpenFour token uses **4.9.6**.

`OpenFourToken._beforeTokenTransfer` is virtual so Pika can override the standard migrated-pool restriction.
Pika has no venue lock; its migrate module does not populate that pool list. The standard vault copy is used by
local tests; real launches use the registered OpenFour vault.

## Lifecycle and fund flows

1. The creator calls OpenFour `Core.createToken(createArgs, signature)`. The hub validates the preset, supply,
   quote, target, fee rates and parameter shape. Core deploys the token and module instances atomically.
2. During initialization the token registers with the hub, binds its apps, and pins the current outer components.
   The hub admits only EIP-1167 clones of allowed Pika implementations. The full supply is minted to OpenFour's vault.
3. Core runs the inner buys and sells on the bonding curve. The sale allocation is **80%** of supply; OpenFour's
   FeeRouter handles inner-market fees. There is no Pika per-address purchase cap.
4. The standard vault reports sold out with at most **one whole token** remaining for sale. Core calls the migrate
   module, which transfers the vault's tokens and quote to the hub. Graduation checks the trusted Core's actual
   record, allowed preset, calling migrate module, sold-out state, available balances and an unlocked Infinity vault.
5. The hub initializes the launch pool, deploys its order manager, and credits **1% of the actual raise** to the
   creator's claimable quote fees. **20% of supply + 98% of the actual raise** fund a full-range Pancake Infinity
   `CLPositionManager` NFT minted directly to `0x000000000000000000000000000000000000dEaD`.
6. Treasury debt already owed in either asset is reserved throughout graduation, including when the launch token
   is itself another launch's quote. Only unreserved unsold/rounding meme is sent to the burn address. Remaining
   unreserved quote, including extra vault receipts, is booked
   as `pendingTreasuryQuote`. Anyone may trigger its payment to the treasury. The pool then opens for trading.

The NFT owner cannot be recovered; Pika has no entry to withdraw the graduation liquidity. This relies on the
configured official position manager and Infinity contracts. The pool uses tick spacing **50**, full range
**[-887250, 887250]**, and **zero LP fee**.

## Admission and fees

- Default supply is **1,000,000,000 tokens**, with 18 decimals. An owner-configured supply must be between
  `MIN_SUPPLY = 1_000_000 ether` and `1e36` smallest units. The lower bound limits the one-token sale remainder's
  missing raise to approximately **5 ppm**, apart from quote-unit rounding.
- Supply and the 80/20 allocation are checked at creation. The quote must be enabled, with recorded decimals
  between 6 and 18. The configured target floor is `targetFloor(decimals) = 10 ** decimals / 1000`
  (0.001 quote units; `1e15` for 18 decimals and `1e3` for 6 decimals); the per-quote minimum can be higher.
  Creation checks representable liquidity and an opening sqrt price at least 20,000 times away from either
  protocol edge, matching the graduation mint's 99.99% minimum utilization check.
- Quote accounting assumes plain, non-rebasing ERC20 transfers without transfer taxes; quote admission is an owner responsibility.
- Only `tokenParams` carries creator configuration. Vault, curve, trade, migrate and custom-data parameters are empty.
- Each outer direction charges a **0.3% platform fee** plus a fixed project fee; the sum of configured rates is at
  most **10%**. Platform fees are always quote. Buy project fees are meme output; sell project fees are quote output.
- The platform receives **10% of the project fee**. The rest goes to bound app slots and the creator's remainder.
  Trading only books fees. `pushFees` transfers and notifies apps atomically; a failed transfer/notification rolls
  the entire push back. Already-accrued creator claims can survive a failed automatic push. `pushPlatformFees`
  (v12.12.0) pays only the platform fee and the platform's cut to the treasury, calls no app and does not move
  `lastPushAt`, so a reverting app template cannot hold the platform's part back.
- The hook charges any router/locker using the launch pool. Other pools and venues remain available to the token.
  Full-range liquidity is open to third parties; other ranges must be created by the launch's order manager, which
  charges order fees on claim. A fully converted order can convert back until `settle` removes its position.
- Since v13.1.0 a hook can also report every launch-pool swap to at most two of the launch's trade apps (FOMOX,
  LUCKYX), after the fees are taken, each with a fixed gas stipend (300,000 since v13.2.0, 250,000 in v13.1.0) inside
  `try`; a failing app never fails the swap. Launches without such apps pay nothing extra per swap. See "v13.1.0
  changes since v13.0.0".

## v13.7.0 changes since v13.6.0

Only the FOMOX template changed (`PikaFomoxApp` `VERSION` 3). The four audited and registered contracts, the other
templates and the hook are unchanged. Not deployed on testnet or mainnet: going live is an `upgradeTemplate` by the
template upgrade timelock (the BSC testnet runs version 2).

- **A buy never brings the round's end forward.** A valid buy sets the deadline to now + the current countdown, and
  since version 3 only when that is later than the deadline already set. The countdown loses a `shrinkStep` for every
  full `shrinkInterval` the round has run, so in version 2 a buy just past a shrink could end the round sooner than the
  buy before it had left it, by up to one `shrinkStep` (at most 600 s): the buyer became the last buyer and cut the
  time the others had to answer (internal audit of 2026-12-03).
- **Nothing else moves.** `BuyRecorded` still reports the deadline in force after the buy and the countdown of the
  current step; no event, function or storage slot changed. Parameter ranges are as before (the shortest countdown
  `minT` is still 30 s to `t0` on chain; the platform's create page and server now ask for at least 60 s).

## v13.6.0 changes since v13.5.0

Only the dividend template changed (`PikaDividendApp` `VERSION` 16, "dividend token"). The four audited and registered
contracts, the other templates and the hook are unchanged. Not deployed on testnet or mainnet: going live is an
`upgradeTemplate` by the template upgrade timelock.

- **One dividend asset per launch.** Launch parameters may be 64 bytes, `abi.encode(uint256 minHolding, uint8 payout)`:
  payout 0 shares only the quote asset, 1 only the launch token; other values revert. 32-byte parameters (every launch
  before v16) keep sharing both assets. `payoutOf(token)`: 0 both, 1 quote, 2 token.
- **The other asset waits for a conversion.** The token still pushes project fees per asset (buy fees in the token, sell
  fees in the quote). Fees not in the dividend asset go to `unconverted[token][asset]`, with `unconvertedSince` as the
  start, and stay out of the release window. The keeper's `convert(token, amountIn, minOut, deadline)` swaps them on the
  launch's own pool through its router (the keeper names the minimum output; any part at a time, at least 1/100 of a
  unit of the input; refused while the template is paused) and books the output as dividends, reported with the
  existing `Dispatched`. `previewSwap` and `poolPrice` are the sinks' views, for the keeper's minimum.
- **Seven-day fallback.** What waits `CONVERT_FALLBACK_DELAY` (7 days) without a conversion can be booked in its own
  asset by anyone through `bookUnconverted(token)`, also while paused, reported with the existing
  `UnclaimedReclaimed` with the template itself as the account. A single-asset launch may therefore pay the other asset
  after a fallback; `claim` still returns both. `fallbackAt(token, asset)` says when.
- **Storage**: three mappings appended (`payoutOf`, `unconverted`, `unconvertedSince`), nothing else moved. On a BSC
  mainnet fork the live dividend proxy was upgraded to v16 and the whole live mainnet suite passed, plus a quote
  conversion and a token-payout fallback scenario (`test/mainnet-live/PikaDividendV16LiveFork.t.sol` in the main
  repository).
- **Trust**: the keeper must name an honest minimum output, as for the burn and liquidity sinks; it cannot take the
  fees, and the output can only be booked as dividends. If it never converts, anyone pays the fees out in their own
  asset after seven days.

## v13.5.0 changes since v13.4.0

Only LUCKYX changed (`PikaLuckyxApp` `VERSION` 5 and the new linked library `PikaLuckyxDraw`); nothing else, and nothing
of v13.1.0 to v13.5.0 is on mainnet.

- **VRF paid per request.** Requests go through Chainlink's VRF v2.5 wrapper (direct funding, `0x4715…Ac94` on BSC and
  BSC testnet) instead of a subscription: `requestDraw` and `redraw` are `payable`, forward the wrapper's
  `calculateRequestPriceNative` (at the transaction's gas price) to `requestRandomWordsInNative` and refund the rest to
  the caller in the same call; the template keeps no BNB. `vrf.coordinator` now names the wrapper (`keyHash` and
  `subId` are kept for the layout only, `nativePayment` must be true, callback gas 500,000 to 2,400,000). A keeper's
  request is reimbursed from the pool as before (`vrf` + `op`, at most 10%); anyone else pays its own and gets nothing
  from the pool.
- **Keeper redraw.** When a word's callback leaves prizes undrawn while some tickets of the period have not been
  examined, a keeper may `redraw` (at most `MAX_REDRAWS` = 3 times a period): a new word, unknown until its own
  callback, draws the remaining prizes from tickets no earlier word of the period examined (a bitmap `examinedBits`
  and `progress`, appended to storage). Earlier winners stand. `retryDraw` was merged into `redraw` (a request with no
  answer for an hour is asked again). A stalled redraw does not hold the period: after an hour anyone may `payout`
  the winners drawn so far; `abandonDraw` only voids a first word.
- **Library and size.** The draw moved into the public library `PikaLuckyxDraw` (delegatecall from the callback, on
  the template's storage) to stay under EIP-170; `config()` and `ticketAt()` were removed and `canRedraw(token)` added.
  Release bytecode: `PikaLuckyxApp` 24,432 bytes, `PikaLuckyxDraw` about 3,100 bytes.
- **Gas.** Budget 42 (14 full checks per word), gas guard 180,000. Worst measured first word from cold storage with every
  slot fresh and some winners (release bytecode): 463,777 gas, budget-bound (a budget of 45 is still budget-bound at
  481,790); a cold redraw over 1,000 tickets: about 305,000.
- **Independent review (2026-12-01).** One medium finding fixed before this export: a redraw's word that examined every
  remaining ticket left the earlier progress, so another redraw could examine tickets already found short. Every
  redraw's word now records its progress. Accepted: a keeper may retry an unanswered request after an hour (it is
  trusted not to use a late answer it sees in the mempool), and up to five reimbursements a period (each at most 10%).
- **Upgrade from version 4:** no period may be drawing or drawn; upgrade, then `setVrfConfig` with the wrapper (both
  batches before draws work again).

## v13.4.0 changes since v13.3.0

Only `PikaLuckyxApp` changed (`VERSION` 4); nothing else, and nothing of v13.1.0 to v13.4.0 is on mainnet.

- **Smaller VRF callback.** On BSC testnet the v13.3.0 draw got no answer: Chainlink fulfils a request only while the
  subscription holds its maximum fee, by Chainlink's documented formula the lane's highest gas price × (verification gas +
  callback gas limit) × (1 + premium): about 0.84 BNB on BNB Chain's cheapest (200 gwei) lane with 2,500,000 callback
  gas. (Observed afterwards on testnet: the same request was answered once the subscription held 0.0515 tBNB, far
  below that formula's 0.21 tBNB, so the actual requirement is lower than estimated.) Now
  `DRAW_BUDGET` is 60 (at most 20 full checks), `MIN_CALLBACK_GAS` 500,000 and the gas guard leaves 100,000
  (`DRAW_RESERVE_GAS`); the VRF settings should give 500,000 (about 0.2 BNB held back on mainnet). Worst measured draw
  from cold storage: about 380,000 gas, so the budget binds before the guard.
- **Trade-off.** When most ticket holders no longer hold, fewer prizes are found: with 1,000 tickets, six prizes and
  twenty words, 84, 40 and 21 of 120 prizes at 80%, 90% and 95% non-holders (v13.3.0: 120, 96, 45). Prizes not found
  stay in the pool.
- **Upgrade from version 3:** its `setVrfConfig` refuses less than 1,000,000, so run the template upgrade first and
  `setVrfConfig(500,000)` after it.

## v13.3.0 changes since v13.2.0

Only `PikaLuckyxApp` changed (`VERSION` 3); the hook, FOMOX, the shared base and **the four reviewed contracts did not
change**. Nothing of v13.1.0 to v13.3.0 is on mainnet.

- **The draw runs in the VRF callback.** v13.2.0 drew the winners in `payout`, after the random word was public, so a
  player with one wallet per ticket could leave them all empty and fund only the wallet the word would pick. Now
  `rawFulfillRandomWords` draws the winners in the coordinator's transaction, the one that reveals the word, and
  stores their ticket indexes (one slot, `picks`; `drawnOf(token)`); `payout` only pays them, and winners need not
  hold any longer. The holding check is read before the word is known. Residual: the fulfilment is permissionless,
  so a party that sees the oracle's pending proof can still front-run it (moving tokens into the drawn wallets, even
  borrowed ones, in the same block before the fulfilment).
- **Balance-only eligibility.** Sales are no longer recorded (no `soldPeriod`, no `Disqualified` from LUCKYX); a ticket
  wins only if its holder's balance, when the word arrives, is at least what its tickets' buys delivered in the period
  (`holderOf(token, account)` returns tickets, that amount and whether it is held). `Holder.unusedSoldPeriod` keeps
  the storage layout; `picks` is appended.
- **Bounded callback.** `DRAW_BUDGET` 350 (a ticket of an account that already won costs 1, any other 3: at most 116
  full checks), 24 random attempts per prize then one shared scan, as before. A gas guard stops examining tickets
  when less than 150,000 gas is left, so the callback always completes and stores its result. Worst measured draw
  from cold storage (release bytecode): 1,855,870 gas; the VRF settings should give 2,500,000 (the BSC coordinators'
  maximum), and `setVrfConfig` and `requestDraw` refuse less than 1,000,000 (a proxy upgraded from version 1 or 2
  cannot draw until its VRF settings are set again). Payout is now about 49,000 to 245,000 gas.
- **`abandonDraw`** ends only a draw that got no answer within `DRAW_TIMEOUT`; a drawn period's winners are fixed and
  anyone may pay them after the keeper's window.
- **Upgrade from version 1 or 2:** pay out every drawn period and let pending requests resolve first (a period drawn
  under the old version has no stored picks), then upgrade and set the VRF callback gas in the same batch.

## v13.2.0 changes since v13.1.0

Fixes to the FOMOX / LUCKYX templates and the hook feed after an internal fund-safety audit of v13.1.0 (2026-11-30:
three high and two medium findings, all in the prize templates). **The four reviewed contracts did not change**: their
sources, the files they compile and their Hardhat release bytecode, metadata hash included, are identical to v13.0.0.
Nothing of v13.1.0 or v13.2.0 is on mainnet.

- **Hook trade feed, generation 2 (`TRADE_FEED_VERSION = 2`).** `IPikaTradeApp.onTrade` takes a fifth argument,
  `memeAmount`: what a buy delivers in the launch token (the pool's output less the project fee), what the pool took
  in a sell. `TRADE_FEED_GAS` goes from 250,000 to 300,000 (FOMOX's costliest report takes about 210,000 from cold
  storage). Nothing else in the hook changed; swaps, fees and limit orders are as in v13.1.0.
- **Reward tokens (`PikaPrizeAppBase`).** v13.1.0 swapped prizes into a creator-chosen token for any caller, guarded
  by the PancakeSwap pair's spot price in the same transaction, and derived what the swap spent from a balance
  difference. A caller could move that price around its own `settle` and take the winners' prizes; a hostile token
  could push another launch's fees into the template mid-swap and have them paid out twice, or make every settlement
  revert. Now a launch may name only a token on the registry owner's list (`setRewardToken`, `rewardTokenAllowed`);
  prizes are swapped only when a registry keeper calls and names the least it accepts per unit of quote
  (`minRewardRate`, scaled by `RATE_UNIT`), in one swap per call to the template itself, then shared pro rata; anyone
  else's call, a keeper's call without a rate, a delisted token and a failed swap pay the quote. A successful swap
  spent its input; no balance is read back. `_book` (the `onProjectFee` booking) reverts while the template holds
  its reentrancy lock.
- **Keeper window.** For `KEEPER_WINDOW` (10 minutes) after a FOMOX deadline, a FOMOX settlement or the arrival of a
  LUCKYX random word, only a registry keeper may call `settle`, `distribute` and `payout`; anyone may afterwards.
  Their signatures gained `minRewardRate`.
- **Holding.** An account ranks, shares or wins only while its balance of the launch token is at least what its
  counted buys of the round or period delivered (`boughtOf` in FOMOX, `Holder.bought` / `holdingOf` in LUCKYX). In
  v13.1.0 only a reported sale disqualified, so tokens passed to another address and sold there kept rank and tickets.
  A buy by an address without code that is not `tx.origin` (a contract trading from its constructor) is ignored.
- **Bounded LUCKYX draw.** v13.1.0's payout compared every ticket against a list of rejected holders (quadratic) and
  passed BNB Chain's 16,777,216 gas per transaction with a few hundred ineligible holders, leaving the period drawn
  for good. Now each ticket is examined at most once per payout (a bit per ticket) under a fixed budget
  (`DRAW_BUDGET` 500: a ticket whose holder sold costs 1, any other 3) with one fallback scan shared by all prizes;
  the outcome depends on the word and chain state only. Worst measured payout, in a transaction of its own with cold
  storage: 2,974,712 gas, sized for a keeper that sends at most 5,000,000. Prizes the budget does not reach stay in
  the pool (with 1,000 tickets of which 95% sold, about 70% of the prizes are awarded). `abandonDraw` lets anyone
  end, without prizes, a period whose draw got no answer within `DRAW_TIMEOUT` (24 hours) of its request, or no
  payout within the same time of the answer.
- **Versions and storage.** Both templates are `VERSION` 2. Storage is append-only against v13.1.0: the list takes one
  slot of the shared gap, FOMOX appends `boughtOf`, and the new fields of `Distribution`, `Period` and `Holder` sit in
  slots those structs already used. New events: `RewardTokenSet`, `DrawAbandoned`.
- **Not changed** (known, low severity): trades through other routers are booked under `tx.origin`; a disqualified
  address buying 32 times can leave a FOMOX round without winners; a full LUCKYX period draws whatever the pool holds;
  parameter bounds in quote terms are checked off chain.
- **Known limit of the holding rule** (closed for LUCKYX in v13.3.0, see above). Holding is read when a round is settled or a draw is paid. In LUCKYX the random
  word is public before the payout, so a player using one wallet per ticket can leave them all empty and move one
  ticket's tokens into the drawn wallet afterwards: the rule costs such a player nothing. Taking every ticket of a
  period is within the rules in any case; whether it pays is a matter of the launch's minimum buy, fees and start
  threshold, not of eligibility. For FOMOX, ranks and weights are per address and need that address to hold all it
  bought in the round.

## v13.1.0 changes since v13.0.0

Two optional app templates for the outer market, and the hook feed they need. **The four reviewed contracts did not
change**: their sources, the files they compile (including `src/pika-apps/interfaces/IPikaApps.sol`) and their Hardhat
release bytecode, metadata hash included, are identical to v13.0.0.

- **Hook trade feed, generation 1 (`PikaHook`, `TRADE_FEED_VERSION = 1`).** When the hub registers a launch pool at
  graduation, the hook reads the token's `feeSlots()`, asks each notified slot `tradeFeed()` with a 30,000 gas static
  call, and remembers at most `MAX_TRADE_FEEDS = 2` slots that answer true, in slot order (`TradeFeedAdded`). A token
  that cannot list its slots, or a template without the function (the three default templates), gets no feed;
  graduation never fails over it. After every swap on that pool, once the fees are taken and `notifyPoolFee` is booked,
  the hook calls `onTrade(token, trader, buy, quoteValue)` on each feed with exactly `TRADE_FEED_GAS = 250,000` inside
  `try`; a feed that reverts or runs out of gas never fails the swap (`TradeFeedFailed`). The hook first requires
  `250,000 × 64/63 + 10,000` gas left (`InsufficientGasForApps` otherwise), so a trader cannot starve a feed on purpose
  (for example to keep a sell from being recorded). `quoteValue` is the quote a buyer paid (pool input plus the platform
  fee) or a sell's gross quote output. The trader is the Pika router's `trader()` when the router is the locker, the
  locker when it has no code, otherwise `tx.origin` (behind an ERC-4337 bundler or relayer that is the bundler).
  Limit-order fills and curve trades are not reported.
- **Storage and ABI of the hook.** `poolToken` becomes `poolRefs` (the pool's token and its feed count in one word, so a
  launch without trade apps reads nothing extra per swap) plus a `feeds` mapping; the `poolToken(PoolId)` getter keeps
  its ABI. New: `tradeFeeds(token)`, the constants above, `TradeFeedAdded`, `TradeFeedFailed`,
  `InsufficientGasForApps`. The hook is not upgradeable; the change needs a new hook.
- **`PikaFomoxApp` (template key `fomox`, version 1)**: a countdown round; each eligible buy of at least the launch's
  minimum resets the deadline, which shrinks over the round; when it passes, the last three distinct eligible buyers,
  the round's participants (pro rata to their eligible buys) and the next round's seed share the pool.
- **`PikaLuckyxApp` (template key `luckyx`, version 1)**: every N eligible buys (or after a maximum duration) a draw
  with Chainlink VRF v2.5 pays a big prize and up to five small prizes; one prize per address per period.
- **`PikaPrizeAppBase`**, shared by both: they are ordinary Contract templates (UUPS proxies, one per template, upgradable
  only by the registry's `upgradeAuthority`) that take the launch's project fee through the existing fee slots. Quote
  fees go straight to the launch's pool; meme fees are booked and sold by the keeper through the launch's router
  (`convert`, with `previewConvert` for the minimum output). Prizes are paid automatically, in the quote or in a chosen
  reward token through PancakeSwap V2 at no worse than 90% of the pair's spot price (falling back to the quote);
  failed transfers are credited for the winner to `claim`. A keeper's gas is reimbursed from the pool at rates the
  registry owner sets per quote, capped at 10% of the pool per operation (10% of each participant payment). Contracts,
  platform accounts, the creator fee wallet and the launch's creator cannot win. Short of a template upgrade by the
  upgrade authority, there is no owner or creator path to the pool.
- **`IPikaTradeApp`** (`tradeFeed()`, `onTrade(...)`) lives in its own file, `interfaces/IPikaTradeApps.sol`, so that
  `IPikaApps.sol`, which the four reviewed contracts compile, stays unchanged.

**Rollout without upgrading any live contract.** A deployer deploys the new hook and a new `PikaOrderDeployer` (an
order-manager implementation is bound to one hook), binds both to the hub, and deploys the two template
implementations and proxies. The hub owner then runs one timelock batch: `hub.setComponents` with the live router and
position manager and the new hook and order deployer, `registry.addTemplate` for `fomox` and `luckyx`,
`registry.setMaxApps(2)`, the templates' gas recipient and per-quote fees, and LUCKYX's VRF settings; the VRF
subscription owner adds the LUCKYX proxy as a consumer. The hub, the token implementation, both OpenFour modules, the
registry, the default templates, the router, the trade lens and the guard stay as deployed. Launches created earlier
keep their pinned components and old hook and get no feed. None of this has been deployed; the additions are not yet
independently audited.

The templates' tests and the deployment script for this rollout stay in the main repository: the apps are outer-market
code outside OpenFour's review scope. The exported create, trade and migrate suites in this repository run against the
new hook (launches without trade apps, feed count zero) and pass unchanged.

## v13.0.0 changes since v12.12.1

A version-only release that opens the `v13` line for OpenFour's review: the Solidity sources, tests, scripts and
build configuration are byte-for-byte those of v12.12.1 (main-repository `f03837d`); only `package.json` and
`package-lock.json` carry the new version. The on-chain `PikaLaunchFactory.PROTOCOL_VERSION` stays **12**, and so do
the deployment scripts' checks, the server's protocol version and the ABI directory name. From here on the major
version of this repository no longer tracks the protocol version; minor and patch bumps keep their meaning.

## v12.12.1 changes since v12.12.0

- Graduation treats both assets as `balance - pendingTreasuryQuote[asset]`. A Pika token used as another launch's
  quote keeps that launch's treasury funds when it later graduates; its opening position and dust burn cannot
  consume them. A balance below the reserved debt is rejected with `InvalidConfiguration`.
- Regressions cover multiple launches sharing the token as quote, both currency orderings, unsolicited donations,
  treasury claims before/after graduation, and insufficient unreserved pool funding. Mainnet and testnet real-Core
  fork suites both cover the cross-launch quote lifecycle.

No public interface, storage layout or app template version changes. This implementation correction applies to new
hub deployments; publishing the source does not change existing hubs or restore assets previously burned.

## v12.12.0 changes since v12.11.0

Fixes from the independent audit of 2026-11-08c (`docs/audit-2026-11-08c-fresh-audit.md` in the main repository):

- **Migration prices the pool on the vault's actual quote (D-1).** `PikaMigrateModule.executeMigration` no longer
  reverts when the vault's quote balance is below `totalRaised`; it hands the hub `min(totalRaised, balance)` as the
  priced amount and the rest as the treasury's extra. The vault's books and balance agree in normal operation (the
  anti-sniper surcharge is kept outside the raise); the change only removes a way for a sold-out launch to stay on a
  closed curve for good. The hub still checks the funds it is told about and the price margin.
- **Platform-only fee push (F-1).** `PikaToken.pushPlatformFees()` pays the platform fee and the project-fee cut of
  both books to the treasury without notifying any app; the project part stays booked for `pushFees`, which is
  unchanged. Emits `FeesPushed(asset, platform, cut, 0)`.
- **Unreachable mint fallback removed (O-1).** The v12.10.0 "derive again from one unit less" branch in
  `PikaBurnedLiquidity.mint` could never run: the liquidity `LiquidityAmounts` derives from an amount never costs
  more than that amount under the pool's rounded-up charge (algebra in the library's comments; two 50,000-run
  fuzzes in `test/audit-2026-11-08c/FreshAudit.t.sol`). `mint` now uses the derived liquidity directly.

Storage layouts are unchanged (the token gains functions only; the module and the library change code only). Of the
four reviewed contracts, `PikaToken` and `PikaMigrateModule` changed; `PikaTokenModule` and `PikaLaunchFactory` only
in a comment. Regressions: `test/audit-2026-11-08c/FreshAuditFixes.t.sol`.

## v12.11.0 changes since v12.10.0

- Quote admission scales the minimum target with the quote's decimals. The constant getter `MIN_TARGET_FLOOR()`
  is replaced by `TARGET_FLOOR_DIVISOR()` and `targetFloor(uint8)`; ABI consumers must use the new interface.
- The opening-price margin increases from 4 to 20,000 at both protocol edges, aligning admission with the
  full-range graduation position's minimum asset utilization. Existing supply/liquidity bounds remain enforced.
- Admission regressions cover 6/18-decimal targets and the current `MIN_SUPPLY`/maximum-supply corners. The export
  also includes the independent liquidity-rounding, keeper-slippage and gas probes from 2026-11-08c.

No storage layout or app template version changes. The hub is not upgradeable: these admission rules require a new
hub deployment to take effect and do not change existing launches by publishing this source.

## v12.10.0 changes since v12.9.0

- **Dividend template v15, stranded-fee fallback (audit 2026-11-08b, M-1):** release only runs while someone holds
  shares, so a launch whose minimum holding no account ever reaches kept every fee pushed to the dividend slot in
  `unreleased` for good. v15 adds `sharesZeroSince(token)` (set at registration, cleared by the first holder, set
  again when the last holder's shares go to zero; written only when the total crosses zero) and
  `redirectStranded(token)`: once a launch has had no shares for `STRANDED_DELAY` (30 days), anyone may pay the
  unreleased fees in both assets to the launch's creator fee wallet (which takes a project fee's remainder when no
  slot does), emitting `StrandedFeesRedirected`. Holders' accrued `owed` amounts are untouched. For a launch
  registered before v15 the first call only starts the clock. `IPikaAppToken` gains `creatorFeeRecipient()`, which
  the token already exposed.
- **Rounding fallback in the burned-position mint (L-3):** `PikaBurnedLiquidity.mint` derives the liquidity from the
  hub's holdings as before, then checks what the pool will charge with the pool's own arithmetic
  (`SqrtPriceMath.getAmount0Delta` / `getAmount1Delta`, rounded up); only when that exceeds the maxima handed to the
  position manager does it derive once more from `max − 1` (a charge is at most one unit above the amount it was
  derived from, so the second derivation always fits). Launches that round cleanly keep exactly the liquidity of
  before. Both the hub's graduation and the liquidity template's dispatches go through it.

Storage layout: the dividend template appends one mapping, `sharesZeroSince`; the other templates are unchanged, and
interfaces only gain members. The hub's bytecode changes through the library, so a full redeployment is needed for it
to take effect; deployed non-upgradeable contracts do not change when this source is published.

## v12.9.0 changes since v12.7.0

- **v12.8.0, Core as a platform account (T-4):** `PikaToken._initPika` marks the hub's current Core as one of the
  launch's own accounts, so whatever Core holds inside a transaction never counts as a dividend holder, and Core
  cannot be proposed as the creator fee wallet.
- **v12.8.0, quote-denominated order floor (T-5):** `PikaOrderManager`'s flat `MIN_INPUT = 1e6` becomes
  `minQuoteInput()` = 1/100 of a quote unit (`MIN_INPUT_DIVISOR`). A quote-funded order is measured by its
  deposit, a meme-funded one by its worth at the far end of its range. `PikaOrderDeployer` appends the quote's
  decimals as the clone's 41st immutable byte; a clone with the old 40-byte arguments is refused.
- **v12.8.0, router admits before `permit` (T-6):** `swap` and `swapWithPermit` share `_admit`, which checks the
  parameters, the hub's `isLaunch`, the token's `routerContext`, `tradingStarted` and the pinned router before the
  token is called at all. `IPikaHub.isLaunch` documents that it also holds for clones initialized outside Core and
  never admits a swap by itself.
- **v12.9.0, cancelling a filled order (N-4):** `PikaOrderManager._close` reports whether the position came back
  without any of the input asset. `cancelOrder` on an order that has already converted in full settles and claims
  it exactly as `settle` + `claim` would, leaving it `Settled` with no `OrderCancelled`; only an order with input
  still in its range is recorded `Cancelled`. Payouts and fees are unchanged.
- **v12.9.0, `PoolGraduated` documentation (O-2):** the event's `memeAmount` is documented as every token the vault
  handed over (the burned unsold remainder included); the pool's share is `GraduationPositionBurned.memeUsed`. No ABI
  change.

No storage layout, interface or template version changes beyond the order manager's immutable arguments, which only
affect clones deployed after this release. Existing non-upgradeable hubs, tokens and order managers do not change when
this source is published.

## v12.7.0 changes since v12.6.1 and upgrade compatibility

- **Dividend template v14:** existing shares no longer bypass platform-account eligibility checks. Claims refresh
  the holder's eligibility too. Previously accrued earnings are preserved. **Before accepting a new treasury**, the
  operator must pre-exclude that address on every affected launch and verify zero shares, using bounded batches.
  Lazy checks cannot reconstruct a treasury change's historical time on an older hub. New launches should be paused
  while fixing the rotation's launch list; the old treasury can be refreshed after the switch.
- **Burn template v3 / liquidity template v4:** `buybackLimited` and `addLiquidityLimited` and their batch variants
  restrict dispatches to explicit budgets. Unselected funds and fees received after preparation stay pending.
  Liquidity spending is checked against both budgets and launch books remain separate even when they share quote.
- **Real swap preview:** `previewSwap` calls an authenticated self-only `simulateSwap`, executes the router swap,
  and catches its deliberate revert. Transfers, approvals, pool state and fee booking are all rolled back. Even
  an on-chain preview transaction cannot spend the app's funds.
- **Minimum output:** an actual swap requires a nonzero minimum. Balanced liquidity that needs no swap may use zero.
  Existing dispatch entry points are retained; new keepers can select bounded entry points by on-chain template version.
- **Supply admission:** small supplies that can be sold out immediately or graduate far below target are refused
  before launch creation. OpenFour's sold-out rule and migration execution are unchanged.

Compared with main-repository v12.6.1, compiler-generated layouts of all three templates are unchanged. These template updates add **no storage fields**: new structs are memory/calldata budgets. Upgrades follow the existing
registry/UUPS authority checks. Existing non-upgradeable hubs/tokens do not change when this source is published.
A keeper remains trusted to choose honest price protections: the contracts have no independent price oracle. Server-side
price-impact and historical-price checks are outside this repository and do not protect against a malicious keeper key.

Other behavior already present in this snapshot: small dividend bookings join the current release window; excluded
contracts retain accrued dividends and may claim them, with owner reclamation only after **180 days**; partial swap
reservation refunds credit the swap caller's vault delta; treasury and creator fee-recipient changes use two-step acceptance.

## Trust and permissions

- The hub owner controls admission/defaults and future components; it cannot mint tokens or withdraw burned LP.
  Creation and graduation admission are separate so stopping new launches need not strand existing ones.
- Clones initialized outside Core can register but cannot graduate without a trusted Core record.
- Pika module implementations pin `(hub, core)` immutably. OpenFour governance retains beacon/Core/Registry powers.
  Do not upgrade an existing beacon to an implementation wired to another hub/Core: its existing launches follow
  that beacon too. Incompatible wiring or storage needs new module keys and a separately reviewed composition.
- The platform's separate upgrade authority can upgrade shared App proxies, including for existing launches.
  A faulty holder-book upgrade can block transfers; pausing a sink does not bypass holder accounting or stop claims.
- Guardian powers only tighten: stop creation, revoke a keeper, disable a template or pause its trading entries.
- The FOMOX / LUCKYX templates (v13.5.0, not on mainnet) give the registry owner only their gas recipient, per-quote
  gas fees, the list of reward tokens and LUCKYX's VRF settings; any reimbursement is capped at 10% of a pool per
  operation. Their keeper is trusted to pick honest minimum outputs when it converts meme fees and when it pays prizes
  in a reward token (a rate too low leaves room for a sandwich), and to settle within its 10-minute window; it cannot
  take a pool.
- Mainnet deployment scripts currently specify **zero owner and upgrade delay**, with Safe threshold checks; the guardian may be a Safe and the keeper may be the deployer (see "BSC mainnet deployment").
  This is a governance choice, not an enforced response window. Live permissions must be checked separately.

## Build and validation

Use Node **>=22.13** (validated with Node 24), npm and Foundry. Run via-IR compilations one at a time.

```bash
git clone https://github.com/pika-meme/pika-contracts.git
cd pika-contracts
git submodule update --init
git -C lib/pancake-infinity-periphery submodule update --init lib/permit2
git -C lib/pancake-infinity-core submodule update --init lib/solmate
npm ci
npx hardhat compile --concurrency 1
FOUNDRY_PROFILE=lite forge test
forge test
```

| Source | Release compiler |
| --- | --- |
| Token, token module, migrate module, hub | Hardhat solc **0.8.24**, optimizer **200**, **viaIR**, **paris** |
| Outer market and apps | solc **0.8.26**, optimizer **200**, **viaIR**, **cancun** |

The default Foundry tests deploy the four reviewed contracts from Hardhat artifacts through `PikaRelease`; build
Hardhat first. The lite profile uses its own build of all contracts. The four reviewed contracts never import outer
implementation code or use transient storage.

Real-chain forks (local simulation only; nothing is broadcast):

```bash
RUN_PIKA_FORK=true RPC_URL=<BSC-mainnet-RPC> forge test --match-path 'test/fork/*'
RUN_PIKA_OPENFOUR_FORK=true TESTNET_RPC_URL=<BSC-testnet-RPC> \
  OPENFOUR_REGISTRY=<developer-owned-fork-registry> PRIVATE_KEY=<its-owner-and-Core-signer> \
  PONS_QUOTE=<test-quote> forge test --match-path 'test/openfour-fork/*' --isolate -vv
```

| Tests | Coverage |
| --- | --- |
| `test/openfour/PikaOpenFourLaunch.t.sol` | Creation, validation, registration, inner trades, migration, fake clones, Core/preset changes |
| `test/fork/DeployPikaMainnet.t.sol` | Real mainnet Core and Infinity, full deployment, role handover, both quote assets and treasury reserves in a Pika quote |
| `test/fork/OpenFourBondingCurve.t.sol`, `OpenFourSimpleTrade.t.sol` | Local curve/trade stand-ins against registered mainnet implementations |
| `test/openfour-fork/PikaOpenFourTestnetFork.t.sol` | Real testnet Core lifecycle, signatures, fees, Pika-quote treasury reserves and per-step gas |
| `test/pika-launch/PikaInfinityFlow.t.sol` | End-to-end graduation and outer trades |
| Project fee, cut, pending fee, auto-push and fee-push tests | Fee accounting, destinations, atomic notifications and claims |
| Guardian and timelock tests | Admission, pause, emergency and ownership boundaries |
| `test/pika-market/PikaOpenLiquidity.t.sol` | Burned NFT, third-party liquidity, withdrawal ownership and shared app accounting |
| `test/pika-launch/PikaTreasurySupplySafety.t.sol` | Treasury eligibility, minimum supply, cross-launch quote reserves, donations, funding shortages and claim ordering |
| `test/pika-apps/PikaDispatchSafety.t.sol` | Preview rollback, self-call authentication, bounded balances, separate launches, zero minimum rejection and batch isolation |
| `test/audit-2026-11-07b/IndependentReview.t.sol` | Quote-decimal and supply/target boundaries, migration authorization, partial-fill refunds and dividend exclusions |
| `test/audit-2026-11-08c/FreshAudit.t.sol`, `GasProbe.t.sol` | Two 50,000-run liquidity-rounding fuzz tests, keeper slippage, order price protection and hot-path gas |
| `test/audit-2026-11-08c/FreshAuditFixes.t.sol` | Graduation on a vault quote shortfall, platform-only fee push while an app reverts, composition of both pushes |

`test/helpers` contains local OpenFour stand-ins and real Infinity artifact deployment helpers. Local mocks are not
an audit of OpenFour's closed-source internals. Gas depends on the selected apps and holder state; use
`test_GasOnRealCore --isolate` for this release rather than gas figures from earlier releases.

## Validation of this snapshot

On 2026-12-03 (v13.7.0), a fresh clone of this repository with pinned submodules, populated from the `45738b9d`
audited sources (`git diff v13.6.0 -- src` touches only `PikaFomoxApp.sol`), built with both compilers through Hardhat
(**129 files**; `PikaFomoxApp` 22,843 bytes under the release profile) and passed the lite profile (**121 passed**) and
the default release profile (**129 passed, 3 skipped**). In the main repository the prize-app tests (37) and the audit
regressions (140, with the new deadline test) passed under the lite profile. The creation, trading and graduation paths
did not change, so the two fork groups were not rerun.

Earlier: on 2026-12-02 (v13.6.0), a fresh clone of this repository with pinned submodules, populated from the `72c2c5d1`
audited sources (`git diff v13.5.0 -- src` touches only `PikaDividendApp.sol`), built with both compilers through Hardhat
(**129 files**; `PikaDividendApp` 16,157 bytes) and passed the lite profile (**121 passed**) and the default release
profile (**129 passed, 3 skipped**). In the main repository the dividend-token tests passed (the lite suite of 441,
and 8 under the release profile), and on a BSC mainnet fork the live dividend proxy upgraded to v16 passed all 21 live
scenarios. The creation, trading and graduation paths did not change, so the two fork groups were not rerun.

Earlier: on 2026-12-01 (v13.5.0), a fresh clone of this repository with pinned submodules, populated from the `32e02a60`
export (`git diff v13.4.0 -- src` touches only `PikaLuckyxApp.sol` and the new `PikaLuckyxDraw.sol`), passed the Hardhat
dual-compiler build (**129 files**; `PikaLuckyxApp` 24,432 bytes, `PikaLuckyxDraw` 3,121 bytes), the lite profile
(**121 passed**) and the default release profile (**129 passed, 3 skipped**). In the main repository the prize
templates' suites and audit regressions pass (lite), and the LUCKYX version 5 tests and gas measurements pass under the
release (via-IR) profile.

Earlier: on 2026-11-30 (v13.4.0), a fresh clone of this repository with pinned submodules, populated from the `03537647`
export (`git diff v13.3.0 -- src` touches only `PikaLuckyxApp.sol`), passed the Hardhat dual-compiler build
(**128 files**; `PikaLuckyxApp` 23,890 bytes), the lite profile (**121 passed**) and the default release profile
(**129 passed, 3 skipped**). In the main repository the prize templates' suite and audit regressions pass (141
tests). On BSC testnet LUCKYX was upgraded in place to version 4 (FOMOX to version 2, with the generation-2 feed
hook); a draw requested under version 3 got its real Chainlink VRF answer and was paid by the keeper after the
upgrade. A full version 4 draw was not run there yet.

On 2026-11-30 (v13.3.0), a fresh clone of this repository with pinned submodules, populated from the `ba098f43`
export (`git diff v13.2.0 -- src` touches only `PikaLuckyxApp.sol`), passed:

- Hardhat dual-compiler build (`--concurrency 1`): **128 files**. The four reviewed contracts and every file they
  compile are unchanged since v13.0.0. `PikaHook` 9,607 bytes, `PikaFomoxApp` 22,818, `PikaLuckyxApp` 23,892.
- Lite profile: **121 passed**.
- Default release profile: **129 passed, 3 skipped** (the real-chain suites; the creation, trade and graduation paths
  did not change, so the fork suites were not rerun).
- In the main repository (the prize templates' own tests are not exported): the templates' suite and the audit
  regressions, 141 tests, including the cold-storage draw gas against the release bytecode and an independent review
  of the change.

On 2026-11-30 (v13.2.0), a fresh clone with pinned submodules, populated from the `b452496a` export (its `src/` checked
file by file against the main repository), passed:

- Hardhat dual-compiler build (`--concurrency 1`): **128 files**. `PikaToken` (21,397 bytes), `PikaTokenModule`
  (5,510), `PikaMigrateModule` (4,080) and `PikaLaunchFactory` (21,697) have the sizes of the v13.0.0 build; their
  sources and every file they compile are unchanged since v13.1.0 (`git diff v13.1.0 -- src` touches only
  `PikaHook.sol`, the three prize templates and `IPikaTradeApps.sol`). `PikaHook` is 9,607 bytes, `PikaFomoxApp`
  22,818, `PikaLuckyxApp` 23,771.
- Lite profile: **121 passed**.
- Default release profile: **129 passed, 3 skipped** (the real-chain suites, then enabled separately).
- BSC mainnet fork: **9 passed** (Core, the full deployment with the new hook, the curve/trade modules).
- BSC testnet real-Core fork: **8 passed** with `--isolate`, through `https://bsc-testnet-dataseed.bnbchain.org`. Only
  local fork state changed; nothing was broadcast.
- In the main repository (the prize templates' own tests are not exported): 407 lite tests, the templates' 30-test
  suite and 39 audit regressions under the release build, the mainnet rollout fork test
  (`PikaPrizeAppsLiveFork.t.sol`) and the reward-token regression against the real PancakeSwap V2 router.

On 2026-11-29 (v13.1.0), a fresh clone with pinned submodules, populated from the `9a532908` export (its `src/` checked
file by file against the main repository), passed:

- Hardhat dual-compiler build (`--concurrency 1`): **128 files**. The deployed bytecode of `PikaToken` (21,397 bytes),
  `PikaTokenModule` (5,510), `PikaMigrateModule` (4,080) and `PikaLaunchFactory` (21,697) is byte for byte that of the
  v13.0.0 build, metadata hash included. `PikaHook` is 9,559 bytes, `PikaFomoxApp` 22,467, `PikaLuckyxApp` 21,995.
- Lite profile: **121 passed**.
- Default release profile: **129 passed, 3 skipped** (the real-chain suites, then enabled separately).
- BSC mainnet fork: **9 passed** (Core, the full deployment with the new hook, the curve/trade modules).
- BSC testnet real-Core fork: **8 passed** with `--isolate`, through `https://bsc-testnet-dataseed.bnbchain.org`. Only
  local fork state changed; nothing was broadcast.

On 2026-11-08 (v13.0.0), a fresh clone populated from the `626b6a0` export with pinned submodules passed:

- `git diff v12.12.1 HEAD -- src test script foundry.toml remappings.txt hardhat.config.js` is empty: the reviewed
  sources, tests, scripts and build configuration are those of v12.12.1.
- Hardhat dual-compiler build (`--concurrency 1`): 124 files.
- Lite profile: **121 passed**.
- The default release profile and the real-chain forks were not re-run: the compiled sources are identical to
  v12.12.1, whose results below stand for this tag.

On 2026-11-08 (v12.12.1), a fresh clone with pinned submodules and all 97 exported files verified against
main-repository `f03837d` passed:

- Hardhat dual-compiler build (`--concurrency 1`): **124 files**.
- Lite profile: **121 passed**.
- Default release profile: **129 passed, 3 skipped**; the real-chain suites were then enabled separately.
- BSC mainnet fork: **8 passed**. The new treasury-reserve lifecycle passed against the real Core at block
  **132332298**.
- BSC testnet real-Core fork: **8 passed** with `--isolate`, including the same cross-launch quote lifecycle and
  successful treasury payment. These runs only changed local fork state; nothing was broadcast.
- The cross-launch reserve fuzz regression passed **256 runs** in each profile, covering both currency orderings,
  one to three quote-funded launches and extra donations. A separate regression refuses to fund a position with
  reserved treasury assets; another covers treasury payment before the quote token graduates.
- The release factory artifact uses **solc 0.8.24 / paris / viaIR / optimizer 200** and matches the committed source.
  Its ABI is identical to v12.12.0 and its deployed bytecode is **21,697 bytes**. No storage declarations changed.

On 2026-11-08 (v12.12.0), a fresh clone populated from the `638c7b0` export with pinned submodules passed:

- Hardhat dual-compiler build (`--concurrency 1`): 124 files.
- Lite profile: **118 passed** (the three regressions of this release included).
- Default release profile: **125 passed, 3 skipped**.
- BSC mainnet fork: **7 passed** (Core, deployment and the curve/trade modules).
- The BSC testnet real-Core fork was not run for this release: the verifying environment had no testnet registry,
  signer or test-quote variables set. The creation path it covers is unchanged since v12.11.0 (below); this release
  changes migration and fee pushing, which the local suites cover.
- Storage layouts are unchanged. `PikaToken` gains `pushPlatformFees` (and a private helper); `PikaMigrateModule`
  and `PikaBurnedLiquidity` change code only; `PikaLaunchFactory` changes a comment.

On 2026-11-08 (v12.11.0), a fresh clone populated from the `ad23ca8` export with pinned submodules passed:

- Hardhat dual-compiler build (`--concurrency 1`).
- Lite profile: **115 passed**.
- Default release profile: **122 passed, 3 skipped**; real-chain suites were then enabled separately.
- BSC mainnet fork: **7 passed** (Core, deployment and the curve/trade modules).
- BSC testnet real-Core fork: **7 passed** with `--isolate`, using the developer-owned registry and test quote.
  The working endpoint was `https://bsc-testnet-dataseed.bnbchain.org`; the PublicNode endpoint returned HTTP 403.
- No app source or storage declarations changed from v12.10.0. The hub changes constants, validation and getter
  functions only; its storage declarations are unchanged.

The table below is the v13.2.0 (2026-11-30) testnet fork's `test_GasOnRealCore --isolate` measurement, with
v12.12.1 (2026-11-08) for comparison; the budget buy that graduates now also lets the hook look for trade feeds.
It is a reproducible test scenario, not a bound for arbitrary apps, balances, calldata or network state.

| Step | v13.2.0 gas | v12.12.1 gas |
| --- | ---: | ---: |
| Create with dividend app, no first buy | 3,325,102 | 3,324,926 |
| Create without apps | 3,078,353 | 3,078,189 |
| Budget buy, new holder | 1,012,233 | 1,029,333 |
| Amount buy, new holder | 517,255 | 517,255 |
| Amount buy, existing holder | 483,055 | 483,055 |
| Sell | 454,343 | 454,343 |
| Budget buy that graduates | 1,740,311 | 1,729,203 |
| Amount buy without apps, new holder | 484,545 | 484,557 |
