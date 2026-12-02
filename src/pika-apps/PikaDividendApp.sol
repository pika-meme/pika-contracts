// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { SafeCast } from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { ICLPoolManager } from "infinity-core/src/pool-cl/interfaces/ICLPoolManager.sol";
import { PoolKey } from "infinity-core/src/types/PoolKey.sol";
import { PikaAppBase } from "./PikaAppBase.sol";
import {
    IPikaHolderBook,
    IPikaAppToken,
    IPikaAppFactory,
    IPikaAppRegistry,
    IPikaSwapRouter
} from "./interfaces/IPikaApps.sol";
import { IPikaLaunchToken } from "../pika-market/interfaces/IPikaMarket.sol";

/// @notice "持有者分红": the dividend sink. Project fees are shared among the launch's plain holders by balance and
///         time held, in the launch token (buy fees) and its quote asset (sell fees); holders claim themselves, anyone
///         may claim for them. A launch may set a minimum holding ("分红资格最低持仓"): a holder below it has no shares.
/// @dev The launch token reports every balance change (`setShares`: both parties and their balances) and nothing
///      else; every rule about who earns is here, where it can be upgraded (user decision 2026-11-03). A holder's
///      shares are its balance, except: the launch's platform accounts (the zero and burn addresses, the vault, the
///      launch's components and app slots, which the token names in `isPlatformAccount`) hold none; holders below
///      the launch's minimum holding hold none until their balance reaches it again; and the accounts the registry's
///      owner (the timelock) lists per launch (`setExcluded`, for third-party pools and other contracts whose balance
///      belongs to their users, following Flap's `excludeAddress`) hold none. The token no longer probes contracts
///      for pool-like interfaces. Excluding an account settles what it earned: a plain wallet is paid it at once; a
///      contract keeps it on its books to claim itself (a contract wallet can, a pool cannot), and the owner may
///      return a contract's unclaimed earnings to the other holders only after `RECLAIM_DELAY` (version 13: nothing
///      is confiscated at listing time, audit 2026-11-07 R-4); a list entry cannot be a platform account, and the
///      owner may remove it again, which rereads the account's balance. Token transfers require their share update to
///      succeed. `refresh` rereads a holder's balance and applies the same rules, so a record can always be made to
///      agree with them.
///
///      Fees are released per second (staking-rewards style), not shared at the moment they are booked. Fees reach
///      this sink in batches (`PikaToken.pushFees`, which anyone may run), so sharing each batch at once would let
///      whoever holds at that moment take fees earned while others held: buy, push, claim, sell (audit 2026-10-29b
///      L-1). Instead each booking adds its amount to what is still unreleased in that asset and restarts the release
///      over `RELEASE_WINDOW` from now; what is released is spread over the shares held at that time, as a running
///      "reward per share" (scaled by 2^128). A holder earns for exactly the seconds it holds, so a buy just before
///      a push earns only the seconds' worth it stays. A booking smaller than what is still unreleased joins the
///      release in progress instead of restarting the window (version 12). While nobody holds shares the release
///      waits: the window moves on by the time nobody held; once that has lasted `STRANDED_DELAY`, anyone may send
///      what is unreleased to the launch's creator fee wallet (`redirectStranded`, version 15: a minimum holding no
///      account ever reaches must not lock fees here for good, audit 2026-11-08b M-1). Rounding stays unreleased and
///      goes out later. A holder's owed amount is settled whenever its shares change and when it claims. Releasing
///      is constant work and runs inside transfers.
///
///      分红代币 (version 16, ui-design R28-20 / R28-21, user decision 2026-12-02): a launch registered with the
///      two-word parameters pays its dividends in one asset, chosen at creation: its quote asset (报价币) or the launch
///      token (本币). Fees arriving in the other asset are not booked; they wait in `unconverted` until a keeper swaps
///      them on the launch's own pool through its router (`convert`, with a minimum output, like the burn sink's
///      buyback), and what the swap gives is booked like any fee and released over the window. Should no conversion
///      happen for `CONVERT_FALLBACK_DELAY` while something waits (the keeper down, the pool too thin, the template
///      paused), anyone may book the waiting amount in its own asset (`bookUnconverted`), so the holders still get
///      it, rarely in the other asset; the event is the existing `UnclaimedReclaimed` with this contract as the
///      account, and a conversion reports the sinks' existing `Dispatched`, so the indexer's event list does not
///      change. Launches registered with the one-word parameters (every launch before this version) keep paying
///      both assets, and nothing here lets a launch switch. Claims, the views and the events keep their shapes.
contract PikaDividendApp is PikaAppBase, IPikaHolderBook {
    using SafeERC20 for IERC20;

    bytes32 public constant KEY = "dividend";
    uint16 public constant VERSION = 16;
    /// @notice The highest minimum holding a launch may set, as a share of its supply: 10%. The spread of ordinary
    ///         holdings puts a threshold near the supply out of everyone's reach, and fees sent to a book nobody can
    ///         join are stuck (audit 2026-10-31 M-3). Applies to launches created after this version; earlier
    ///         bindings keep theirs.
    uint256 public constant MAX_MIN_HOLDING_BPS = 1000;
    /// @notice Claim at most this many holders per `claimFor` call.
    uint256 public constant MAX_CLAIM_HOLDERS = 100;
    /// @notice A booking's fees, with what is still unreleased in that asset, are released evenly over this window.
    ///         It is longer than the keeper's push interval, so a known push cannot be sniped by a short hold.
    uint256 public constant RELEASE_WINDOW = 1 days;
    /// @notice How long an excluded contract keeps its unclaimed earnings before the owner may return them to the
    ///         other holders (`reclaimUnclaimed`): long enough for a listed contract wallet to claim them itself.
    uint256 public constant RECLAIM_DELAY = 180 days;
    /// @notice How long a launch must have had no shares at all before its unreleased fees may be redirected to its
    ///         creator fee wallet (`redirectStranded`): fees nobody can ever earn must not stay here for good
    ///         (audit 2026-11-08b, M-1). Long enough that a launch whose holders all leave and come back within a
    ///         month keeps its pile.
    uint256 public constant STRANDED_DELAY = 30 days;
    /// @notice How long fees may wait for a conversion before anyone may book them in their own asset.
    uint256 public constant CONVERT_FALLBACK_DELAY = 7 days;
    /// @notice A conversion moves at least one unit of its input asset divided by this (the sinks' floor).
    uint256 public constant MIN_CONVERT_DIVISOR = 100;
    /// @notice The assets a launch pays dividends in (`payoutOf`): both (every launch before version 16), its quote
    ///         asset only, or the launch token only.
    uint8 public constant PAYOUT_BOTH = 0;
    uint8 public constant PAYOUT_QUOTE = 1;
    uint8 public constant PAYOUT_TOKEN = 2;
    uint256 private constant SCALE = 2 ** 128;
    address private constant BURN = 0x000000000000000000000000000000000000dEaD;

    /// @dev Per launch and asset: the reward per share released so far, what is booked and not yet released, the
    ///      last release and when the current window ends. Keep the packed layout for existing proxies; bookings
    ///      check the combined unreleased amount before narrowing instead of silently truncating extreme inputs.
    struct Book {
        uint256 perShare;
        uint128 unreleased;
        uint64 updatedAt;
        uint64 endsAt;
    }

    /// @dev Per launch, asset and holder: the reward per share it was settled at and what it is owed since. Both stay
    ///      full words: the reward per share grows without a useful bound when few shares exist.
    struct Account {
        uint256 paidPerShare;
        uint256 owed;
    }

    /// @dev Per launch, fixed at registration: the quote asset and the minimum holding in whole tokens, in one slot
    ///      every share update reads. A nonzero quote also proves registration.
    struct Launch {
        address quote;
        uint96 minHoldingTokens;
    }

    mapping(address token => uint256) public totalShares;
    /// @notice The shares the token last reported for a holder: its balance, or zero below the launch's minimum.
    mapping(address token => mapping(address holder => uint256)) public shares;
    mapping(address token => mapping(address asset => Book)) public books;
    mapping(address token => mapping(address asset => mapping(address holder => Account))) public accounts;
    /// @dev Before version 11: the minimum holding in the token's smallest unit and the lazily cached quote. Kept in
    ///      place for proxies upgraded from version 10; their launches move to `launches` on first use.
    mapping(address token => uint256) private legacyMinHolding;
    mapping(address token => address quote) private legacyQuote;
    /// @notice The owner-managed exclusion list, per launch: accounts that hold no shares besides the launch's
    ///         platform accounts (`isExcluded` covers both). Appended in template version 9.
    mapping(address token => mapping(address account => bool)) public excluded;
    /// @dev Appended in template version 11.
    mapping(address token => Launch) private launches;
    /// @notice When the owner listed an account, per launch; zero when it is not listed. Appended in version 13.
    mapping(address token => mapping(address account => uint64)) public excludedAt;
    /// @notice Since when the launch has had no shares at all: its registration, or the moment its last holder's
    ///         shares went to zero; zero while someone holds shares. Appended in version 15. A launch registered
    ///         before that version reads zero until `redirectStranded` starts its clock.
    mapping(address token => uint64) public sharesZeroSince;
    /// @notice The assets the launch pays dividends in: `PAYOUT_BOTH`, `PAYOUT_QUOTE` or `PAYOUT_TOKEN`, fixed at
    ///         registration. Appended in version 16.
    mapping(address token => uint8) public payoutOf;
    /// @notice Fees received in the asset the launch does not pay in, waiting for a conversion (version 16).
    mapping(address token => mapping(address asset => uint256)) public unconverted;
    /// @notice Since when `unconverted` has waited without a conversion: the first amount after the last conversion,
    ///         or the last conversion that left something; zero while nothing waits (version 16).
    mapping(address token => mapping(address asset => uint64)) public unconvertedSince;

    error TooManyHolders();
    error NotKeeper();
    error BelowThreshold();
    error MissingMinimumOutput();
    error SwapPreview(uint256 output, uint160 sqrtPriceAfterX96);

    /// @dev `amount` is in the launch token, `quoteAmount` in its quote asset.
    event DividendClaimed(address indexed token, address indexed holder, uint256 amount, uint256 quoteAmount);
    /// @notice The owner added `account` to (or removed it from) the launch's exclusion list. On an exclusion of a
    ///         contract, `amount` of the launch token and `quoteAmount` of quote are what it had earned and keeps on its
    ///         books to claim; both are zero for a wallet, which is paid its earnings instead (`DividendClaimed`).
    event AccountExcluded(
        address indexed token, address indexed account, bool excluded, uint256 amount, uint256 quoteAmount
    );

    /// @notice The owner returned an excluded contract's unclaimed earnings to the launch's unreleased fees, after
    ///         `RECLAIM_DELAY`.
    event UnclaimedReclaimed(address indexed token, address indexed account, uint256 amount, uint256 quoteAmount);
    /// @notice The launch's unreleased fees went to its creator fee wallet `to` after `STRANDED_DELAY` without any
    ///         shares (`amount` in the launch token, `quoteAmount` in its quote asset).
    event StrandedFeesRedirected(address indexed token, address indexed to, uint256 amount, uint256 quoteAmount);
    /// @notice A conversion of waiting fees on the launch's pool (version 16; the sinks' event, so the indexer knows
    ///         it): `amountIn` of the launch token (`sellMeme`) or of its quote asset, for `amountOut` of the other.
    event Dispatched(address indexed token, bool sellMeme, uint256 amountIn, uint256 amountOut);

    constructor(address registry_) PikaAppBase(registry_) { }

    function templateKey() external pure returns (bytes32) {
        return KEY;
    }

    function version() external pure virtual returns (uint16) {
        return VERSION;
    }

    /// @dev Parameters: `abi.encode(uint256 minHolding)` in whole tokens, 0 to `MAX_MIN_HOLDING_BPS` of the launch
    ///      supply; 0 means no minimum; dividends in both assets. Or, from version 16,
    ///      `abi.encode(uint256 minHolding, uint8 payout)`: dividends only in the quote asset (`payout` 0, 报价币) or
    ///      only in the launch token (1, 本币). The creator chooses the minimum, so an empty binding is refused. The token is not initialized when it binds (its `totalSupply()` is still zero), so the supply
    ///      is read from its factory, which fixes every launch's supply to `defaultSupply` in the same call.
    ///      The token set its quote before it registers, so both are stored here at once.
    function _register(address token, bytes calldata params) internal override {
        uint256 count;
        if (params.length == 32) {
            count = abi.decode(params, (uint256));
        } else if (params.length == 64) {
            uint8 payout;
            (count, payout) = abi.decode(params, (uint256, uint8));
            if (payout > 1) revert InvalidParams();
            payoutOf[token] = payout == 0 ? PAYOUT_QUOTE : PAYOUT_TOKEN;
        } else {
            revert InvalidParams();
        }
        uint256 supply = IPikaAppFactory(IPikaAppToken(token).factory()).defaultSupply();
        _wholeTokens(count, 0, supply * MAX_MIN_HOLDING_BPS / 10_000 / UNIT);
        address quote = _quote(token);
        if (quote == address(0)) revert InvalidParams();
        launches[token] = Launch(quote, SafeCast.toUint96(count));
        // Nobody holds shares yet: the stranded clock runs from here until the first holder.
        sharesZeroSince[token] = uint64(block.timestamp);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------------------

    /// @notice What a holder can claim right now, released up to this second: launch token and quote asset.
    function pending(address token, address holder) external view returns (uint256 amount, uint256 quoteAmount) {
        uint256 s = shares[token][holder];
        uint256 supply = totalShares[token];
        amount = _due(token, token, holder, s, supply);
        quoteAmount = _due(token, _quote(token), holder, s, supply);
    }

    /// @notice What is booked in `asset` and not yet released as of this second, and the release per second from
    ///         now on (zero while nobody holds shares: the release waits).
    function unreleased(address token, address asset) external view returns (uint256 amount, uint256 perSecond) {
        Book storage b = books[token][asset];
        uint256 supply = totalShares[token];
        (, amount) = _released(b, supply);
        if (amount == 0 || supply == 0 || block.timestamp >= b.endsAt) return (amount, 0);
        perSecond = amount / (b.endsAt - block.timestamp);
    }

    /// @notice The smallest balance, in the token's smallest unit, that earns dividends; zero means every plain holder.
    function minHolding(address token) public view returns (uint256) {
        Launch memory l = launches[token];
        return l.quote != address(0) ? uint256(l.minHoldingTokens) * UNIT : legacyMinHolding[token];
    }

    /// @notice Whether `account` holds no shares of `token` by rule: a platform account of the launch (excluded by
    ///         default) or an entry of the owner's list.
    function isExcluded(address token, address account) external view returns (bool) {
        return excluded[token][account] || _platform(token, account);
    }

    /// @notice The shares `holder` should have right now by the rules: its balance, or zero when excluded or below
    ///         the launch's minimum holding. `shares` is what the book recorded; `refresh` makes them agree.
    function expectedShares(address token, address holder) external view returns (uint256) {
        return _reported(token, holder);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Booking and release
    // ---------------------------------------------------------------------------------------------------------

    /// @dev Releases what is due up to now, then adds `amount` to the unreleased rest. A booking at least as large as
    ///      that rest restarts the window (so a push cannot be sniped by a short hold); a smaller one joins the
    ///      release in progress and goes out over its remaining time, so dust bookings cannot keep stretching the
    ///      whole pile (audit 2026-11-07, U-3).
    ///      A fee in the asset the launch does not pay in waits for a conversion instead (constant work as well).
    function _book(address token, address asset, uint256 amount) internal override {
        uint8 payout = payoutOf[token];
        if (payout == PAYOUT_QUOTE ? asset == token : payout == PAYOUT_TOKEN && asset != token) {
            unconverted[token][asset] += amount;
            if (unconvertedSince[token][asset] == 0) unconvertedSince[token][asset] = uint64(block.timestamp);
            return;
        }
        _bookDividend(token, asset, amount);
    }

    /// @dev `_book` for an amount the holders earn in `asset`.
    function _bookDividend(address token, address asset, uint256 amount) private {
        Book storage b = books[token][asset];
        _release(b, totalShares[token]);
        uint256 rest = b.unreleased;
        // A rejected booking reverts the token's whole push, including its payment and cleared fee snapshot.
        b.unreleased = SafeCast.toUint128(rest + amount);
        b.updatedAt = uint64(block.timestamp);
        if (amount >= rest || b.endsAt <= block.timestamp) b.endsAt = uint64(block.timestamp + RELEASE_WINDOW);
    }

    /// @dev Moves what is due since the last release into the reward per share of `supply`. Runs before any share
    ///      change, with the supply before it.
    function _release(Book storage b, uint256 supply) private {
        if (b.unreleased == 0 || b.updatedAt == block.timestamp) return;
        if (supply == 0) {
            // Nobody earns: the window waits for the time nobody held.
            // forge-lint: disable-next-line(unsafe-typecast)
            b.endsAt = uint64(b.endsAt + block.timestamp - b.updatedAt);
        } else {
            (uint256 perShare, uint256 rest) = _released(b, supply);
            b.perShare = perShare;
            // forge-lint: disable-next-line(unsafe-typecast)
            b.unreleased = uint128(rest);
        }
        b.updatedAt = uint64(block.timestamp);
    }

    /// @dev The reward per share and the unreleased rest after releasing what is due up to now over `supply`.
    ///      Holders are entitled to `delta * supply / SCALE`, a fraction in general; rounding it up for the rest keeps
    ///      the book solvent, and the dust goes out with a later release.
    function _released(Book storage b, uint256 supply) private view returns (uint256 perShare, uint256 rest) {
        perShare = b.perShare;
        rest = b.unreleased;
        uint256 last = b.updatedAt;
        if (rest == 0 || last == block.timestamp || supply == 0) return (perShare, rest);
        uint256 ends = b.endsAt;
        uint256 due = block.timestamp >= ends ? rest : rest * (block.timestamp - last) / (ends - last);
        uint256 delta = Math.mulDiv(due, SCALE, supply);
        perShare += delta;
        rest -= Math.mulDiv(delta, supply, SCALE, Math.Rounding.Ceil);
    }

    function _releaseBoth(address token, address quote) private {
        uint256 supply = totalShares[token];
        _release(books[token][token], supply);
        _release(books[token][quote], supply);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Shares
    // ---------------------------------------------------------------------------------------------------------

    /// @inheritdoc IPikaHolderBook
    function setShares(address from, uint256 fromBalance, address to, uint256 toBalance) external {
        address token = msg.sender;
        (address quote, uint256 min) = _launch(token);
        (uint256 fromShares, bool fromChanges) = _next(token, from, fromBalance, min);
        (uint256 toShares, bool toChanges) = _next(token, to, toBalance, min);
        if (!fromChanges && !toChanges) return;
        _releaseBoth(token, quote);
        // Release against the old supply and settle both holders before changing the total. Ordinary transfers
        // between eligible holders leave it unchanged and need no total-supply write.
        uint256 beforeTotal = totalShares[token];
        uint256 total = beforeTotal;
        if (fromChanges) total = total + fromShares - _settleHolder(token, quote, from, fromShares);
        if (toChanges) total = total + toShares - _settleHolder(token, quote, to, toShares);
        _writeTotal(token, beforeTotal, total);
    }

    /// @dev Records a launch's total shares when it changed and, when the change is to or from zero, when the launch
    ///      last stopped having any (`sharesZeroSince`): two writes only on those transitions, none on an ordinary
    ///      transfer between holders.
    function _writeTotal(address token, uint256 before, uint256 total) private {
        if (total == before) return;
        totalShares[token] = total;
        if (total == 0) sharesZeroSince[token] = uint64(block.timestamp);
        else if (before == 0) sharesZeroSince[token] = 0;
    }

    /// @dev One party's shares after a transfer and whether they differ from the recorded ones.
    function _next(address token, address account, uint256 balance, uint256 min)
        private
        view
        returns (uint256 next, bool changes)
    {
        uint256 old = shares[token][account];
        next = _effective(token, account, balance, min);
        changes = next != old;
    }

    /// @notice Reread a holder's balance from the launch token and record the shares the rules give it. Anyone may
    ///         call it; every transfer already does this for both parties.
    function refresh(address token, address holder) external {
        (address quote,) = _launch(token);
        uint256 s = _reported(token, holder);
        if (shares[token][holder] == s) return;
        _releaseBoth(token, quote);
        _set(token, quote, holder, s);
    }

    /// @dev The shares every rule gives `holder` for its balance right now.
    function _reported(address token, address holder) private view returns (uint256) {
        return _effective(token, holder, IPikaAppToken(token).balanceOf(holder), minHolding(token));
    }

    /// @dev The shares a balance is worth: nothing for an empty or too small balance; otherwise the balance, except
    ///      for this sink, the burn address, a listed account or one of the launch's platform accounts (one read of
    ///      the token, skipped when the cheaper checks already answer). Platform identity is dynamic: a holder may
    ///      become the hub's treasury. Existing shares therefore never bypass the identity checks.
    function _effective(address token, address account, uint256 balance, uint256 min) private view returns (uint256) {
        if (balance == 0 || balance < min) return 0;
        if (account == address(this) || account == BURN || excluded[token][account]) return 0;
        if (_platform(token, account)) return 0;
        return balance;
    }

    /// @dev Asks the token whether `account` is one of its platform accounts.
    function _platform(address token, address account) private view returns (bool) {
        return IPikaAppToken(token).isPlatformAccount(account);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Exclusion list
    // ---------------------------------------------------------------------------------------------------------

    /// @notice Add `account` to, or remove it from, the launch's exclusion list. Only the registry's owner (the
    ///         timelock). Platform accounts are excluded by rule and cannot be listed. Excluding zeroes the account's
    ///         shares and settles what it earned so far in both assets: an account without code (a wallet) is paid it
    ///         at once, like a claim (`DividendClaimed`), since the list only stops its future earnings; a contract
    ///         keeps it on its books, where it can `claim` like anyone (a contract wallet) or leave it (a pool, which
    ///         cannot claim, and which must not be paid: whatever reaches it is skimmed or lost to its users). Nothing is
    ///         taken from a listed account (audit 2026-11-07, R-4); what a contract never claims goes back to the other
    ///         holders through `reclaimUnclaimed` after `RECLAIM_DELAY`. Removing an entry rereads the account's
    ///         balance, so it earns again from now on.
    function setExcluded(address token, address account, bool excluded_) external nonReentrant {
        if (msg.sender != IPikaAppRegistry(registry).owner()) revert Unauthorized();
        (address quote,) = _launch(token);
        if (excluded[token][account] == excluded_ || _platform(token, account)) revert InvalidParams();
        excluded[token][account] = excluded_;
        excludedAt[token][account] = excluded_ ? uint64(block.timestamp) : 0;
        _releaseBoth(token, quote);
        uint256 amount;
        uint256 quoteAmount;
        if (excluded_) {
            _set(token, quote, account, 0);
            if (account.code.length == 0) {
                _claim(token, quote, account, account);
            } else {
                (amount, quoteAmount) = (accounts[token][token][account].owed, accounts[token][quote][account].owed);
            }
        } else {
            _set(token, quote, account, _reported(token, account));
        }
        emit AccountExcluded(token, account, excluded_, amount, quoteAmount);
    }

    /// @notice Return what an excluded contract earned and never claimed to the launch's unreleased fees, for the
    ///         other holders. Only the registry's owner, only for a listed account with code, and only once the account
    ///         has been listed for `RECLAIM_DELAY`: a listed contract wallet has that long to claim its earnings itself.
    ///         The returned amounts release over `RELEASE_WINDOW` like a booking, so the moment cannot be sniped.
    function reclaimUnclaimed(address token, address account)
        external
        nonReentrant
        returns (uint256 amount, uint256 quoteAmount)
    {
        if (msg.sender != IPikaAppRegistry(registry).owner()) revert Unauthorized();
        (address quote,) = _launch(token);
        uint64 since = excludedAt[token][account];
        if (!excluded[token][account] || account.code.length == 0 || since == 0) revert InvalidParams();
        if (block.timestamp < uint256(since) + RECLAIM_DELAY) revert InvalidParams();
        _releaseBoth(token, quote);
        // An excluded account holds no shares, so its owed amounts are final.
        Account storage m = accounts[token][token][account];
        Account storage q = accounts[token][quote][account];
        (amount, quoteAmount) = (m.owed, q.owed);
        m.owed = 0;
        q.owed = 0;
        if (amount != 0) _book(token, token, amount);
        if (quoteAmount != 0) _book(token, quote, quoteAmount);
        emit UnclaimedReclaimed(token, account, amount, quoteAmount);
    }

    /// @notice Pay a launch's unreleased fees, in both assets, to its creator fee wallet once the launch has had no
    ///         shares at all for `STRANDED_DELAY` (audit 2026-11-08b, M-1). While nobody holds shares the release
    ///         only waits, so a launch whose minimum holding no account ever reaches (or whose every holder is a
    ///         platform account or excluded) would otherwise keep every fee pushed to this sink for good. The
    ///         creator's wallet is what takes a project fee's remainder when no slot does, so the fees fall back to
    ///         it. What earlier holders already earned (`owed`) is theirs and is not touched. Anyone may call it: the
    ///         destination is fixed. For a launch registered before version 15 the first call only starts the clock.
    function redirectStranded(address token) external nonReentrant returns (uint256 amount, uint256 quoteAmount) {
        (address quote,) = _launch(token);
        if (totalShares[token] != 0) revert InvalidParams();
        uint64 since = sharesZeroSince[token];
        if (since == 0) {
            sharesZeroSince[token] = uint64(block.timestamp);
            return (0, 0);
        }
        if (block.timestamp < uint256(since) + STRANDED_DELAY) revert InvalidParams();
        // Without shares this only moves the windows on; the unreleased amounts are what is stranded.
        _releaseBoth(token, quote);
        amount = _takeUnreleased(books[token][token]);
        quoteAmount = _takeUnreleased(books[token][quote]);
        if (amount == 0 && quoteAmount == 0) return (0, 0);
        address to = IPikaAppToken(token).creatorFeeRecipient();
        emit StrandedFeesRedirected(token, to, amount, quoteAmount);
        _send(token, to, amount);
        _send(quote, to, quoteAmount);
    }

    /// @dev Clears a book's unreleased amount and returns it. The next booking restarts the window.
    function _takeUnreleased(Book storage b) private returns (uint256 amount) {
        amount = b.unreleased;
        if (amount == 0) return 0;
        b.unreleased = 0;
        b.updatedAt = uint64(block.timestamp);
    }

    // ---------------------------------------------------------------------------------------------------------
    // 分红代币: conversions (version 16)
    // ---------------------------------------------------------------------------------------------------------

    /// @notice Swap `amountIn` of the fees waiting for a conversion into the asset the launch pays in, on its own
    ///         pool through its router, for at least `minOut`, and book what the swap gives like a fee. Keeper-only
    ///         (the registry's list): only a keeper names an honest minimum. Part of what waits may go at a time (the
    ///         keeper keeps each swap's price impact small); the swap pays the outer fee like any trade, and this
    ///         template's share of that fee comes back with a later push. Stops while the template is paused.
    function convert(address token, uint256 amountIn, uint256 minOut, uint256 deadline)
        external
        nonReentrant
        returns (uint256 spent, uint256 out)
    {
        _requireActive();
        if (!IPikaAppRegistry(registry).keepers(msg.sender)) revert NotKeeper();
        (address quote,) = _launch(token);
        (bool sellMeme, address input) = _conversion(token, quote);
        uint256 waiting = unconverted[token][input];
        if (amountIn == 0 || amountIn > waiting) revert InvalidParams();
        if (amountIn < 10 ** IERC20Metadata(input).decimals() / MIN_CONVERT_DIVISOR) revert BelowThreshold();
        (spent, out) = _swap(token, sellMeme, amountIn, minOut, deadline);
        // A fee push inside the swap could only add to what waits; the router spends at most `amountIn`.
        uint256 left = unconverted[token][input] - spent;
        unconverted[token][input] = left;
        unconvertedSince[token][input] = left == 0 ? 0 : uint64(block.timestamp);
        _bookDividend(token, sellMeme ? quote : token, out);
    }

    /// @notice Book fees that have waited `CONVERT_FALLBACK_DELAY` without any conversion in their own asset, for the
    ///         holders: a conversion that never comes must not keep them from the holders for good. Anyone may call
    ///         it; nothing is swapped and nothing leaves this contract. Reports `UnclaimedReclaimed` with this
    ///         contract as the account (`amount` in the launch token, `quoteAmount` in its quote asset).
    function bookUnconverted(address token) external nonReentrant returns (uint256 amount, uint256 quoteAmount) {
        (address quote,) = _launch(token);
        amount = _takeOverdue(token, token);
        quoteAmount = _takeOverdue(token, quote);
        if (amount == 0 && quoteAmount == 0) return (0, 0);
        if (amount != 0) _bookDividend(token, token, amount);
        if (quoteAmount != 0) _bookDividend(token, quote, quoteAmount);
        emit UnclaimedReclaimed(token, address(this), amount, quoteAmount);
    }

    /// @notice When `bookUnconverted` may book what waits in `asset` for the launch; zero while nothing waits.
    function fallbackAt(address token, address asset) external view returns (uint256) {
        uint64 since = unconvertedSince[token][asset];
        return since == 0 ? 0 : uint256(since) + CONVERT_FALLBACK_DELAY;
    }

    /// @notice The launch pool's current price and the side meme sits on, for keepers computing a minimum output
    ///         (the sinks' `poolPrice`).
    function poolPrice(address token) external view returns (uint160 sqrtPriceX96, bool memeIs0) {
        _requireRegistered(token);
        return _price(IPikaLaunchToken(token));
    }

    /// @notice Simulates a conversion's swap, pool depth and fees included, without keeping any change (the sinks'
    ///         `previewSwap`, same shape). Call with eth_call; the nested self-call always reverts. `sellMeme` must be
    ///         the launch's conversion direction.
    function previewSwap(address token, bool sellMeme, uint256 amountIn)
        external
        nonReentrant
        returns (uint256 output, uint160 sqrtPriceAfterX96)
    {
        (address quote,) = _launch(token);
        (bool direction, address input) = _conversion(token, quote);
        if (sellMeme != direction || amountIn == 0 || amountIn > unconverted[token][input]) revert InvalidParams();
        try this.simulateSwap(token, sellMeme, amountIn) {
            revert InvalidParams();
        } catch (bytes memory reason) {
            if (reason.length == 68 && bytes4(reason) == SwapPreview.selector) {
                assembly ("memory-safe") {
                    output := mload(add(reason, 36))
                    sqrtPriceAfterX96 := mload(add(reason, 68))
                }
                return (output, sqrtPriceAfterX96);
            }
            assembly ("memory-safe") { revert(add(reason, 32), mload(reason)) }
        }
    }

    /// @dev Only `previewSwap` can reach this entry. Reverting rolls back approvals, transfers, pool state and fees.
    function simulateSwap(address token, bool sellMeme, uint256 amountIn) external {
        if (msg.sender != address(this)) revert Unauthorized();
        (, uint256 output) = _swap(token, sellMeme, amountIn, 1, block.timestamp);
        (uint160 price,) = _price(IPikaLaunchToken(token));
        revert SwapPreview(output, price);
    }

    /// @dev The conversion direction of a single-asset launch: sell the launch token when it pays in quote, buy it
    ///      with quote when it pays in the token. A launch paying both has nothing to convert.
    function _conversion(address token, address quote) private view returns (bool sellMeme, address input) {
        uint8 payout = payoutOf[token];
        if (payout == PAYOUT_BOTH) revert InvalidParams();
        sellMeme = payout == PAYOUT_QUOTE;
        input = sellMeme ? token : quote;
    }

    /// @dev Takes what has waited in `asset` past the fallback delay, or nothing.
    function _takeOverdue(address token, address asset) private returns (uint256 amount) {
        uint64 since = unconvertedSince[token][asset];
        if (since == 0 || block.timestamp < uint256(since) + CONVERT_FALLBACK_DELAY) return 0;
        amount = unconverted[token][asset];
        unconverted[token][asset] = 0;
        unconvertedSince[token][asset] = 0;
    }

    function _price(IPikaLaunchToken t) private view returns (uint160 sqrtPriceX96, bool memeIs0) {
        memeIs0 = t.memeIsCurrency0();
        PoolKey memory key = t.poolKey();
        (sqrtPriceX96,,,) = ICLPoolManager(address(key.poolManager)).getSlot0(key.toId());
    }

    /// @dev One swap on the launch's pool through its router, from and to this contract; the router fills it in full
    ///      or reverts (the sinks' `_swap`). Meme moving in and out of this contract reports to this book like any
    ///      transfer; this contract never holds shares.
    function _swap(address token, bool sellMeme, uint256 amountIn, uint256 minOut, uint256 deadline)
        private
        returns (uint256 spent, uint256 out)
    {
        if (minOut == 0) revert MissingMinimumOutput();
        IPikaLaunchToken t = IPikaLaunchToken(token);
        if (!t.tradingStarted()) revert NotGraduated();
        address router = t.tradingRouter();
        IERC20 input = IERC20(sellMeme ? token : t.quoteAsset());
        input.forceApprove(router, amountIn);
        (spent, out) = IPikaSwapRouter(router)
            .swap(IPikaSwapRouter.SwapParams(token, sellMeme, amountIn, minOut, address(this), deadline, false));
        input.forceApprove(router, 0);
        emit Dispatched(token, sellMeme, spent, out);
    }

    /// @dev Settles what the old shares earned in both assets, then records the new shares. Releases ran before.
    function _set(address token, address quote, address holder, uint256 newShares) private {
        uint256 old = _settleHolder(token, quote, holder, newShares);
        uint256 before = totalShares[token];
        _writeTotal(token, before, before + newShares - old);
    }

    function _settleHolder(address token, address quote, address holder, uint256 newShares)
        private
        returns (uint256 old)
    {
        old = shares[token][holder];
        _settle(token, token, holder, old);
        _settle(token, quote, holder, old);
        shares[token][holder] = newShares;
    }

    // ---------------------------------------------------------------------------------------------------------
    // Claims
    // ---------------------------------------------------------------------------------------------------------

    /// @notice Pay the caller what it is owed by the launch, in both assets, to `recipient`.
    /// @dev Never gated by the registry's pause: what a holder has earned is its own, and the guardian's emergency
    ///      stop (`setAppPaused`) only stops the entries that trade (the burn and liquidity sinks' dispatches). A
    ///      user decision of 2026-11-03.
    function claim(address token, address recipient)
        external
        nonReentrant
        returns (uint256 amount, uint256 quoteAmount)
    {
        if (recipient == address(0) || recipient == address(this)) {
            revert InvalidParams();
        }
        (address quote,) = _launch(token);
        _releaseBoth(token, quote);
        return _claim(token, quote, msg.sender, recipient);
    }

    /// @notice Pay up to `MAX_CLAIM_HOLDERS` holders what they are owed, each to itself. Anyone may call it and pays
    ///         the gas. Holders with code are skipped and claim through `claim`. Not gated by the pause either.
    function claimFor(address token, address[] calldata holders_) external nonReentrant {
        if (holders_.length > MAX_CLAIM_HOLDERS) revert TooManyHolders();
        (address quote,) = _launch(token);
        _releaseBoth(token, quote);
        // Contracts claim for themselves: a pool not yet on the exclusion list holds shares, and paying it would let
        // anyone skim its dividends (audit 2026-11-02, L-3).
        for (uint256 i; i < holders_.length; ++i) {
            if (holders_[i].code.length != 0) continue;
            _claim(token, quote, holders_[i], holders_[i]);
        }
    }

    /// @dev Releases ran before.
    function _claim(address token, address quote, address holder, address recipient)
        private
        returns (uint256 amount, uint256 quoteAmount)
    {
        // Preserve earnings accrued before this synchronization, then use the same eligibility rules as transfers.
        // A treasury rotation must pre-exclude the incoming wallet on every affected launch before acceptance;
        // a lazy refresh cannot reconstruct the time at which an old factory changed its treasury.
        uint256 s = _reported(token, holder);
        if (s != shares[token][holder]) _set(token, quote, holder, s);
        _settle(token, token, holder, s);
        _settle(token, quote, holder, s);
        amount = accounts[token][token][holder].owed;
        quoteAmount = accounts[token][quote][holder].owed;
        if (amount == 0 && quoteAmount == 0) return (0, 0);
        accounts[token][token][holder].owed = 0;
        accounts[token][quote][holder].owed = 0;
        emit DividendClaimed(token, holder, amount, quoteAmount);
        _send(token, recipient, amount);
        _send(quote, recipient, quoteAmount);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Settlement
    // ---------------------------------------------------------------------------------------------------------

    /// @dev Credits what `s` shares earned since the last settlement. Share updates do not need the total owed:
    ///      read it only to add an actual reward or pay a claim. Before the first release (including all curve
    ///      trades), the monotonic accumulator is zero and no account can have earned anything in this asset.
    function _settle(address token, address asset, address holder, uint256 s) private {
        uint256 perShare = books[token][asset].perShare;
        if (perShare == 0) return;
        Account storage a = accounts[token][asset][holder];
        uint256 paid = a.paidPerShare;
        if (perShare == paid) return;
        if (s != 0) {
            uint256 earned = Math.mulDiv(perShare - paid, s, SCALE);
            if (earned != 0) a.owed += earned;
        }
        a.paidPerShare = perShare;
    }

    /// @dev What the holder is owed in `asset` right now, counting what would be released up to this second.
    function _due(address token, address asset, address holder, uint256 s, uint256 supply)
        private
        view
        returns (uint256 owed)
    {
        Account storage a = accounts[token][asset][holder];
        (uint256 perShare,) = _released(books[token][asset], supply);
        owed = a.owed;
        uint256 paid = a.paidPerShare;
        if (s != 0 && perShare > paid) owed += Math.mulDiv(perShare - paid, s, SCALE);
    }

    /// @dev The launch's quote and minimum holding (in the token's smallest unit); reverts for an unregistered
    ///      token. A launch registered before version 11 is moved into `launches` here, once.
    function _launch(address token) private returns (address quote, uint256 min) {
        Launch storage l = launches[token];
        quote = l.quote;
        if (quote != address(0)) return (quote, uint256(l.minHoldingTokens) * UNIT);
        if (!registered[token]) revert UnknownLaunch();
        quote = legacyQuote[token];
        if (quote == address(0)) quote = _quote(token);
        min = legacyMinHolding[token];
        launches[token] = Launch(quote, SafeCast.toUint96(min / UNIT));
    }
}
