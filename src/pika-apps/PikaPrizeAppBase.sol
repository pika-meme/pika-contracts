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

/// @notice PancakeSwap V2, for paying prizes in a creator-chosen reward token.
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
///         platform takes back from the pool for its keeper operations, and paying prizes (in a reward token the creator
///         chose, or in quote) so that no recipient can ever block a settlement.
/// @dev Fees arrive through the launch's fee slot like every contract template (`onProjectFee`): a sell's share in
///      quote joins the pool at once; a buy's share is meme and waits (`pendingMeme`) until a keeper sells it on the
///      launch's own pool (`convert`, through the launch router, like the sinks' dispatches). Only quote is ever a
///      prize. Nobody can take the pool: there is no owner withdrawal and the creator has no entry at all; the
///      registry's owner (the platform timelock) only sets the keeper gas fees, which every operation caps at
///      `MAX_GAS_SHARE_BPS` of the pool (`_gasFee`), the gas recipient and, for LUCKYX, the VRF settings. Payments that
///      fail (a blacklisting or reverting recipient or token) are credited to the recipient (`owed`, `claim`) instead of
///      blocking anything. Entries that move funds hold the reentrancy lock; while it is held, trades reported by the
///      hook are ignored (the template's own conversion swaps, a reward token calling back).
abstract contract PikaPrizeAppBase is PikaAppBase, IPikaTradeApp {
    using SafeERC20 for IERC20;

    uint256 internal constant BPS = 10_000;
    /// @notice The most one keeper operation takes from a launch's pool for gas: 10%.
    uint256 public constant MAX_GAS_SHARE_BPS = 1000;
    /// @notice A reward-token payout must get at least the pool's spot price less this (10%), or it is paid in quote.
    uint256 public constant REWARD_SLIPPAGE_BPS = 1000;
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
    /// @dev Room for later shared fields.
    uint256[40] private __prizeGap;

    error NotKeeper();
    error NotOwner();
    error NotDue();
    error NothingToDo();
    error MissingMinimumOutput();
    error SwapPreview(uint256 output);
    error InsufficientGas();

    event QuoteFeesSet(address indexed quote, uint96 op, uint96 transfer, uint96 vrf, uint96 minPrize);
    event GasRecipientSet(address indexed recipient);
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

    // ---------------------------------------------------------------------------------------------------------
    // Fees and the trade feed
    // ---------------------------------------------------------------------------------------------------------

    function tradeFeed() external pure returns (bool) {
        return true;
    }

    /// @inheritdoc IPikaTradeApp
    /// @dev Only the launch's own hook. Ignored while this template is in one of its own entries (its conversion swap
    ///      on the pool, a reward token calling back during a payout).
    function onTrade(address token, address trader, bool buy, uint256 quoteValue) external {
        if (!registered[token] || msg.sender != IPikaPrizeToken(token).hook()) revert Unauthorized();
        if (_reentrancyGuardEntered()) return;
        _onTrade(token, trader, buy, quoteValue);
    }

    function _onTrade(address token, address trader, bool buy, uint256 quoteValue) internal virtual;

    /// @dev Sell fees are quote and join the pool; buy fees are meme and wait for `convert`.
    function _book(address token, address asset, uint256 amount) internal override {
        if (asset == token) pendingMeme[token] += amount;
        else pool[token] += amount;
    }

    /// @dev Registration common to both templates: the quote and the reward token, which must be a contract with a
    ///      PancakeSwap V2 pair against the quote holding reserves.
    function _registerLaunch(address token, address rewardToken) internal {
        address quote = _quote(token);
        if (rewardToken != address(0)) {
            if (rewardToken.code.length == 0 || rewardToken == quote || rewardToken == token) revert InvalidParams();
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

    /// @dev Keeper operations are reimbursed; anyone else may run settlements and payouts for free.
    function _isKeeper(address account) internal view returns (bool) {
        return IPikaAppRegistry(registry).keepers(account);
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

    /// @dev Pays `amount` of quote as a prize: swapped into the launch's reward token straight to `to` when it has one,
    ///      at no less than the V2 pair's spot price less `REWARD_SLIPPAGE_BPS`; in quote when it has none or the swap
    ///      fails for any reason. A quote transfer that fails is credited (`owed`).
    function _payPrize(address token, address to, uint256 amount, uint32 round, uint8 kind) internal {
        if (amount == 0) return;
        Launch memory l = launches[token];
        if (l.rewardToken != address(0)) {
            (bool ok, uint256 got, uint256 unspent) = _swapToReward(l.quote, l.rewardToken, amount, to);
            if (ok) {
                // The router spends exactly its input; should it ever take less, the rest goes out in quote.
                _sendOrCredit(l.quote, to, unspent);
                emit PrizePaid(token, to, round, kind, amount - unspent, l.rewardToken, got);
                return;
            }
        }
        _sendOrCredit(l.quote, to, amount);
        emit PrizePaid(token, to, round, kind, amount, l.quote, amount);
    }

    /// @dev One PancakeSwap V2 swap of `amount` quote into `reward`, to `to`, guarded by the pair's spot price less
    ///      `REWARD_SLIPPAGE_BPS`, with capped gas. Returns whether it went through, what `to` received (as its
    ///      balance reads; zero if the token cannot tell) and the quote the router did not spend (zero for Pancake's).
    ///      Any failure leaves the quote here, its allowance reset.
    function _swapToReward(address quote, address reward, uint256 amount, address to)
        internal
        returns (bool ok, uint256 got, uint256 unspent)
    {
        uint256 minOut = _spotOut(quote, reward, amount) * (BPS - REWARD_SLIPPAGE_BPS) / BPS;
        if (minOut == 0) return (false, 0, 0);
        (bool known, uint256 before) = _balanceOf(reward, to);
        uint256 quoteBefore = IERC20(quote).balanceOf(address(this));
        IERC20(quote).forceApprove(address(v2Router), amount);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (quote, reward);
        _requireGas(REWARD_SWAP_GAS);
        try v2Router.swapExactTokensForTokensSupportingFeeOnTransferTokens{ gas: REWARD_SWAP_GAS }(
            amount, minOut, path, to, block.timestamp
        ) {
            ok = true;
            uint256 spent = quoteBefore - IERC20(quote).balanceOf(address(this));
            unspent = spent < amount ? amount - spent : 0;
        } catch { }
        IERC20(quote).forceApprove(address(v2Router), 0);
        if (ok && known) {
            (bool known2, uint256 afterBal) = _balanceOf(reward, to);
            if (known2 && afterBal > before) got = afterBal - before;
        }
    }

    /// @dev `amount` of `tokenIn` at the V2 pair's spot price, in `tokenOut`; zero without a pair or reserves.
    function _spotOut(address tokenIn, address tokenOut, uint256 amount) internal view returns (uint256) {
        address pair = v2Factory.getPair(tokenIn, tokenOut);
        if (pair == address(0)) return 0;
        (uint112 r0, uint112 r1,) = IPikaV2Pair(pair).getReserves();
        (uint256 rIn, uint256 rOut) = IPikaV2Pair(pair).token0() == tokenIn ? (r0, r1) : (r1, r0);
        if (rIn == 0 || rOut == 0) return 0;
        return Math.mulDiv(amount, rOut, rIn);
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
