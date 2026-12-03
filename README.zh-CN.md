# Pika 的 OpenFour 合约

[English](README.md)

协议版本 **12**，合约版本 **v13.7.0**，来自主仓库 `johnyjt/pika` 提交 `45738b9d`。
本仓库只包含 OpenFour 审核所需的源码和测试，以及 BSC 主网的部署信息（见下节），不含生产凭证、服务端或运维工具。
以下描述针对这份源码。

## BSC 主网部署（2026-11-12）

用 `script/DeployPikaMainnet.s.sol` 的 `run()` 部署，合约源码就是 `v13.0.0`；部署脚本在 `v13.0.0` 之后改了两处（本节末尾），合约源码没变，所以没有打新 tag。36 笔交易全部成功，块 133174813～133174956。审核的四个合约链上运行时字节码与本仓库 `npx hardhat compile` 的产物（solc 0.8.24、paris、viaIR、200）逐字节一致，只有构造时写入的不可变量不同。完整的地址、角色和交易哈希见 [deployments/pika-bsc-mainnet-2026-11-12.json](deployments/pika-bsc-mainnet-2026-11-12.json)。

**请 Four.meme 在主网 Registry 登记：**

| 调用 | 内容 |
| --- | --- |
| `upsertTokenImpl` | `token.pika` → `0x8157708A9dd2e49B7fF50DA75F64AD61A481E800`（`PikaToken`） |
| `upsertModule` | `module.token.pika`（kind 0）→ `0x072B4B72E984FF312E7e6Ed6f94AEa3c08d3F5ab`（`PikaTokenModule`） |
| `upsertModule` | `module.migrate.pika_infinity`（kind 4）→ `0xC95941Be322bA976547aA7950743f5c149Cdaa9F`（`PikaMigrateModule`） |
| `upsertPreset` | vault / curve / trade 用官方已登记的 `VAULT_BASIC` / `CURVE_BONDING` / `TRADE_SIMPLE`；`customDataId` 0；validator 为中枢 `0x08C9768cf1DfddD5CB6de41052D338954Bd9e7e7`；author 为 `0xcc9C0956fF06efE7CA9F6B44fF68B2161C0Aa877`；`active`、`createEnabled` |
| `FeeRouter.setPresetFeeConfig` | 协议 0.5% + 开发者 0.5%（同 Creator Incentives），合作方分成 50% |

组合 id 为 `1778027615737`（作者 `0xcc9C0956fF06efE7CA9F6B44fF68B2161C0Aa877`）。2026-11-13 Safe 经 owner timelock 执行了中枢的 `setPreset(1778027615737, true)`（交易 [`0xb40370ca…3c545f`](https://bscscan.com/tx/0xb40370cabaec45272b606d18f72af5a26317a2d7a3d67d4ddf6527f2a43c545f)，块 133283662）；Four.meme 在 Registry 登记该组合后即可创建。

**其他合约**：owner timelock `0xf466Eaf2E084794d29F1dfAaa845886578EbC8e9`、模板升级 timelock `0x0539668f5B8820c2d2151a035C848Ba5F836619C`（延迟都是 0，提议、执行、取消角色都是 2/3 Safe `0xcc9C0956fF06efE7CA9F6B44fF68B2161C0Aa877`，它也是金库和 guardian）、`PikaGuard` `0x90497a59EEb0B577AbaDC5d5Cb6033a1578EC8C8`、应用登记表 `0x93c666e75b5c3770bF08cA908c1C725138ae4f20`（keeper 为部署钱包 `0x954BEcdbCf363e143A013169cc5168Fcd270Ba25`）、回购销毁 `0x4C79D5e1A2e939d840912c7a4F2bD472E9b43c42`、持币分红 `0x39e6101A68547B458eEd54D5f83617F77844f3dd`、加池子 `0xC573F6DC36fEFbE427710001C35131fc6ECB070E`、Router `0xf626d0228A4c27072774C1660d3141ADCD000584`、Hook `0x1A6F3c958d8E98d478eA382a2622A786A3195739`、订单部署器 `0x3020d22129FCC0c5092a7F035F7d7FBdc80b7996`、TradeLens `0xD514b39216C3BaafbE05f98bd16F25E5c8Bb928E`；仓位合约是 Pancake 官方 `CLPositionManager` `0x55f4c8abA71A1e923edC303eb4fEfF14608cC226`。OpenFour 主网 Registry `0x912CEf0C3aE9Ab6eB3Ec87cab69371cFb317Ab94`、Core `0xebe7b6C1089D9F72aD07f34E36d898e44E5e27f3`。

**部署脚本在 `v13.0.0` 之后的改动**（只有 `script/DeployPikaMainnet.s.sol` 和 `test/fork/DeployPikaMainnet.t.sol`）：CONFIG 填入上面的地址；部署前检查允许 guardian 是三个 Safe 之一（仍不能是部署钱包或 keeper），允许 keeper 就是部署钱包（部署后它只保留 keeper 角色）；分叉测试按这个形态补了用例。主网分叉测试全部通过。

**v13.1.0 新增的部分、v13.2.0 到 v13.5.0 和 v13.7.0 对它的修复、v13.6.0 的分红模板 v16 都没有部署到主网。** hook 的逐笔成交通知和 FOMOX / LUCKYX 两个模板（见“v13.1.0 相对 v13.0.0 的改动”和它前面两节）不在主网上；BSC 测试网有一套 v13.1.0 版本，只用于试验。主网的 hook 是不带通知的 v13.0.0 版本，App registry 只登记了三个默认模板，没有为它们改动任何线上合约。

## 审核范围

| 合约 | 职责 | 源码 |
| --- | --- | --- |
| `PikaToken` | Core 克隆的固定供应量代币（EIP-1167），tag `token.pika` | `src/pika-launch/PikaToken.sol` |
| `PikaTokenModule` | 初始化代币，tag `module.token.pika` | `src/pika-launch/openfour/PikaTokenModule.sol` |
| `PikaMigrateModule` | 售罄后迁移至 Infinity，tag `module.migrate.pika_infinity` | `src/pika-launch/openfour/PikaMigrateModule.sol` |
| `PikaLaunchFactory` | 组合校验、项目登记、毕业中枢 | `src/pika-launch/PikaLaunchFactory.sol` |

其他槽使用 OpenFour 已登记的标准模块：`module.vault.standard`（`VAULT_BASIC`）、
`module.curve.bonding`（`CURVE_BONDING`）、`module.trade.simple`（`TRADE_SIMPLE`），没有 custom-data 模块。
Core、Registry、Tools、FeeRouter、生产曲线和交易模块是外部依赖，并非本仓库可审计源码。
`src/openfour/` 收录其公开接口和标准 Vault 参考实现。

同时收录外盘源码，供审核跟踪四个合约的完整调用路径：

- `src/pika-market/`：Infinity hook（v13.1.0 起带逐笔成交通知）、限价单管理器。
- `src/pika-apps/`：App registry；销毁、分红、流动性模板；v13.1.0 起另有可选的 FOMOX、LUCKYX 奖池模板、它们共用的基类和成交通知接口 `interfaces/IPikaTradeApps.sol`。
- `src/common/`：guardian、费用数学、销毁 LP 的铸造逻辑。
- `src/pika-launch/`：中枢、代币、模块、路由、订单部署器、交易 lens。
- `script/`：分叉测试会用到的部署脚本及 helper。
- `lib/`：固定提交的 git 子模块。Pika 使用 OpenZeppelin **5.4.0**，OpenFour 代币基类使用其配套的 **4.9.6**。

`OpenFourToken._beforeTokenTransfer` 加了 virtual，使 Pika 能覆盖标准的已登记池限制。
Pika 不锁交易场所，迁移模块也不填该池名单。标准 Vault 源码副本用于本地测试，真实项目使用 OpenFour 已登记的实现。

## 生命周期与资金流

1. 创建者调用 OpenFour `Core.createToken(createArgs, signature)`。中枢校验组合、供应量、报价资产、目标、费率和参数形状；Core 在同一交易部署代币和模块。
2. 代币初始化时向中枢登记、绑定应用、固定外盘组件。中枢只接受允许实现的 EIP-1167 克隆。全部供应量铸给 OpenFour Vault。
3. Core 执行曲线内盘买卖，销售份额为总量的 **80%**，内盘费用由 OpenFour FeeRouter 处理。Pika 不设单地址购买上限。
4. 标准 Vault 在剩余待售不超过 **一整枚** 时判定售罄。迁移模块把 Vault 的两种资产转给中枢；中枢核对受信任 Core 的实际记录、组合、迁移调用者、售罄状态、到账余额和 Infinity Vault 未上锁。
5. 中枢初始化池、部署订单管理器，将**实际募集额的 1%**记入创建者待领报价币费用。
   **供应量的 20% + 实际募集额的 98%** 经 Pancake 官方 `CLPositionManager` 铸成全区间 NFT，所有者直接为 `0x000000000000000000000000000000000000dEaD`。
6. 毕业全程保留两种资产上已有的国库债务，包括当前代币同时作为其他项目报价币的情况。只将未被债务占用的未售余量与舍入剩余代币转给销毁地址；未被既有债务占用的剩余报价币（含 Vault 额外收入）记为 `pendingTreasuryQuote`，任何人可触发付给 treasury。随后开放外盘。

Pika 没有取回毕业 LP 的入口；安全性依赖配置的官方 position manager 和 Infinity 合约。
池的 tick spacing 为 **50**，全区间为 **[-887250, 887250]**，**LP 费率为零**。

## 准入与费用

- 默认供应量为 **十亿枚**、18 位精度。管理员可配置范围为 `MIN_SUPPLY = 1_000_000 ether` 到 `1e36` 最小单位。
  一百万枚下限将最多一枚未售余量造成的募集偏差约束在约 **5 ppm** 以内，另计报价币最小单位舍入。
- 创建时核对供应量和 80/20 分配。报价资产须启用，记录精度为 6～18；最低目标的下限为
  `targetFloor(decimals) = 10 ** decimals / 1000`，即 0.001 个报价币（18 位精度为 `1e15`，6 位为 `1e3`），各资产可另设更高门槛。
  同时检查流动性可表示、开盘 sqrt 价离协议两端至少 20,000 倍，使准入与毕业仓位的 99.99% 最低用量校验匹配。
- 报价币记账假定普通 ERC20 转账，不支持转账税或余额重定基；报价币的准入选择由 owner 负责。
- 只有 `tokenParams` 带创建者配置；vault、curve、trade、migrate、custom-data 参数均为空。
- 外盘每方向收 **0.3% 平台费**及固定项目费，配置费率之和最多 **10%**。平台费始终为报价币；买入项目费从代币输出扣，卖出项目费从报价币输出扣。
- 平台抽取项目费的 **10%**，其余分给应用槽位及创建者。交易仅记账，`pushFees` 后续原子转账并通知应用；任一环节失败则整次回滚。自动推送失败不阻止领取此前已经记入创建者账本的费用。`pushPlatformFees`（v12.12.0）只把平台费和平台抽成付给金库，不通知应用、不更新 `lastPushAt`，应用模板回滚拖不住平台费。
- 任意路由/locker 在发射池交易均经过 hook；代币仍可在其他池交易。第三方可提供全区间流动性，其他区间只准由项目订单管理器创建，订单领取时收费。
  订单即使已完全换币，`settle` 移除仓位之前仍可能随价格反转而换回。
- v13.1.0 起 hook 还可以把发射池的每笔成交在收完手续费后通知给项目最多两个成交类应用（FOMOX、LUCKYX），每个有固定的 gas 额度（v13.2.0 起 300,000，v13.1.0 为 250,000）、包在 `try` 里，应用失败不影响成交；没有这类应用的项目每笔成交不多花 gas。见“v13.1.0 相对 v13.0.0 的改动”。

## v13.7.0 相对 v13.6.0 的改动

只改了 FOMOX 模板（`PikaFomoxApp` `VERSION` 3）；审核登记的四个合约、其他模板和 hook 都没变。没有部署到测试网和主网，上线要由模板升级 timelock 执行 `upgradeTemplate`（BSC 测试网现在是版本 2）。

- **买入不会让本轮提前结束。** 一笔有效买入把截止时间设成“现在 + 当前倒计时”，版本 3 起只在它比已有的截止时间晚时才更新。倒计时每过一个 `shrinkInterval` 缩短一个 `shrinkStep`，所以版本 2 里刚过缩短点的一笔买入可能让本轮比上一笔买入留下的截止时间更早结束，最多早一个 `shrinkStep`（最大 600 秒）：买的人成了最后一个买家，别人应对的时间还变短了（2026-12-03 内部审计）。
- **其他都没动。** `BuyRecorded` 报的仍是买入之后实际的截止时间和当前档位的倒计时；事件、函数和存储布局都没有变化。参数范围不变（链上最短倒计时 `minT` 仍是 30 秒到 `t0`；平台的创建页和服务端现在要求至少 60 秒）。

## v13.6.0 相对 v13.5.0 的改动

只改了持币分红模板（`PikaDividendApp` `VERSION` 16，「分红代币」）；审核登记的四个合约、其他模板和 hook 都没变。没有部署到测试网和主网，上线要由模板升级 timelock 执行 `upgradeTemplate`。

- **按项目选一种分红资产。** 发行参数可以是 64 字节的 `abi.encode(uint256 minHolding, uint8 payout)`：payout 0 只分报价币，1 只分本币（发射代币），其他值回滚；32 字节的参数（v16 之前的全部项目）照旧两种资产都分。`payoutOf(token)`：0 两种都分，1 报价币，2 本币。
- **另一种资产先等兑换。** 代币照旧按资产推送项目费（买入费是代币、卖出费是报价币）。不是分红资产的手续费记进 `unconverted[token][asset]`、`unconvertedSince` 记起点，不进释放窗口。keeper 用 `convert(token, amountIn, minOut, deadline)` 经项目自己的 router 在官方池子里兑换（keeper 给出最少输出，可以分批，每次不少于输入资产的 1/100 个单位，模板暂停时拒绝），换得的按分红入账；事件沿用 `Dispatched`。`previewSwap` 和 `poolPrice` 同各 sink，供 keeper 算最少输出。
- **7 天兜底。** 等待满 `CONVERT_FALLBACK_DELAY`（7 天）还没兑换的部分，任何人可调 `bookUnconverted(token)` 按原资产记入分红（模板暂停时也可以）；事件沿用 `UnclaimedReclaimed`，账户是模板自己。所以单一资产的项目在兜底时也可能分到另一种资产，`claim` 照旧返回两种。`fallbackAt(token, asset)` 是可兜底的时间。
- **存储布局**：只在末尾追加 `payoutOf`、`unconverted`、`unconvertedSince` 三个映射。主网分叉上把线上分红代理升级到 v16 后，主网实盘场景全部通过，另有报价币兑换和本币兜底两个场景（主仓库 `test/mainnet-live/PikaDividendV16LiveFork.t.sol`）。
- **信任假设**：keeper 兑换时须诚实给最少输出（同销毁、加池子 sink）；它拿不走手续费，换得的只能记入分红。keeper 一直不兑换时，7 天后任何人都能按原资产发放。

## v13.5.0 相对 v13.4.0 的改动

只改了 LUCKYX（`PikaLuckyxApp` `VERSION` 5，新增链接库 `PikaLuckyxDraw`）；其他都没变，v13.1.0 到 v13.5.0 都不在主网上。

- **VRF 按次付费。** 申请随机数改走 Chainlink VRF v2.5 包装合约（direct funding，BSC 主网和测试网都是 `0x4715…Ac94`），不用订阅：`requestDraw`、`redraw` 改为 `payable`，把包装合约按本笔交易 Gas 价算的 `calculateRequestPriceNative` 转给 `requestRandomWordsInNative`，多的当场退回调用方，合约不留 BNB。`vrf.coordinator` 现在填包装合约（`keyHash`、`subId` 只为存储布局保留，`nativePayment` 必须为真，回调 Gas 50 万～240 万）。keeper 申请时奖池照旧报销（`vrf` + `op`，最多 10%）；别人申请自己付、奖池不报销。
- **keeper 补抽。** 一个随机数在回调里抽完后，还有奖没抽出、这一期还有没检查过的票时，keeper 可以 `redraw`（每期最多 `MAX_REDRAWS` = 3 次）：新的随机数在它自己的回调之前没人知道，只从这一期任何随机数都没检查过的票里抽剩下的奖（位图 `examinedBits` 和 `progress`，追加在存储末尾）；已抽出的中奖者不变。`retryDraw` 并进 `redraw`（1 小时没回应的请求再申请一次）。卡住的补抽 1 小时后任何人都可以 `payout` 已抽出的中奖者；`abandonDraw` 只作废第一次申请。
- **链接库和体积。** 抽奖逻辑挪进公开库 `PikaLuckyxDraw`（回调里经 delegatecall 操作模板自己的存储），以免超过 EIP-170；删掉 `config()`、`ticketAt()`，新增 `canRedraw(token)`。发布字节码：`PikaLuckyxApp` 24,432 字节，`PikaLuckyxDraw` 约 3,100 字节。
- **Gas。** 预算 42（每个随机数最多 14 次完整检查），Gas 保险 180,000。存储全冷、全部新写、抽出部分中奖者的最坏第一个随机数（发布字节码）463,777 Gas，预算先用完（预算调到 45 时 481,790 也仍是预算先用完）；1,000 张票的冷补抽约 305,000。
- **独立复核（2026-12-01）。** 导出前修了一个中：补抽的随机数把剩下的票都查完时没有写进度，下一次补抽会重新检查已判为不足的票；现在每次补抽都记进度。接受的：请求 1 小时没回应时 keeper 可以重试（信任它不利用内存池里看到的迟到回调），每期最多报销 5 次（每次最多 10%）。
- **从版本 4 升级：** 不能有等随机数或已开奖未发奖的期；升级后用包装合约执行 `setVrfConfig`（两个批次都执行后才能开奖）。

## v13.4.0 相对 v13.3.0 的改动

只改了 `PikaLuckyxApp`（`VERSION` 4）；其他都没变，v13.1.0 到 v13.4.0 都不在主网上。

- **VRF 回调变小。** 在 BSC 测试网上，v13.3.0 的开奖一直没有回调：只有订阅余额够付这次请求的最高费用，Chainlink 才会回调，按 Chainlink 文档的公式，最高费用 = 该档最高 gas 价 ×（验证 gas + 回调 gas 上限）×（1 + 溢价），回调 gas 2,500,000 时在 BNB Chain 最便宜的一档（200 gwei）上约 0.84 BNB。（之后在测试网实测：订阅余额到 0.0515 tBNB 时同一个请求就被回调了，远低于公式算的 0.21 tBNB，实际要求比估计的低。）现在 `DRAW_BUDGET` 为 60（最多 20 次完整检查），`MIN_CALLBACK_GAS` 500,000，gas 保险留 100,000（`DRAW_RESERVE_GAS`）；VRF 设置应给 500,000（主网约 0.2 BNB 押在订阅里）。存储全冷时实测最坏的一次开奖约 380,000 gas，预算先于保险用完。
- **取舍。** 大多数持票人不再持有时，能找到的中奖者更少：1,000 张票、每次 6 个奖、20 个随机数，80%、90%、95% 不持有时 120 个奖发出 84、40、21 个（v13.3.0：120、96、45）。没找到的奖留在奖池。
- **从版本 3 升级：** 版本 3 的 `setVrfConfig` 拒绝低于 1,000,000 的设置，所以先升级模板，再 `setVrfConfig(500,000)`。

## v13.3.0 相对 v13.2.0 的改动

只改了 `PikaLuckyxApp`（`VERSION` 3）；hook、FOMOX、共用基类和**审核的四个合约都没有变化**。v13.1.0 到 v13.3.0 都不在主网上。

- **在 VRF 回调里开奖。** v13.2.0 在 `payout` 里抽中奖者，那时随机数已经公开，一票一个钱包的玩家可以让所有钱包都不持币，只给会被抽中的那个钱包补币。现在 `rawFulfillRandomWords` 在协调器那笔公开随机数的交易里就抽出中奖者，把票号存进一个槽（`picks`，`drawnOf(token)` 可查）；`payout` 只负责发，中奖者之后不必再持有。持币在随机数可知之前就判定。剩下的口子：协调器的开奖谁都能提交，看到预言机待上链的证明的人仍可以抢在它前面（同一个区块里，开奖之前）把币转进被抽中的钱包，借来的币也可以。
- **只看余额。** 不再记录卖出（LUCKYX 不再有 `soldPeriod`，也不再发 `Disqualified`）；随机数到达时，持有人余额不少于本期这些票的买入交付的数量，票才能中奖（`holderOf(token, account)` 返回票数、这个数量和此刻是否持有）。`Holder.unusedSoldPeriod` 保留存储布局；`picks` 追加在最后。
- **回调有上限。** `DRAW_BUDGET` 350（已中奖地址的票记 1，其余记 3：最多 116 次完整检查），每个奖随机抽 24 次再共用一遍顺序扫描，和以前一样。剩余 gas 不到 150,000 时停止看票，回调一定能写完结果。存储全冷时实测最坏的一次开奖（发布字节码）1,855,870 gas；VRF 设置应给 2,500,000（BSC 协调器的上限），`setVrfConfig` 和 `requestDraw` 拒绝低于 1,000,000 的设置（从版本 1、2 升级的代理在重新设置 VRF 之前不能开奖）。发奖现在约 49,000～245,000 gas。
- **`abandonDraw`** 只能结束请求后 `DRAW_TIMEOUT` 内没有回应的开奖；已开奖的期中奖者已定，keeper 窗口过后谁都能发。
- **从版本 1、2 升级：** 先发完所有已开奖的期、等待中的请求有了结果（旧版本开出的期没有存下的中奖票号），再升级，并在同一批里设置 VRF 回调 gas。

## v13.2.0 相对 v13.1.0 的改动

对 v13.1.0 做内部资金安全审计（2026-11-30：3 个高危、2 个中危，都在奖池模板里）之后，对 FOMOX / LUCKYX 模板和 hook 成交通知的修复。**审核的四个合约没有变化**：源码、它们编译用到的文件以及 Hardhat 发布产物的字节码（含 metadata 哈希）与 v13.0.0 相同。v13.1.0 和 v13.2.0 都不在主网上。

- **Hook 成交通知第 2 代（`TRADE_FEED_VERSION = 2`）。** `IPikaTradeApp.onTrade` 多了第五个参数 `memeAmount`：买入是这笔成交交付的项目代币数量（池子输出减项目费），卖出是池子收到的数量。`TRADE_FEED_GAS` 从 250,000 提到 300,000（FOMOX 最贵的一次通知在冷存储下约 21 万）。hook 的其余部分没有改，成交、收费、挂单和 v13.1.0 相同。
- **奖励代币（`PikaPrizeAppBase`）。** v13.1.0 里任何人调用都会把奖金换成发起者指定的代币，保护价取同一笔交易里 PancakeSwap 交易对的现价，兑换花了多少按余额差推算。调用者可以在自己的 `settle` 前后移动这个价格拿走获奖者的奖金；恶意代币可以在兑换途中把别的项目的手续费推进模板、让它被付出两次，或者让每次结算都回滚。现在项目只能选登记表 owner 名单里的代币（`setRewardToken`、`rewardTokenAllowed`）；只有登记表的 keeper 调用并给出每单位报价币最少接受多少（`minRewardRate`，按 `RATE_UNIT` 计）时才兑换，一次调用一笔，先换到模板自己名下再按比例分；其他人的调用、keeper 不给价格、代币已移出名单、兑换失败，都发报价币。兑换成功就按花掉全部输入记账，不再读余额。模板持有重入锁时 `_book`（`onProjectFee` 的记账）回滚。
- **keeper 窗口。** FOMOX 截止后、FOMOX 结算后、LUCKYX 随机数到达后的 `KEEPER_WINDOW`（10 分钟）内，只有登记表的 keeper 能调 `settle`、`distribute`、`payout`，之后任何人都能调。这三个函数多了参数 `minRewardRate`。
- **持币。** 地址持有的项目代币不少于它本轮（本期）计入的买入所交付的数量，才有名次、份额或中奖资格（FOMOX 的 `boughtOf`，LUCKYX 的 `Holder.bought` / `holdingOf`）。v13.1.0 只认被报告的卖出，把币转给另一个地址再卖，名次和票都还在。没有代码又不是 `tx.origin` 的买家（在构造函数里交易的合约）被忽略。
- **有上限的 LUCKYX 抽奖。** v13.1.0 的发奖把每张票和「已排除的持有人」列表逐个比较（平方级），不合格的持有人有几百个时就超过 BNB Chain 单笔交易 16,777,216 的 gas 上限，这一期永远停在「已出随机数」。现在一次发奖里每张票最多看一次（每张票一个位），有固定预算（`DRAW_BUDGET` 500：持有人卖出过的票记 1，其余记 3），所有奖共用一遍兜底扫描；结果只取决于随机数和链上状态。单独一笔交易、存储全冷时实测最坏的一次发奖 2,974,712 gas，按 keeper 最多发 5,000,000 gas 定的。预算没覆盖到的奖留在奖池（1,000 张票、95% 卖出过时约七成的奖能发出）。`abandonDraw`：请求开奖后 `DRAW_TIMEOUT`（24 小时）没有回应，或随机数到达后同样时间内没有发奖的，任何人可以结束这一期，不发奖。
- **版本和存储。** 两个模板的 `VERSION` 为 2。存储相对 v13.1.0 只追加：名单占共用预留区的一个槽，FOMOX 末尾加 `boughtOf`，`Distribution`、`Period`、`Holder` 的新字段都在这些结构体原有的槽里。新事件：`RewardTokenSet`、`DrawAbandoned`。
- **没有改的**（已知，低风险）：经其他路由的成交记在 `tx.origin` 名下；被取消资格的地址连买 32 笔可以让一轮 FOMOX 没有获奖者；LUCKYX 票满就开奖，不看奖池大小；按报价币计的参数范围在链下检查。
- **持币规则已知的局限**（LUCKYX 的这一条 v13.3.0 已解决，见上一节）。持币在结算 / 发奖时读取。LUCKYX 的随机数在发奖之前就公开，所以一票一个钱包的玩家可以让所有钱包都不持币，等随机数出来再把一张票的币转进被抽中的钱包：这条规则对这样的玩家没有成本。买下一期全部的票本来就在规则之内，划不划算取决于项目的最低买入、手续费和启动门槛，不取决于资格规则。FOMOX 的名次和权重按地址累计，要求该地址持有本轮买入的全部数量。

## v13.1.0 相对 v13.0.0 的改动

新增外盘的两个可选应用模板，以及它们需要的 hook 成交通知。**审核的四个合约没有变化**：源码、它们编译用到的文件（包括 `src/pika-apps/interfaces/IPikaApps.sol`）以及 Hardhat 发布产物的字节码（含元数据哈希）都与 v13.0.0 相同。

- **Hook 逐笔成交通知，第 1 代（`PikaHook`，`TRADE_FEED_VERSION = 1`）。** 毕业时中枢登记池子，hook 读代币的 `feeSlots()`，对 `notify` 的槽位做一次限 30,000 gas 的 `tradeFeed()` 静态调用，按槽位顺序记下返回 true 的，最多 `MAX_TRADE_FEEDS = 2` 个（`TradeFeedAdded`）。读不出槽位的代币、没有这个函数的模板（三个默认模板）没有通知；毕业不会因此失败。此后该池每笔成交在收完手续费、`notifyPoolFee` 记账之后，逐个调用 `onTrade(token, trader, buy, quoteValue)`，固定 `TRADE_FEED_GAS = 250,000`、包在 `try` 里：应用回滚或耗尽 gas 都不影响成交（`TradeFeedFailed`）。调用前要求剩余 gas 至少 `250,000 × 64/63 + 10,000`（否则 `InsufficientGasForApps`），交易者不能故意少给 gas 让应用记不上（例如卖出不被记录）。`quoteValue` 买入是付出的报价币（池子收入加平台费），卖出是毛报价币输出。交易者：locker 是 Pika 路由时取路由的 `trader()`，locker 没有代码时取 locker，否则取 `tx.origin`（ERC-4337 bundler 或中继之后就是 bundler）。挂单成交和曲线内盘成交不通知。
- **Hook 的存储和 ABI。** `poolToken` 改为 `poolRefs`（池子的代币和通知数量放在同一个字里，没有成交类应用的项目每笔成交不多读存储），另加 `feeds` 映射；`poolToken(PoolId)` 的 ABI 不变。新增 `tradeFeeds(token)`、上述常量、`TradeFeedAdded`、`TradeFeedFailed`、`InsufficientGasForApps`。Hook 不可升级，要部署新的 hook 才生效。
- **`PikaFomoxApp`（模板键 `fomox`，版本 1）**：倒计时轮次；每笔不低于项目最低额的合格买入重置截止时间，倒计时随轮次缩短；截止后最后 3 个不同的合格买家、本轮参与者（按合格买入额比例）和下一轮种子分奖池。
- **`PikaLuckyxApp`（模板键 `luckyx`，版本 1）**：每 N 笔合格买入（或超过最长时长）用 Chainlink VRF v2.5 开一次奖，一个大奖加最多 5 个小奖；每个地址每期最多中一个奖。
- **`PikaPrizeAppBase`**，两者共用：它们是普通的 Contract 类模板（每个模板一个 UUPS 代理，只能由登记表的 `upgradeAuthority` 升级），经现有手续费槽位收项目费。报价币手续费直接进项目奖池；meme 手续费先记账，由 keeper 经项目自己的路由卖成报价币（`convert`，最低输出用 `previewConvert`）。自动发奖：发报价币，或经 PancakeSwap V2 换成指定的奖励代币（不低于交易对现价的 90%，否则改发报价币）；转账失败的记为待领，由获奖者 `claim`。keeper 的 gas 按登记表 owner 为每种报价币设的费率从奖池报销，每次最多奖池的 10%（参与者每笔最多该笔的 10%）。合约地址、平台账户、创建者手续费钱包和项目发起者不能中奖。除了升级权限方升级模板，owner 和发起者都没有动用奖池的入口。
- **`IPikaTradeApp`**（`tradeFeed()`、`onTrade(...)`）单独放在 `interfaces/IPikaTradeApps.sol`，使四个审核合约编译用到的 `IPikaApps.sol` 保持不变。

**上线不升级任何线上合约。** 部署钱包部署新的 hook 和新的 `PikaOrderDeployer`（挂单管理器实现绑定一个 hook），都绑定到中枢，再部署两个模板的实现和代理。中枢 owner 执行一批 timelock 调用：`hub.setComponents`（沿用线上路由和仓位合约，换新 hook 和订单部署器）、`registry.addTemplate` 上架 `fomox` 和 `luckyx`、`registry.setMaxApps(2)`、两个模板的 Gas 收款地址和各报价币 Gas 费、LUCKYX 的 VRF 设置；VRF 订阅 owner 把 LUCKYX 代理加为 consumer。中枢、代币实现、两个 OpenFour 模块、登记表、默认模板、路由、TradeLens 和 Guard 都保持原样。此前创建的项目固定在旧组件和旧 hook 上，没有成交通知。以上都还没有部署；新增部分尚未经过独立审计。

两个模板的测试和这次上线的部署脚本留在主仓库：应用属于外盘，不在 OpenFour 的审核范围内。本仓库导出的创建、交易、迁移测试在新 hook 上运行（没有成交类应用、通知数量为零），无需修改全部通过。

## v13.0.0 相对 v12.12.1 的改动

只改版本号的发布，用来给 OpenFour 审核开启 `v13` 这条线：Solidity 源码、测试、脚本和构建配置与 v12.12.1（主仓库 `f03837d`）逐字节相同，只有 `package.json` 和 `package-lock.json` 换了版本号。链上 `PikaLaunchFactory.PROTOCOL_VERSION` 仍是 **12**，部署脚本的检查、服务端的协议版本和 ABI 目录名也不变。从这里起本仓库的大版本不再跟随协议版本；次版本和修订号的含义不变。

## v12.12.1 相对 v12.12.0 的改动

- 毕业的两种资产统一按 `余额 - pendingTreasuryQuote[asset]` 计算可用金额。Pika 代币同时作为其他项目报价币时，它随后毕业也会保留对国库的欠款，入池和尾差销毁均不能挪用。实际余额低于已有债务时以 `InvalidConfiguration` 拒绝。
- 回归覆盖多个项目共用该代币作报价币、两种资产排序、额外捐赠、毕业前后领取，以及未预留资金不足时拒绝毕业。主网和测试网的真实 Core 分叉均增加交叉报价币生命周期用例。

本次为实现修正，不改变公开接口、存储布局或应用模板版本。修复适用于新部署的中枢；发布源码不会改变已有中枢，也不能恢复此前已经销毁的资产。

## v12.12.0 相对 v12.11.0 的改动

来自 2026-11-08c 独立审计（主仓库 `docs/audit-2026-11-08c-fresh-audit.md`）的修复：

- **迁移按托管合约的实际报价币定价（D-1）。** `PikaMigrateModule.executeMigration` 在托管报价币余额低于 `totalRaised` 时不再回滚，而是把 `min(totalRaised, 余额)` 作为定价金额交给中枢，其余记作金库余款。正常运行中两者一致（防狙击附加费不计入募集额）；这次改动只是去掉了"售罄项目永远留在已关闭曲线上"的可能。中枢仍核对告知的资金是否到账以及价格余量。
- **只付平台费的推送（F-1）。** `PikaToken.pushPlatformFees()` 把两本账里的平台费和项目费抽成付给金库，不通知任何应用；项目费部分留给不变的 `pushFees`。事件为 `FeesPushed(asset, platform, cut, 0)`。
- **删除不可达的铸仓兜底（O-1）。** v12.10.0 在 `PikaBurnedLiquidity.mint` 里加的"少一个单位重推"分支永远不会执行：按数量推出的流动性在池子向上取整的收费下不会比该数量贵（代数说明见库的注释；`test/audit-2026-11-08c/FreshAudit.t.sol` 两组各 50,000 次模糊）。`mint` 现在直接用推出的流动性。

存储布局不变（代币只增函数，模块和库只改代码）。四个受审合约中 `PikaToken` 和 `PikaMigrateModule` 有改动，`PikaTokenModule` 不变，`PikaLaunchFactory` 只改注释。回归用例：`test/audit-2026-11-08c/FreshAuditFixes.t.sol`。

## v12.11.0 相对 v12.10.0 的改动

- 报价币最低目标按精度缩放。常量 getter `MIN_TARGET_FLOOR()` 替换为 `TARGET_FLOOR_DIVISOR()` 和 `targetFloor(uint8)`，ABI 使用方须采用新接口。
- 开盘价格离协议两端的余量由 4 倍改为 20,000 倍，与全区间毕业仓位的最低资产用量校验匹配；已有供应量和流动性上限仍然有效。
- 准入回归覆盖 6/18 位精度目标，以及当前 `MIN_SUPPLY` 到最大供应量的参数角点；导出清单补入 2026-11-08c 的流动性取整、keeper 滑点和 gas 测试。

不改变存储布局或应用模板版本。中枢不可升级，这些准入规则须部署新中枢才会生效；发布源码不会改变现有项目。

## v12.10.0 相对 v12.9.0 的改动

- **分红模板 v15，滞留手续费兜底（审计 2026-11-08b M-1）**：释放只在有份额时进行，所以一个最低持仓设得没人达到的项目会把推到分红槽的手续费永久留在 `unreleased` 里。v15 新增 `sharesZeroSince(token)`（登记时起算，首个持有人出现时清零，最后一个持有人的份额归零时重新起算；只在总份额跨越零时写）和 `redirectStranded(token)`：项目连续 `STRANDED_DELAY`（30 天）没有任何份额后，任何人可把两种资产的未释放手续费付给该项目的创建者费钱包（项目费没有槽接的余数本来就归它），发 `StrandedFeesRedirected`。持有人已记入 `owed` 的收益不受影响。v15 之前登记的项目第一次调用只起算时钟。`IPikaAppToken` 新增 `creatorFeeRecipient()`（代币早已提供）。
- **烧毁仓位铸造的取整兜底（L-3）**：`PikaBurnedLiquidity.mint` 先照常从中枢持有量推流动性，再按池子自己的算式（`SqrtPriceMath.getAmount0Delta` / `getAmount1Delta` 向上取整）核对收费；只有超过交给位置管理器的上限时，才改用 `max − 1` 再推一次（推导量比上限少 1，收费最多比推导量多 1，所以必在上限内）。正常取整的项目流动性与之前完全相同。中枢毕业和流动性模板的派发都经过这里。

存储布局：分红模板在末尾追加一个映射 `sharesZeroSince`，其余模板不变；接口只增不改。中枢的字节码因库改动而变化，须整套重新部署才生效；已部署的不可升级合约不受发布源码影响。

## v12.9.0 相对 v12.7.0 的改动

- **v12.8.0，Core 记为平台账户（T-4）**：`PikaToken._initPika` 把中枢当前的 Core 记为项目自己的账户，Core 在一笔交易内持有的代币不计分红份额，也不能被提名为创建者费钱包。
- **v12.8.0，挂单下限按报价币计（T-5）**：`PikaOrderManager` 固定的 `MIN_INPUT = 1e6` 改为 `minQuoteInput()` = 报价币单位的 1/100（`MIN_INPUT_DIVISOR`）；买单按存入的报价币、卖单按 meme 在区间远端的折算。`PikaOrderDeployer` 把报价币精度作为克隆的第 41 个不可变字节带入，旧的 40 字节参数被拒绝。
- **v12.8.0，路由先准入再调 `permit`（T-6）**：`swap` 与 `swapWithPermit` 共用 `_admit`，先检查参数、中枢 `isLaunch`、代币的 `routerContext`、`tradingStarted` 和钉死的路由，才会调用代币。`IPikaHub.isLaunch` 注明它对 Core 外初始化的克隆也成立，自身不授予任何交易资格。
- **v12.9.0，撤销已成交挂单（N-4）**：`PikaOrderManager._close` 返回仓位是否已不含任何输入资产。对已全部转换的单调 `cancelOrder` 等同于 `settle` + `claim`，保留 `Settled`、不发 `OrderCancelled`；只有区间里还有本金的单才记 `Cancelled`。付款和费用不变。
- **v12.9.0，`PoolGraduated` 注释（O-2）**：事件的 `memeAmount` 注明是 vault 搬来的全部代币（含随后烧掉的未售零头），入池量见 `GraduationPositionBurned.memeUsed`。ABI 不变。

除挂单合约克隆的不可变参数外，没有存储布局、接口或模板版本变化，且只影响本版本之后部署的克隆。发布源码不会改变已部署的不可升级中枢、代币和挂单合约。

## v12.7.0 相对 v12.6.1 的改动与升级兼容

- **分红模板 v14**：已有份额也重新检查平台账户资格，领取同样同步资格，保留已赚收益。
  **新 treasury 接任前**，运营必须在所有相关项目中预先排除新地址、验证份额为零，分批处理。
  按调用同步不能重建旧中枢历史上变更 treasury 的时间。固定轮换清单期间应暂停新建项目，切换后再刷新旧 treasury 的资格。
- **销毁模板 v3 / 流动性模板 v4**：新增 `buybackLimited`、`addLiquidityLimited` 及批量入口，按显式预算派发。
  未选资金和准备后新到的费用仍留在 pending；添加流动性的实际支出不得超过两侧预算，同一报价币的不同项目账本相互独立。
- **真实交换预览**：`previewSwap` 通过仅限自身调用的 `simulateSwap` 执行路由交易，再捕获其主动回滚。
  转账、授权、池状态和费用记账全部撤销；即使把预览作为链上交易发送也不能花掉 App 资金。
- **最低输出**：实际交换必须给非零最低输出；已平衡、无需交换的加流动性允许零。
  原派发接口保留，keeper 按链上模板版本选择限额入口。
- **供应量准入**：在创建前拒绝会立即售罄或明显提前毕业的小供应量，不改变 OpenFour 的售罄条件或迁移执行。

已对照主仓库 v12.6.1 比较三个模板的编译器存储布局，结果一致。这些模板升级**没有新增存储字段**，新增结构体仅用于 memory/calldata 预算。升级继续受原 registry/UUPS 权限约束。
发布源码不会改变已部署的不可升级中枢和代币。Keeper 仍需诚实选择价格保护；合约没有独立价格预言机，服务端的价格冲击/历史价格检查不在本仓库内，也不能据此宣称已防恶意 keeper 密钥。

本快照还包含此前已有行为：小额分红记账加入当前释放窗口；排除的合约保留可领收益，管理员只能在 **180 天**后回收未领部分；
部分成交的费用预留退款记入交换调用者的 Vault delta；treasury 和创建者费用接收人均通过两步接任变更。

## 信任与权限

- 中枢 owner 控制新项目准入、默认值和未来组件，不能增发代币或取走销毁 LP。创建和毕业的准入分开，停止新创建不必阻断旧项目毕业。
- Core 之外初始化的克隆可登记，但没有受信任 Core 记录不能毕业。
- Pika 模块实现将 `(hub, core)` 固定为不可变量；OpenFour 治理保留 beacon、Core、Registry 等权限。已有项目也跟随 beacon，不能把旧 beacon 升级成绑定另一中枢/Core 的实现；不兼容的接线或存储应使用新模块键和单独审核的组合。
- 平台的独立升级权限可升级共享 App，影响存量项目。错误的 holder-book 升级可能阻断转账；暂停 sink 不绕过持仓记账，也不暂停分红领取。
- Guardian 只能收紧：停创建、撤销 keeper、禁用模板或暂停其交易入口。
- FOMOX / LUCKYX 模板（v13.5.0，不在主网上）给登记表 owner 的只有 Gas 收款地址、按报价币设的 Gas 费、奖励代币名单和 LUCKYX 的 VRF 设置；每次报销最多奖池的 10%。keeper 用奖励代币发奖时给的最低兑换价也是信任假设（给得太低就有被夹的空间），并应在 10 分钟窗口内结算。keeper 兑换 meme 手续费时须诚实给最低输出、截止后应尽快结算；它拿不走奖池。
- 主网部署脚本当前的 owner 和升级延时均为 **零**，并检查 Safe 门槛；guardian 可以是 Safe，keeper 可以是部署钱包（见“BSC 主网部署”）。这是治理选择，不提供强制响应窗口；线上实际权限需要单独核对。

## 构建与验证

使用 Node **≥22.13**（验证环境为 Node 24）、npm 和 Foundry。via-IR 编译一次只跑一路。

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

| 源码 | 发布编译器 |
| --- | --- |
| 代币、代币模块、迁移模块、中枢 | Hardhat solc **0.8.24**、optimizer **200**、**viaIR**、**paris** |
| 外盘与 App | solc **0.8.26**、optimizer **200**、**viaIR**、**cancun** |

默认 Foundry 测试通过 `PikaRelease` 从 Hardhat 产物部署四个审核合约，所以必须先构建 Hardhat。
lite 配置使用自己的全部合约产物。四个审核合约不 import 外盘实现，也不使用 transient storage。

真实链分叉（仅本地模拟，不广播）：

```bash
RUN_PIKA_FORK=true RPC_URL=<BSC-mainnet-RPC> forge test --match-path 'test/fork/*'
RUN_PIKA_OPENFOUR_FORK=true TESTNET_RPC_URL=<BSC-testnet-RPC> \
  OPENFOUR_REGISTRY=<developer-owned-fork-registry> PRIVATE_KEY=<its-owner-and-Core-signer> \
  PONS_QUOTE=<test-quote> forge test --match-path 'test/openfour-fork/*' --isolate -vv
```

| 测试 | 覆盖 |
| --- | --- |
| `test/openfour/PikaOpenFourLaunch.t.sol` | 创建、校验、登记、内盘、迁移、假克隆、Core/组合切换 |
| `test/fork/DeployPikaMainnet.t.sol` | 真实主网 Core 与 Infinity、整套部署、权限交接、两种报价币与 Pika 报价币国库预留 |
| `test/fork/OpenFourBondingCurve.t.sol`、`OpenFourSimpleTrade.t.sol` | 本地替身与已登记主网实现的对照 |
| `test/openfour-fork/PikaOpenFourTestnetFork.t.sol` | 真实测试网 Core 生命周期、签名、费用、Pika 报价币国库预留与分步 gas |
| `test/pika-launch/PikaInfinityFlow.t.sol` | 毕业与外盘完整路径 |
| Project fee、cut、pending fee、auto-push、fee-push 测试 | 费用记账、去向、原子通知和领取 |
| Guardian、timelock 测试 | 准入、暂停、紧急与管理权限 |
| `test/pika-market/PikaOpenLiquidity.t.sol` | 销毁 NFT、第三方流动性、提现权限、共享 App 账本 |
| `test/pika-launch/PikaTreasurySupplySafety.t.sol` | Treasury 资格、最低供应量、跨项目报价币预留、捐赠、资金缺口与领取顺序 |
| `test/pika-apps/PikaDispatchSafety.t.sol` | 预览回滚、自调用鉴权、预算、项目隔离、零最低输出拒绝、批量失败隔离 |
| `test/audit-2026-11-07b/IndependentReview.t.sol` | 报价币精度与供应量/目标边界、迁移鉴权、部分成交退款和分红排除 |
| `test/audit-2026-11-08c/FreshAudit.t.sol`、`GasProbe.t.sol` | 两组各 50,000 次的流动性取整模糊测试、keeper 滑点、订单价格保护和热路径 gas |
| `test/audit-2026-11-08c/FreshAuditFixes.t.sol` | 托管报价币缺口下的毕业、应用回滚时只付平台费的推送、两种推送的组合 |

`test/helpers` 包含本地 OpenFour 替身和真实 Infinity 产物部署 helper。本地 mock 不能替代对 OpenFour 闭源内部实现的审计。
Gas 随应用和持仓状态变化，请用本版本 `test_GasOnRealCore --isolate` 重测，不沿用旧版本数字。

## 本快照验证结果

2026-12-03（v13.7.0），在本仓库的全新克隆中导入 `45738b9d` 的审核源码（`git diff v13.6.0 -- src` 只涉及 `PikaFomoxApp.sol`），Hardhat 双编译器构建（**129 个文件**；`PikaFomoxApp` 发布配置下 22,843 字节）、lite 配置（**121 项通过**）、默认发布配置（**129 项通过、3 项跳过**）都通过。主仓库里 lite 配置下奖池应用测试 37 项、审计回归 140 项（含新加的截止时间测试）通过。创建、交易、毕业路径没有改动，两组分叉测试没有重跑。

之前：2026-12-02（v13.6.0），在本仓库的全新克隆中导入 `72c2c5d1` 的审核源码（`git diff v13.5.0 -- src` 只涉及 `PikaDividendApp.sol`），Hardhat 双编译器构建（**129 个文件**；`PikaDividendApp` 16,157 字节）、lite 配置（**121 项通过**）、默认发布配置（**129 项通过、3 项跳过**）都通过。主仓库里分红代币测试（lite 全套 441 项、发布配置下 8 项）通过；BSC 主网分叉上把线上分红代理升级到 v16 后，主网实盘 21 个场景全部通过。创建、交易、毕业路径没有改动，没有重跑两组分叉测试。

之前：2026-12-01（v13.5.0），在本仓库的全新克隆中导入 `32e02a60` 的审核源码（`git diff v13.4.0 -- src` 只涉及 `PikaLuckyxApp.sol` 和新增的 `PikaLuckyxDraw.sol`），Hardhat 双编译器构建（**129 个文件**；`PikaLuckyxApp` 24,432 字节、`PikaLuckyxDraw` 3,121 字节）、lite 配置（**121 项通过**）、默认发布配置（**129 项通过、3 项跳过**）都通过。主仓库里奖池模板测试和审计回归（lite）通过，LUCKYX 版本 5 的测试和 Gas 测量在发布配置（via-IR）下通过。

之前：2026-11-30（v13.4.0），在本仓库的全新克隆中导入 `03537647` 的审核源码（`git diff v13.3.0 -- src` 只涉及 `PikaLuckyxApp.sol`），Hardhat 双编译器构建（**128 个文件**；`PikaLuckyxApp` 23,890 字节）、lite 配置（**121 项通过**）、默认发布配置（**129 项通过、3 项跳过**）都通过。主仓库里奖池模板测试和审计回归共 141 项通过。BSC 测试网上 LUCKYX 已原地升级到版本 4（FOMOX 到版本 2，换了第 2 代成交通知的 hook）；一次在版本 3 时申请的开奖收到了真实的 Chainlink VRF 回调，升级后由 keeper 发奖。完整的版本 4 开奖还没在测试网跑过。

2026-11-30（v13.3.0），在本仓库的全新克隆中导入 `ba098f43` 的审核源码（`git diff v13.2.0 -- src` 只涉及 `PikaLuckyxApp.sol`），使用固定依赖完成：

- Hardhat 双编译器构建（`--concurrency 1`）：**128 个文件通过**。审核的四个合约和它们编译用到的文件自 v13.0.0 起没有变化。`PikaHook` 9,607 字节，`PikaFomoxApp` 22,818，`PikaLuckyxApp` 23,892。
- lite 配置：**121 项通过**。
- 默认发布配置：**129 项通过、3 项跳过**（真实链上的测试组；创建、交易、毕业路径没有变化，这次没有重跑分叉测试）。
- 主仓库里（奖池模板自己的测试不导出）：模板测试和审计回归共 141 项，包括按发布字节码、存储全冷测的开奖 gas，并对这次改动做了独立复核。

2026-11-30（v13.2.0），在全新克隆中导入 `b452496a` 的审核源码（`src/` 与主仓库逐个文件核对），并使用固定依赖完成：

- Hardhat 双编译器构建（`--concurrency 1`）：**128 个文件通过**。`PikaToken`（21,397 字节）、`PikaTokenModule`（5,510）、`PikaMigrateModule`（4,080）、`PikaLaunchFactory`（21,697）的大小与 v13.0.0 的构建相同；它们的源码和编译用到的文件自 v13.1.0 起没有变化（`git diff v13.1.0 -- src` 只涉及 `PikaHook.sol`、三个奖池模板文件和 `IPikaTradeApps.sol`）。`PikaHook` 9,607 字节，`PikaFomoxApp` 22,818，`PikaLuckyxApp` 23,771。
- lite 配置：**121 项通过**。
- 默认发布配置：**129 项通过、3 项跳过**（跳过的是真实链分叉，随后单独启用）。
- BSC 主网分叉：**9 项通过**，覆盖 Core、带新 hook 的整套部署和曲线/交易模块。
- BSC 测试网真实 Core 分叉：**8 项通过**（`--isolate`，节点 `https://bsc-testnet-dataseed.bnbchain.org`）。只改了本地分叉状态，没有广播交易。
- 主仓库里（奖池模板自己的测试不导出）：lite 配置 407 项，发布构建下模板的 30 项测试和 39 项审计回归，主网上线演练的分叉测试（`PikaPrizeAppsLiveFork.t.sol`），以及对着真实 PancakeSwap V2 路由的奖励代币回归。

2026-11-29（v13.1.0），在全新克隆中导入 `9a532908` 的审核源码（`src/` 与主仓库逐个文件核对），并使用固定依赖完成：

- Hardhat 双编译器构建（`--concurrency 1`）：**128 个文件通过**。`PikaToken`（21,397 字节）、`PikaTokenModule`（5,510）、`PikaMigrateModule`（4,080）、`PikaLaunchFactory`（21,697）的运行时代码与 v13.0.0 的构建逐字节相同，含元数据哈希。`PikaHook` 9,559 字节，`PikaFomoxApp` 22,467，`PikaLuckyxApp` 21,995。
- lite 配置：**121 项通过**。
- 默认发布配置：**129 项通过、3 项跳过**（跳过的是真实链分叉，随后单独启用）。
- BSC 主网分叉：**9 项通过**，覆盖 Core、带新 hook 的整套部署和曲线/交易模块。
- BSC 测试网真实 Core 分叉：**8 项通过**（`--isolate`，节点 `https://bsc-testnet-dataseed.bnbchain.org`）。只改了本地分叉状态，没有广播交易。

2026-11-08（v13.0.0），在全新克隆中导入 `626b6a0` 的审核源码，并使用固定依赖完成：

- `git diff v12.12.1 HEAD -- src test script foundry.toml remappings.txt hardhat.config.js` 为空：受审源码、测试、脚本和构建配置与 v12.12.1 相同。
- Hardhat 双编译器构建（`--concurrency 1`）通过，124 个文件。
- lite 配置：**121 项通过**。
- 默认发布配置和真实链分叉没有重跑：编译的源码与 v12.12.1 完全相同，下文 v12.12.1 的结果对本 tag 同样成立。

2026-11-08（v12.12.1），使用全新克隆与固定依赖，将全部 97 个审核导出文件与主库 `f03837d` 逐一核对后完成：

- Hardhat 双编译器构建（`--concurrency 1`）：**124 个文件通过**。
- lite 配置：**121 项通过**。
- 默认发布配置：**129 项通过、3 项跳过**，随后单独启用真实链分叉测试。
- BSC 主网分叉：**8 项通过**；新增国库预留回归在区块 **132332298** 的真实 Core 上通过。
- BSC 测试网真实 Core 分叉：**8 项通过**（`--isolate`），包含同样的交叉报价币生命周期及成功领取国库欠款。以上仅修改本地分叉状态，没有广播交易。
- 国库预留模糊回归在两套配置中各通过 **256 次**，覆盖两种资产排序、1～3 个使用该报价币的项目及额外捐赠；另有回归分别验证不能挪用欠款补足池子资金，以及报价代币毕业前领取的顺序。
- 发布工厂产物与已提交源码一致，使用 **solc 0.8.24 / paris / viaIR / optimizer 200**。ABI 与 v12.12.0 完全一致，运行时代码为 **21,697 字节**，存储声明不变。

2026-11-08（v12.12.0），在全新克隆中导入 `638c7b0` 的审核源码，并使用固定依赖完成：

- Hardhat 双编译器构建（`--concurrency 1`）通过，124 个文件。
- lite 配置：**118 项通过**（含本版本新增的 3 项回归）。
- 默认发布配置：**125 项通过、3 项跳过**。
- BSC 主网分叉：**7 项通过**，覆盖 Core、部署和曲线/交易模块。
- 本版本没有跑 BSC 测试网真实 Core 分叉：验证环境里没有测试网 Registry、签名者和测试报价币的变量。它覆盖的创建路径自 v12.11.0（见下）起没有变化；本版本改的是迁移和手续费推送，由本地用例覆盖。
- 存储布局不变。`PikaToken` 新增 `pushPlatformFees`（及一个私有辅助函数）；`PikaMigrateModule`、`PikaBurnedLiquidity` 只改代码；`PikaLaunchFactory` 只改注释。

2026-11-08（v12.11.0），在全新克隆中导入 `ad23ca8` 的审核源码，并使用固定依赖完成：

- Hardhat 双编译器构建（`--concurrency 1`）通过。
- lite 配置：**115 项通过**。
- 默认发布配置：**122 项通过、3 项跳过**；随后单独启用真实链分叉测试。
- BSC 主网分叉：**7 项通过**，覆盖 Core、部署和曲线/交易模块。
- BSC 测试网真实 Core 分叉：使用开发者自有 Registry 与测试报价币，**7 项通过**（`--isolate`）。
  本次使用 `https://bsc-testnet-dataseed.bnbchain.org`；PublicNode 节点返回 HTTP 403。
- 相对 v12.10.0，没有应用源码或存储声明变化；中枢只改常量、校验和 getter，存储声明不变。

下表是 v13.2.0（2026-11-30）测试网分叉 `test_GasOnRealCore --isolate` 得到的交易 gas，并列出 v12.12.1（2026-11-08）作对照；按预算买并毕业现在多了 hook 查找成交通知的一步。这是可复现的测试场景，不是任意应用、余额、calldata 或链状态的 gas 上限。

| 步骤 | v13.2.0 Gas | v12.12.1 Gas |
| --- | ---: | ---: |
| 带分红应用创建，不首买 | 3,325,102 | 3,324,926 |
| 无应用创建 | 3,078,353 | 3,078,189 |
| 按预算买，新持有人 | 1,012,233 | 1,029,333 |
| 按数量买，新持有人 | 517,255 | 517,255 |
| 按数量买，已有持有人 | 483,055 | 483,055 |
| 卖出 | 454,343 | 454,343 |
| 按预算买并毕业 | 1,740,311 | 1,729,203 |
| 无应用按数量买，新持有人 | 484,545 | 484,557 |
