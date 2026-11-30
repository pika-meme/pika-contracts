// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { PikaAppBase } from "./PikaAppBase.sol";
import { IPikaAppToken, IPikaAppRegistry, IPikaSwapRouter } from "./interfaces/IPikaApps.sol";
import { IPikaTradeApp } from "./interfaces/IPikaTradeApps.sol";
import { OpenFourTypes } from "../openfour/libraries/OpenFourTypes.sol";

/// @notice What the prize templates read from a launch token besides `IPikaAppToken`.
interface IPikaPrizeToken {
    /// @notice The launch's hook, the only caller of `onTrade`.
    function hook() external view returns (address);
    function tradingStarted() external view returns (bool);
    function tradingRouter() external view returns (address);
}

/// @notice The hub's view of OpenFour Core's record of a launch (its creator).
interface IPikaPrizeHub {
    function coreRecord(address token) external view returns (OpenFourTypes.RuntimeConfig memory);
}

/// @notice PancakeSwap V2, for paying prizes in the launch's reward token.
interface IPikaV2Router {
    function factory() external view returns (address);
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface IPikaV2Factory {
    function getPair(address a, address b) external view returns (address);
}

interface IPikaV2Pair {
    function token0() external view returns (address);
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

/// @notice What the two prize templates (FOMOX, LUCKYX; docs/PIKA_APPS_FOMOX_LUCKYX.md) share: the prize pool of each
///         launch in its quote asset, the trade feed from the launch hook, the conversion of meme fees, the gas the
///         platform takes back from the pool for its keeper operations, and paying prizes (in quote, or in the launch's
///         reward token when a keeper pays) so that no recipient can ever block a settlement.
/// @dev Fees arrive through the launch's fee slot like every contract template (`onProjectFee`): a sell's share in
///      quote joins the pool at once; a buy's share is meme and waits (`pendingMeme`) until a keeper sells it on the
///      launch's own pool (`convert`, through the launch router, like the sinks' dispatches). Only quote is ever a
///      prize. Nobody can take the pool: there is no owner withdrawal and the creator has no entry at all; the
///      registry's owner (the platform timelock) only sets the keeper gas fees, which every operation caps at
///      `MAX_GAS_SHARE_BPS` of the pool (`_gasFee`), the gas recipient, the reward tokens a launch may choose from and,
///      for LUCKYX, the VRF settings. Payments that fail (a blacklisting or reverting recipient or token) are credited
///      to the recipient (`owed`, `claim`) instead of blocking anything. Entries that move funds hold the reentrancy
///      lock; while it is held, trades reported by the hook are ignored (the template's own conversion swaps) and a
///      fee push is refused (`_book`), so nothing can change the books in the middle of a payment.
///
///      Reward tokens (audit 2026-11-30, H-1, H-2, M-1): a launch may name one only from the platform's list
///      (`rewardTokenAllowed`), and prizes are swapped into it only when a keeper pays and names the least it accepts
///      per unit of quote (`minRewardRate`, from a reference price the caller cannot move). Anyone else's call, a
///      keeper's call without a rate, a token taken off the list and a swap that fails all pay in quote. One swap
///      covers every prize of the call; the quote it spends is the amount handed to the router, never read back from
///      a balance.
///
///      Holding (audit 2026-11-30, M-2): the hook reports what each buy delivered; an account wins or shares only
///      while its balance of the launch token is at least what it bought in the round or period (`_holds`), so
///      passing the tokens on to be sold elsewhere forfeits like a sale. For `KEEPER_WINDOW` after a round or draw
///      is due only a keeper may settle it, so that balance cannot be borrowed for the length of the caller's own
///      transaction; after it anyone may.
abstract contract PikaPrizeAppBase is PikaAppBase, IPikaTradeApp {
    using SafeERC20 for IERC20;

    uint256 internal constant BPS = 10_000;
    /// @notice The most one keeper operation takes from a launch's pool for gas: 10%.
    uint256 public constant MAX_GAS_SHARE_BPS = 1000;
    /// @notice How long after a round or a draw is due only a keeper may settle or pay it; anyone may afterwards.
    uint256 public constant KEEPER_WINDOW = 10 minutes;
    /// @notice The unit of `minRewardRate`: reward-token units per this many units of quote.
    uint256 public constant RATE_UNIT = 1e18;
    /// @dev Gas for one reward-token swap and for one token transfer to a recipient: a token that burns gas cannot
    ///      stop a settlement.
    uint256 internal constant REWARD_SWAP_GAS = 500_000;
    uint256 internal constant TRANSFER_GAS = 120_000;
    uint256 private constant CREATOR_LOOKUP_GAS = 300_000;

    /// @notice PancakeSwap V2 router (and its factory) used for reward-token payouts.
    IPikaV2Router public immutable v2Router;
    IPikaV2Factory public immutable v2Factory;

    /// @notice Keeper gas the pool pays back, per quote asset, in its units: `op` per operation (a settlement, a draw
    ///         request or payout), `transfer` per payout transfer, `vrf` per Chainlink VRF request (LUCKYX), and
    ///         `minPrize`, the smallest LUCKYX prize worth a draw on the time fallback (about 10 USDT).
    struct QuoteFees {
        uint96 op;
        uint96 transfer;
        uint96 vrf;
        uint96 minPrize;
    }

    /// @notice Per launch, fixed at registration: the quote asset and the optional reward token.
    struct Launch {
        address quote;
        address rewardToken;
    }

    mapping(address quote => QuoteFees) public quoteFees;
    /// @notice Where the gas fees go (the keeper wallet); zero takes none.
    address public gasRecipient;
    mapping(address token => Launch) internal launches;
    /// @notice The free prize pool of a launch, in its quote asset: what the next settlement or draw shares.
    mapping(address token => uint256) public pool;
    /// @notice Buy-fee meme waiting for a keeper's `convert`.
    mapping(address token => uint256) public pendingMeme;
    /// @notice The launch creator (OpenFour Core's record), resolved lazily; excluded like the fee wallet.
    mapping(address token => address) public creatorOf;
    mapping(address token => bool) public creatorResolved;
    /// @notice Payments that could not be delivered, per asset and recipient, for `claim`.
    mapping(address asset => mapping(address account => uint256)) public owed;
    mapping(address asset => uint256) public totalOwed;
    /// @notice The reward tokens a launch may choose (the registry's owner keeps the list).
    mapping(address reward => bool) public rewardTokenAllowed;
    /// @dev Room for later shared fields (39: `rewardTokenAllowed` took one).
    uint256[39] private __prizeGap;

    error NotKeeper();
    error NotOwner();
    error NotDue();
    error NothingToDo();
    error MissingMinimumOutput();
    error SwapPreview(uint256 output);
    error InsufficientGas();
    error RewardShort();

    event QuoteFeesSet(address indexed quote, uint96 op, uint96 transfer, uint96 vrf, uint96 minPrize);
    event GasRecipientSet(address indexed recipient);
    event RewardTokenSet(address indexed reward, bool allowed);
    /// @notice Buy-fee meme sold on the launch pool into the prize pool.
    event Converted(address indexed token, uint256 memeIn, uint256 quoteOut, uint256 pool);
    /// @notice The pool paid `amount` of quote to `recipient` for a keeper operation (`op`: 1 settle, 2 distribute,
    ///         3 draw request, 4 draw payout).
    event GasReimbursed(address indexed token, address indexed recipient, uint8 op, uint256 amount);
    /// @notice A prize left the pool: `quoteAmount` of quote, delivered as `rewardAmount` of `asset` (the reward token
    ///         after a swap, or the quote itself when there is none or the swap failed).
    event PrizePaid(
        address indexed token,
        address indexed account,
        uint32 indexed round,
        uint8 kind,
        uint256 quoteAmount,
        address asset,
        uint256 rewardAmount
    );
    /// @notice A transfer to `account` failed; it can `claim` the amount.
    event PaymentCredited(address indexed asset, address indexed account, uint256 amount);
    event Claimed(address indexed asset, address indexed account, address to, uint256 amount);

    constructor(address registry_, address v2Router_) PikaAppBase(registry_) {
        if (v2Router_.code.length == 0) revert InvalidParams();
        v2Router = IPikaV2Router(v2Router_);
        v2Factory = IPikaV2Factory(IPikaV2Router(v2Router_).factory());
    }

    // ---------------------------------------------------------------------------------------------------------
    // Platform settings (the registry's owner, i.e. the timelock)
    // ---------------------------------------------------------------------------------------------------------

    function _requireOwner() internal view {
        if (msg.sender != IPikaAppRegistry(registry).owner()) revert NotOwner();
    }

    /// @notice Keeper gas fees and the LUCKYX minimum prize for one quote asset (its units). Every operation caps
    ///         what it takes at `MAX_GAS_SHARE_BPS` of the pool, and a participant's transfer fee at the same share of
    ///         what it is paid, whatever is set here.
    function setQuoteFees(address quote, uint96 op, uint96 transfer, uint96 vrf, uint96 minPrize) external {
        _requireOwner();
        quoteFees[quote] = QuoteFees(op, transfer, vrf, minPrize);
        emit QuoteFeesSet(quote, op, transfer, vrf, minPrize);
    }

    function setGasRecipient(address recipient) external {
        _requireOwner();
        gasRecipient = recipient;
        emit GasRecipientSet(recipient);
    }

    /// @notice Put `reward` on or take it off the list of reward tokens. Only listed tokens can be chosen at
    ///         creation; a launch whose token leaves the list is paid in quote from then on. List plain ERC20s only
    ///         (no transfer fee, no rebasing, no hooks on transfer) with a deep PancakeSwap V2 pair against the
    ///         quotes they will be paired with.
    function setRewardToken(address reward, bool allowed) external {
        _requireOwner();
        if (allowed && reward.code.length == 0) revert InvalidParams();
        rewardTokenAllowed[reward] = allowed;
        emit RewardTokenSet(reward, allowed);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Fees and the trade feed
    // ---------------------------------------------------------------------------------------------------------

    function tradeFeed() external pure returns (bool) {
        return true;
    }

    /// @inheritdoc IPikaTradeApp
    /// @dev Only the launch's own hook. Ignored while this template is in one of its own entries (its conversion swap
    ///      on the pool). A buy by an address without code that did not send the transaction is ignored too: that is
    ///      a contract trading from its constructor, which would pass for a wallet now and never be payable.
    function onTrade(address token, address trader, bool buy, uint256 quoteValue, uint256 memeAmount) external {
        if (!registered[token] || msg.sender != IPikaPrizeToken(token).hook()) revert Unauthorized();
        if (_reentrancyGuardEntered()) return;
        if (buy && trader.code.length == 0 && trader != tx.origin) return;
        _onTrade(token, trader, buy, quoteValue, memeAmount);
    }

    function _onTrade(address token, address trader, bool buy, uint256 quoteValue, uint256 memeAmount)
        internal
        virtual;

    /// @dev Sell fees are quote and join the pool; buy fees are meme and wait for `convert`. Refused while one of
    ///      this template's entries is running: no path of the template pushes a launch's fees, so a push arriving
    ///      then comes from a token called in the middle of a payment (audit 2026-11-30, H-2). The push reverts and
    ///      the fees stay booked in the launch token for the next one.
    function _book(address token, address asset, uint256 amount) internal override {
        if (_reentrancyGuardEntered()) revert Unauthorized();
        if (asset == token) pendingMeme[token] += amount;
        else pool[token] += amount;
    }

    /// @dev Registration common to both templates: the quote and the reward token, which must be on the platform's
    ///      list and have a PancakeSwap V2 pair against the quote holding reserves.
    function _registerLaunch(address token, address rewardToken) internal {
        address quote = _quote(token);
        if (rewardToken != address(0)) {
            if (!rewardTokenAllowed[rewardToken] || rewardToken == quote || rewardToken == token) {
                revert InvalidParams();
            }
            address pair = v2Factory.getPair(quote, rewardToken);
            if (pair == address(0)) revert InvalidParams();
            (uint112 r0, uint112 r1,) = IPikaV2Pair(pair).getReserves();
            if (r0 == 0 || r1 == 0) revert InvalidParams();
        }
        launches[token] = Launch(quote, rewardToken);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Converting meme fees
    // ---------------------------------------------------------------------------------------------------------

    /// @notice Sell `amountIn` of the launch's pending meme (all of it when zero) on its pool into the prize pool.
    ///         Keeper-only: `minOut` guards the sale, which the router fills in full or reverts. The keeper runs it
    ///         once the meme is worth about 10 USDT.
    function convert(address token, uint256 amountIn, uint256 minOut, uint256 deadline)
        external
        nonReentrant
        returns (uint256 spent, uint256 out)
    {
        _requireActive();
        _requireKeeperCaller();
        _requireRegistered(token);
        uint256 pending = pendingMeme[token];
        if (amountIn == 0 || amountIn > pending) amountIn = pending;
        if (amountIn == 0) revert NothingToDo();
        (spent, out) = _sellMeme(token, amountIn, minOut, deadline);
        pendingMeme[token] = pending - spent;
        uint256 p = pool[token] + out;
        pool[token] = p;
        _resolveCreator(token);
        emit Converted(token, spent, out, p);
    }

    /// @notice What `convert` would get for `amountIn` meme now, pool depth and fees included. Use with eth_call:
    ///         the inner swap always reverts.
    function previewConvert(address token, uint256 amountIn) external nonReentrant returns (uint256 output) {
        _requireRegistered(token);
        if (amountIn == 0 || amountIn > pendingMeme[token]) revert InvalidParams();
        try this.simulateConvert(token, amountIn) {
            revert InvalidParams();
        } catch (bytes memory reason) {
            if (reason.length == 36 && bytes4(reason) == SwapPreview.selector) {
                assembly ("memory-safe") {
                    output := mload(add(reason, 36))
                }
                return output;
            }
            assembly ("memory-safe") { revert(add(reason, 32), mload(reason)) }
        }
    }

    /// @dev Only `previewConvert` reaches this; it always reverts.
    function simulateConvert(address token, uint256 amountIn) external {
        if (msg.sender != address(this)) revert Unauthorized();
        (, uint256 output) = _sellMeme(token, amountIn, 1, block.timestamp);
        revert SwapPreview(output);
    }

    function _sellMeme(address token, uint256 amountIn, uint256 minOut, uint256 deadline)
        private
        returns (uint256 spent, uint256 out)
    {
        if (minOut == 0) revert MissingMinimumOutput();
        IPikaPrizeToken t = IPikaPrizeToken(token);
        if (!t.tradingStarted()) revert NotGraduated();
        address router = t.tradingRouter();
        IERC20(token).forceApprove(router, amountIn);
        (spent, out) = IPikaSwapRouter(router)
            .swap(IPikaSwapRouter.SwapParams(token, true, amountIn, minOut, address(this), deadline, false));
        IERC20(token).forceApprove(router, 0);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Who may win
    // ---------------------------------------------------------------------------------------------------------

    /// @dev Keeper operations are reimbursed; anyone else may run settlements and payouts for free once the
    ///      keeper's window has passed.
    function _isKeeper(address account) internal view returns (bool) {
        return IPikaAppRegistry(registry).keepers(account);
    }

    /// @dev Until `KEEPER_WINDOW` after `since` (when the round or draw became due) only a keeper may go on: the
    ///      holding check reads balances as they are in the settling transaction, and a keeper's transaction is not
    ///      one a participant can wrap its own trades around.
    function _requireTurn(uint256 since) internal view {
        if (block.timestamp < since + KEEPER_WINDOW && !_isKeeper(msg.sender)) revert NotKeeper();
    }

    /// @dev Whether `account` still holds the `bought` launch tokens its counted buys delivered.
    function _holds(address token, address account, uint256 bought) internal view returns (bool) {
        return bought == 0 || IPikaAppToken(token).balanceOf(account) >= bought;
    }

    function _requireKeeperCaller() internal view {
        if (msg.sender != address(this) && !_isKeeper(msg.sender)) revert NotKeeper();
    }

    /// @notice Resolve and cache the launch creator from OpenFour Core's record, through the hub. Anyone may call it;
    ///         settlements and conversions do it themselves. An unknown record leaves the creator at zero.
    function resolveCreator(address token) external {
        _requireRegistered(token);
        _resolveCreator(token);
    }

    function _resolveCreator(address token) internal {
        if (creatorResolved[token]) return;
        // The answer is cached for good, so a caller must not be able to make the lookup fail by sending too little
        // gas.
        _requireGas(CREATOR_LOOKUP_GAS);
        creatorResolved[token] = true;
        try IPikaPrizeHub(IPikaAppToken(token).factory()).coreRecord{ gas: CREATOR_LOOKUP_GAS }(token) returns (
            OpenFourTypes.RuntimeConfig memory r
        ) {
            if (r.exists && r.token == token) creatorOf[token] = r.creator;
        } catch { }
    }

    /// @dev Whether `account` may take part (reset a countdown, hold a ticket, be paid a prize or a share): not a
    ///      contract (an EIP-7702 delegated wallet counts as a wallet), not one of the launch's platform accounts, not
    ///      its creator fee wallet nor its creator.
    function _eligible(address token, address account) internal view returns (bool) {
        if (account == address(0) || _isContract(account)) return false;
        if (account == creatorOf[token]) return false;
        IPikaAppToken t = IPikaAppToken(token);
        return account != t.creatorFeeRecipient() && !t.isPlatformAccount(account);
    }

    function _isContract(address account) internal view returns (bool) {
        uint256 size = account.code.length;
        if (size == 0) return false;
        if (size != 23) return true;
        // EIP-7702 delegation designator: 0xef0100 ++ address.
        return bytes3(account.code) != 0xef0100;
    }

    // ---------------------------------------------------------------------------------------------------------
    // Paying
    // ---------------------------------------------------------------------------------------------------------

    /// @dev The gas fee a keeper operation takes from `available` (the launch's pool): `fee`, at most
    ///      `MAX_GAS_SHARE_BPS` of it; nothing without a gas recipient.
    function _gasFee(uint256 fee, uint256 available) internal view returns (uint256) {
        if (gasRecipient == address(0)) return 0;
        return Math.min(fee, available * MAX_GAS_SHARE_BPS / BPS);
    }

    function _reimburse(address token, address quote, uint8 op, uint256 amount) internal {
        if (amount == 0) return;
        address to = gasRecipient;
        _sendOrCredit(quote, to, amount);
        emit GasReimbursed(token, to, op, amount);
    }

    /// @dev The reward token this call pays in, zero for quote: only a keeper's call naming a rate, for a launch
    ///      whose reward token is still listed.
    function _rewardFor(address token, uint256 minRewardRate) internal view returns (address reward) {
        if (minRewardRate == 0 || !_isKeeper(msg.sender)) return address(0);
        reward = launches[token].rewardToken;
        if (reward != address(0) && !rewardTokenAllowed[reward]) reward = address(0);
    }

    /// @dev Pays `amounts[i]` of quote to `to[i]` as prizes of `kinds[i]`: in the launch's reward token when
    ///      `_rewardFor` says so and one swap of their total goes through at `minRewardRate` or better, each taking
    ///      its share of what the swap gave (the first paid also the rounding); in quote otherwise. A transfer that
    ///      fails is credited (`owed`).
    function _payPrizes(
        address token,
        address[] memory to,
        uint256[] memory amounts,
        uint8[] memory kinds,
        uint32 round,
        uint256 minRewardRate
    ) internal {
        uint256 total;
        for (uint256 i; i < to.length; ++i) {
            total += amounts[i];
        }
        if (total == 0) return;
        address asset = launches[token].quote;
        uint256 got = total;
        address reward = _rewardFor(token, minRewardRate);
        if (reward != address(0)) {
            (bool ok, uint256 out) = _swapToReward(asset, reward, total, minRewardRate);
            if (ok) (asset, got) = (reward, out);
        }
        // `got` of `asset` is shared like the quote amounts; in quote the shares are the amounts themselves.
        uint256 dust = got;
        for (uint256 i; i < to.length; ++i) {
            dust -= Math.mulDiv(got, amounts[i], total);
        }
        for (uint256 i; i < to.length; ++i) {
            if (amounts[i] == 0) continue;
            uint256 r = Math.mulDiv(got, amounts[i], total) + dust;
            dust = 0;
            _sendOrCredit(asset, to[i], r);
            emit PrizePaid(token, to[i], round, kinds[i], amounts[i], asset, r);
        }
    }

    /// @dev One PancakeSwap V2 swap of `amount` quote into `reward`, to this contract, for at least
    ///      `amount * minRewardRate / RATE_UNIT`, with capped gas. Returns whether it went through and what arrived
    ///      (at least that minimum, or the call reverts).
    ///      The router pulls exactly its input or reverts, so a swap that went through spent `amount` and one that
    ///      did not spent nothing; the quote balance is not read (a balance can move for other reasons). Any failure
    ///      leaves the quote here, its allowance reset.
    function _swapToReward(address quote, address reward, uint256 amount, uint256 minRewardRate)
        internal
        returns (bool ok, uint256 got)
    {
        uint256 minOut = Math.mulDiv(amount, minRewardRate, RATE_UNIT);
        (bool known, uint256 before) = _balanceOf(reward, address(this));
        if (minOut == 0 || !known) return (false, 0);
        IERC20(quote).forceApprove(address(v2Router), amount);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (quote, reward);
        _requireGas(REWARD_SWAP_GAS);
        try v2Router.swapExactTokensForTokensSupportingFeeOnTransferTokens{ gas: REWARD_SWAP_GAS }(
            amount, minOut, path, address(this), block.timestamp
        ) {
            ok = true;
        } catch { }
        IERC20(quote).forceApprove(address(v2Router), 0);
        if (ok) {
            // The router checked the same balance for `minOut`; a token that answers otherwise now is not one to
            // pay with. The revert undoes the swap, and the caller settles again without a rate (in quote).
            (bool known2, uint256 afterBal) = _balanceOf(reward, address(this));
            if (!known2 || afterBal < before + minOut) revert RewardShort();
            got = afterBal - before;
        }
    }

    /// @dev `asset.balanceOf(account)` with capped gas and at most one return word read.
    function _balanceOf(address asset, address account) internal view returns (bool ok, uint256 amount) {
        bytes memory data = abi.encodeCall(IERC20.balanceOf, (account));
        uint256 gasCap = TRANSFER_GAS;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            let success := staticcall(gasCap, asset, add(data, 32), mload(data), ptr, 32)
            ok := and(success, gt(returndatasize(), 31))
            amount := mload(ptr)
        }
        if (!ok) amount = 0;
    }

    /// @dev Transfers `amount` of `asset` to `to` with capped gas; on any failure credits it to `to` (`owed`).
    function _sendOrCredit(address asset, address to, uint256 amount) internal {
        if (amount == 0) return;
        if (!_trySend(asset, to, amount)) {
            owed[asset][to] += amount;
            totalOwed[asset] += amount;
            emit PaymentCredited(asset, to, amount);
        }
    }

    /// @dev Refuses to start a capped call without the gas it is promised, so a caller cannot make a payment fail
    ///      (and fall back or be credited) by sending too little gas.
    function _requireGas(uint256 cap) internal view {
        if (gasleft() < cap * 64 / 63 + 20_000) revert InsufficientGas();
    }

    function _trySend(address asset, address to, uint256 amount) internal returns (bool ok) {
        if (asset.code.length == 0) return false;
        _requireGas(TRANSFER_GAS);
        bytes memory data = abi.encodeCall(IERC20.transfer, (to, amount));
        uint256 gasCap = TRANSFER_GAS;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            let success := call(gasCap, asset, 0, add(data, 32), mload(data), ptr, 32)
            let size := returndatasize()
            ok := and(success, or(iszero(size), and(gt(size, 31), eq(mload(ptr), 1))))
        }
    }

    /// @notice Take what failed to reach you, to `to`.
    function claim(address asset, address to) external nonReentrant returns (uint256 amount) {
        amount = owed[asset][msg.sender];
        if (amount == 0 || to == address(0)) revert NothingToDo();
        owed[asset][msg.sender] = 0;
        totalOwed[asset] -= amount;
        IERC20(asset).safeTransfer(to, amount);
        emit Claimed(asset, msg.sender, to, amount);
    }

    /// @notice The launch's quote asset and reward token (zero for none).
    function launchAssets(address token) external view returns (address quote, address rewardToken) {
        Launch memory l = launches[token];
        return (l.quote, l.rewardToken);
    }
}
