// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { PikaPrizeAppBase } from "./PikaPrizeAppBase.sol";

/// @notice Chainlink VRF v2.5 request, as the coordinator takes it (`VRFV2PlusClient.RandomWordsRequest`).
library PikaVRFV2PlusClient {
    /// @dev `bytes4(keccak256("VRF ExtraArgsV1"))`.
    bytes4 internal constant EXTRA_ARGS_V1_TAG = 0x92fd1338;

    struct ExtraArgsV1 {
        bool nativePayment;
    }

    struct RandomWordsRequest {
        bytes32 keyHash;
        uint256 subId;
        uint16 requestConfirmations;
        uint32 callbackGasLimit;
        uint32 numWords;
        bytes extraArgs;
    }

    function argsToBytes(ExtraArgsV1 memory extraArgs) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(EXTRA_ARGS_V1_TAG, extraArgs);
    }
}

/// @notice The VRF v2.5 coordinator entry the template calls.
interface IPikaVRFCoordinatorV2Plus {
    function requestRandomWords(PikaVRFV2PlusClient.RandomWordsRequest calldata req)
        external
        returns (uint256 requestId);
}

/// @notice LUCKYX (需求 3.11.3): after graduation every valid buy (at least the launch's minimum, in quote) is one
///         ticket; a period draws once it has N tickets, or once its maximum duration has passed (the time fallback),
///         one big prize and up to five equal small prizes out of the pool's payout share, with Chainlink VRF.
/// @dev One proxy serves every launch that binds it; everything is keyed by the launch token. Parameters are fixed at
///      creation (`LuckyxParams`). Periods:
///      - A period starts with the first valid buy once the pool holds at least the launch's start threshold; every
///        valid buy of an eligible account (`_eligible`) takes the next ticket, up to N. A buy after N tickets, or
///        after the maximum duration, does not count until the draw is over; except that on the time fallback, when
///        the prize would be below the platform's minimum for the quote (`QuoteFees.minPrize`, about 10 USDT), the
///        period runs on: tickets carry over, the clock restarts, and that buy counts (as does `requestDraw`, which then
///        only restarts the clock: `DrawSkipped`).
///      - `requestDraw` (anyone; the keeper normally) asks the coordinator for one random word; the pool pays the VRF
///        fee and, for a keeper, its gas (at most 10% together). Should the coordinator not answer within
///        `VRF_RETRY_DELAY`, a keeper may ask again, at the platform's cost.
///      - `rawFulfillRandomWords` draws the winners in the coordinator's own transaction, the one that makes the word
///        known (fix review F-1, 2026-11-30): whether a ticket's holder still holds what its tickets' buys delivered is
///        read before anyone can know which wallet the word picks, so funding the drawn wallet afterwards wins
///        nothing (short of front-running the coordinator's fulfilment, which anyone may submit with the oracle's
///        proof). Sales are not tracked (version 3): the
///        balance is the one rule, whether the tokens left through an aggregator, another pool or a transfer, and
///        selling only what an account held besides this period's buys costs nothing. Each prize goes to the ticket
///        at a pseudo-random index derived from the word; a ticket whose holder already won in the period, is not
///        eligible or no longer holds what its tickets' buys delivered is drawn again, up to `DRAW_ATTEMPTS` times,
///        then the tickets are scanned from a random point. A draw examines each ticket at most once and stops at
///        `DRAW_BUDGET`, or when the callback's gas runs low (`DRAW_RESERVE_GAS`), so the callback always finishes
///        whatever the tickets are (audit 2026-11-30, H-3): a prize is left out when no eligible holder is left, or
///        when the budget ran out first, which takes about twenty tickets whose holders cannot win (version 4: the
///        budget keeps the callback small, because Chainlink holds back the request's maximum fee, its callback gas
///        at the lane's highest gas price, in the subscription). With the 500,000 callback gas the budget binds
///        before the gas guard and the outcome depends on the word and the state only; with less, whoever submits
///        the coordinator's fulfilment could warm storage first and let the guard bind later.
///      - `payout` (a keeper for the first `KEEPER_WINDOW` after the word arrived, anyone after that) pays the drawn
///        winners: the prize is the pool, less the keeper's gas (`op` plus `transfer` per winner, at most 10%), times
///        the launch's payout share; the big prize takes its share of it, the small prizes split the rest equally.
///        Prizes left out stay in the pool, like the payout share's complement. Winners need not hold any more.
///      - A draw that got no answer within `DRAW_TIMEOUT` of its request can be abandoned by anyone (`abandonDraw`):
///        the period ends without prizes and the pool waits for the next one. A drawn period cannot be abandoned:
///        its winners are fixed and anyone may pay them.
contract PikaLuckyxApp is PikaPrizeAppBase {
    bytes32 public constant KEY = "luckyx";
    uint16 public constant VERSION = 4;
    /// @notice Random draws per prize before the fallback scan.
    uint256 public constant DRAW_ATTEMPTS = 24;
    /// @notice The work one draw may spend examining tickets, all prizes together: a ticket of an account that won
    ///         already costs `REPEAT_COST` (one storage read), any other `CHECK_COST` (eligibility and balance are
    ///         read from the launch token: about 16,000 gas from cold storage). So a draw examines at most 20
    ///         tickets that need the full check, well inside the 500,000 callback gas the VRF settings give (audit
    ///         2026-11-30, fix review F-2: measure from cold storage). Version 3 allowed 116 with 2,500,000 gas, which
    ///         made Chainlink hold back about 0.84 BNB per request on BSC's 200 gwei lane.
    uint256 public constant DRAW_BUDGET = 60;
    uint256 internal constant REPEAT_COST = 1;
    uint256 internal constant CHECK_COST = 3;
    /// @notice The least callback gas the VRF settings may give.
    uint32 public constant MIN_CALLBACK_GAS = 500_000;
    /// @dev The draw stops examining tickets once less gas than this is left, so the callback always has what it
    ///      needs to store the result (one more examination and the final stores): it never runs out.
    uint256 internal constant DRAW_RESERVE_GAS = 100_000;
    /// @notice A draw without an answer this long after its request can be abandoned by anyone.
    uint256 public constant DRAW_TIMEOUT = 24 hours;
    /// @notice A keeper may ask the coordinator again after this long without an answer.
    uint256 public constant VRF_RETRY_DELAY = 1 hours;
    uint256 public constant MAX_SMALL_PRIZES = 5;

    uint8 internal constant IDLE = 0;
    uint8 internal constant ACTIVE = 1;
    uint8 internal constant DRAWING = 2;
    uint8 internal constant DRAWN = 3;
    uint8 internal constant KIND_BIG = 5;
    uint8 internal constant KIND_SMALL = 6;
    uint8 internal constant OP_REQUEST = 3;
    uint8 internal constant OP_PAYOUT = 4;

    /// @notice A launch's LUCKYX parameters, `abi.encode(LuckyxParams)`. Amounts in the launch's quote asset.
    struct LuckyxParams {
        uint16 tickets;
        uint32 maxDuration;
        uint128 minBuy;
        uint128 startThreshold;
        uint16 payoutBps;
        uint8 smallPrizes;
        uint16 bigBps;
        address rewardToken;
    }

    struct Config {
        uint16 tickets;
        uint32 maxDuration;
        uint16 payoutBps;
        uint8 smallPrizes;
        uint16 bigBps;
        uint128 minBuy;
        uint128 startThreshold;
    }

    /// @dev The launch's current (or last) period; `id` counts periods from 1. `drawnAt` is when the random word of
    ///      its draw arrived.
    struct Period {
        uint32 id;
        uint8 status;
        uint64 start;
        uint16 tickets;
        uint64 requestedAt;
        uint64 drawnAt;
    }

    /// @dev Per launch and account, reused across periods: its tickets in `period` and the launch tokens its
    ///      tickets' buys delivered in `period` (what it must still hold when the word arrives to win).
    ///      `unusedSoldPeriod` was the last period it sold in (versions 1 and 2); kept for the storage layout.
    struct Holder {
        uint32 period;
        uint16 tickets;
        uint32 unusedSoldPeriod;
        uint128 bought;
    }

    /// @notice Chainlink VRF v2.5 settings (the registry's owner): the subscription is the platform's and this
    ///         template is its consumer.
    struct VrfConfig {
        address coordinator;
        uint16 requestConfirmations;
        uint32 callbackGasLimit;
        bool nativePayment;
        bytes32 keyHash;
        uint256 subId;
    }

    VrfConfig public vrf;
    mapping(address token => Config) private configs;
    mapping(address token => Period) private periods;
    mapping(address token => mapping(uint256 index => address)) private tickets;
    mapping(address token => mapping(address account => Holder)) private holders;
    /// @notice The launch's pending (or last) VRF request and the word it returned.
    mapping(address token => uint256) public requestOf;
    mapping(address token => uint256) public wordOf;
    mapping(uint256 requestId => address token) public requestToken;
    /// @dev The tickets the launch's last draw picked, the big prize first: the count in bits 0–7, ticket `i`'s index
    ///      in bits `8 + 16 i` (at most 6 prizes, at most 1,000 tickets).
    mapping(address token => uint256) private picks;

    error NotCoordinator();
    error VrfNotConfigured();
    error WrongStatus();

    event VrfConfigSet(
        address indexed coordinator,
        bytes32 keyHash,
        uint256 subId,
        uint16 requestConfirmations,
        uint32 callbackGasLimit,
        bool nativePayment
    );
    event PeriodStarted(address indexed token, uint32 indexed period, uint256 pool);
    event TicketRecorded(
        address indexed token, uint32 indexed period, address indexed buyer, uint256 ticket, uint256 amount
    );
    /// @notice The time fallback found the prize below the minimum: the period goes on from now with its tickets.
    event DrawSkipped(address indexed token, uint32 indexed period, uint256 prize, uint256 minPrize);
    event DrawRequested(
        address indexed token, uint32 indexed period, uint256 requestId, uint256 tickets, bool byTime, uint256 gas
    );
    event RandomnessFulfilled(address indexed token, uint32 indexed period, uint256 requestId, uint256 word);
    /// @notice The period's draw got no answer within `DRAW_TIMEOUT` and was abandoned (`status` 2); no prizes.
    event DrawAbandoned(address indexed token, uint32 indexed period, uint8 status);
    /// @notice The draw: `winners[i]` (ticket `ticketIndexes[i]`) won `amounts[i]` of quote, the big prize first.
    event Drawn(
        address indexed token,
        uint32 indexed period,
        address[] winners,
        uint256[] ticketIndexes,
        uint256[] amounts,
        uint256 unawarded,
        uint256 gas,
        uint256 poolAfter
    );

    constructor(address registry_, address v2Router_) PikaPrizeAppBase(registry_, v2Router_) { }

    function templateKey() external pure returns (bytes32) {
        return KEY;
    }

    function version() external pure virtual returns (uint16) {
        return VERSION;
    }

    /// @notice The coordinator, key hash and subscription the draws use. The registry's owner only.
    function setVrfConfig(VrfConfig calldata v) external {
        _requireOwner();
        if (v.coordinator.code.length == 0 || v.callbackGasLimit < MIN_CALLBACK_GAS) revert InvalidParams();
        vrf = v;
        emit VrfConfigSet(
            v.coordinator, v.keyHash, v.subId, v.requestConfirmations, v.callbackGasLimit, v.nativePayment
        );
    }

    // ---------------------------------------------------------------------------------------------------------
    // Registration
    // ---------------------------------------------------------------------------------------------------------

    /// @dev Ranges of 需求 3.11.3 (定稿 2026-11-28, N 2026-11-29).
    function _register(address token, bytes calldata params) internal override {
        if (params.length != 8 * 32) revert InvalidParams();
        LuckyxParams memory p = abi.decode(params, (LuckyxParams));
        if (
            p.tickets < 50 || p.tickets > 1000 || p.maxDuration < 1 hours || p.maxDuration > 72 hours || p.minBuy == 0
                || p.payoutBps < 3000 || p.payoutBps > BPS || p.smallPrizes > MAX_SMALL_PRIZES || p.bigBps < 5000
                || p.bigBps > BPS || (p.smallPrizes == 0) != (p.bigBps == BPS)
        ) revert InvalidParams();
        _registerLaunch(token, p.rewardToken);
        configs[token] =
            Config(p.tickets, p.maxDuration, p.payoutBps, p.smallPrizes, p.bigBps, p.minBuy, p.startThreshold);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Trades
    // ---------------------------------------------------------------------------------------------------------

    function _onTrade(address token, address trader, bool buy, uint256 quoteValue, uint256 memeAmount)
        internal
        override
    {
        // A sale is not recorded: whoever sells, however (an aggregator, another pool, a transfer first), holds less
        // than its tickets' buys delivered when the word arrives, and that is what the draw checks.
        if (!buy) return;
        Period memory p = periods[token];
        Config memory c = configs[token];
        if (quoteValue < c.minBuy) return;
        if (p.status == IDLE) {
            if (!_eligible(token, trader)) return;
            uint256 pl = pool[token];
            if (pl < c.startThreshold) return;
            p = Period(p.id + 1, ACTIVE, uint64(block.timestamp), 0, 0, 0);
            emit PeriodStarted(token, p.id, pl);
        } else {
            if (p.status != ACTIVE || p.tickets >= c.tickets) return;
            if (block.timestamp >= p.start + c.maxDuration) {
                // Due by time: the buy counts only if the draw would be skipped anyway, which restarts the clock.
                (bool below, uint256 prize, uint256 minPrize) = _belowMinPrize(token, c);
                if (!below) return;
                if (!_eligible(token, trader)) return;
                p.start = uint64(block.timestamp);
                emit DrawSkipped(token, p.id, prize, minPrize);
            } else if (!_eligible(token, trader)) {
                return;
            }
        }
        uint256 index = p.tickets++;
        periods[token] = p;
        tickets[token][index] = trader;
        Holder memory h = holders[token][trader];
        if (h.period != p.id) (h.period, h.tickets, h.bought) = (p.id, 0, 0);
        ++h.tickets;
        // A launch's whole supply fits many times over.
        // forge-lint: disable-next-line(unsafe-typecast)
        h.bought += uint128(memeAmount);
        holders[token][trader] = h;
        emit TicketRecorded(token, p.id, trader, index, quoteValue);
    }

    /// @dev Whether the time fallback would skip the draw: the prize (pool times the payout share) is below the
    ///      platform's minimum for the quote. No minimum set never skips.
    function _belowMinPrize(address token, Config memory c)
        private
        view
        returns (bool below, uint256 prize, uint256 minPrize)
    {
        minPrize = quoteFees[launches[token].quote].minPrize;
        prize = pool[token] * c.payoutBps / BPS;
        below = minPrize != 0 && prize < minPrize;
    }

    // ---------------------------------------------------------------------------------------------------------
    // Draws
    // ---------------------------------------------------------------------------------------------------------

    /// @notice Ask for the period's random word once it has N tickets or its maximum duration has passed. On the time
    ///         fallback with a prize below the minimum it only restarts the period's clock. Anyone may call it.
    function requestDraw(address token) external nonReentrant returns (uint256 requestId) {
        _requireRegistered(token);
        Period memory p = periods[token];
        if (p.status != ACTIVE) revert WrongStatus();
        Config memory c = configs[token];
        bool byTime = p.tickets < c.tickets;
        if (byTime && block.timestamp < p.start + c.maxDuration) revert NotDue();
        _resolveCreator(token);
        if (byTime) {
            (bool below, uint256 prize, uint256 minPrize) = _belowMinPrize(token, c);
            if (below) {
                periods[token].start = uint64(block.timestamp);
                emit DrawSkipped(token, p.id, prize, minPrize);
                return 0;
            }
        }
        address quote = launches[token].quote;
        QuoteFees memory f = quoteFees[quote];
        uint256 pl = pool[token];
        uint256 gas = _gasFee(uint256(f.vrf) + (_isKeeper(msg.sender) ? f.op : 0), pl);
        pool[token] = pl - gas;
        requestId = _request(token);
        p.status = DRAWING;
        p.requestedAt = uint64(block.timestamp);
        periods[token] = p;
        emit DrawRequested(token, p.id, requestId, p.tickets, byTime, gas);
        _reimburse(token, quote, OP_REQUEST, gas);
    }

    /// @notice Ask again when the coordinator has not answered for `VRF_RETRY_DELAY`; the earlier request's answer is
    ///         ignored from then on. Keeper-only, at the platform's cost.
    function retryDraw(address token) external nonReentrant returns (uint256 requestId) {
        _requireKeeperCaller();
        Period memory p = periods[token];
        if (p.status != DRAWING || block.timestamp < p.requestedAt + VRF_RETRY_DELAY) revert WrongStatus();
        delete requestToken[requestOf[token]];
        requestId = _request(token);
        periods[token].requestedAt = uint64(block.timestamp);
        emit DrawRequested(token, p.id, requestId, p.tickets, p.tickets < configs[token].tickets, 0);
    }

    function _request(address token) private returns (uint256 requestId) {
        VrfConfig memory v = vrf;
        // A proxy upgraded from version 1 or 2 keeps its old, small callback gas until `setVrfConfig` runs again.
        if (v.coordinator == address(0) || v.callbackGasLimit < MIN_CALLBACK_GAS) revert VrfNotConfigured();
        requestId = IPikaVRFCoordinatorV2Plus(v.coordinator)
            .requestRandomWords(
                PikaVRFV2PlusClient.RandomWordsRequest({
                keyHash: v.keyHash,
                subId: v.subId,
                requestConfirmations: v.requestConfirmations,
                callbackGasLimit: v.callbackGasLimit,
                numWords: 1,
                extraArgs: PikaVRFV2PlusClient.argsToBytes(PikaVRFV2PlusClient.ExtraArgsV1(v.nativePayment))
            })
            );
        requestToken[requestId] = token;
        requestOf[token] = requestId;
    }

    /// @notice The coordinator's answer (VRF v2.5 consumer entry): stores the word and draws the winners from it, in
    ///         the transaction that makes the word known; `payout` pays them. An answer to an unknown or superseded
    ///         request is ignored.
    function rawFulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) external {
        if (msg.sender != vrf.coordinator) revert NotCoordinator();
        address token = requestToken[requestId];
        if (token == address(0) || randomWords.length == 0) return;
        delete requestToken[requestId];
        Period memory p = periods[token];
        if (p.status != DRAWING || requestOf[token] != requestId) return;
        uint256 word = randomWords[0];
        wordOf[token] = word;
        picks[token] = _draw(token, p, configs[token], word);
        p.status = DRAWN;
        p.drawnAt = uint64(block.timestamp);
        periods[token] = p;
        emit RandomnessFulfilled(token, p.id, requestId, word);
    }

    /// @notice Pay the winners the draw picked; the period ends. A keeper for the first `KEEPER_WINDOW` after the
    ///         word arrived (reimbursed from the pool), anyone after that.
    /// @param minRewardRate For a keeper paying in the launch's reward token: the least reward-token units it accepts
    ///        per `RATE_UNIT` units of quote. Zero, or any other caller, pays in quote.
    function payout(address token, uint256 minRewardRate) external nonReentrant {
        _requireRegistered(token);
        Period memory p = periods[token];
        if (p.status != DRAWN) revert WrongStatus();
        _requireTurn(p.drawnAt);
        Config memory c = configs[token];
        (address[] memory winners, uint256[] memory indexes) = drawnOf(token);
        (uint256[] memory amounts, uint256 gas, uint256 unawarded, uint256 left) = _prizes(token, c, winners.length);
        periods[token] = Period(p.id, IDLE, p.start, 0, p.requestedAt, p.drawnAt);
        emit Drawn(token, p.id, winners, indexes, amounts, unawarded, gas, left);
        _reimburse(token, launches[token].quote, OP_PAYOUT, gas);
        uint8[] memory kinds = new uint8[](winners.length);
        for (uint256 i; i < kinds.length; ++i) {
            kinds[i] = i == 0 ? KIND_BIG : KIND_SMALL;
        }
        _payPrizes(token, winners, amounts, kinds, p.id, minRewardRate);
    }

    /// @notice End a period whose draw got no answer within `DRAW_TIMEOUT` of its request: no prizes, the tickets
    ///         lapse, the pool stays for the next period. Anyone may call it. A late answer to the abandoned request
    ///         is ignored. A drawn period is not abandoned: its winners are fixed and anyone may pay them.
    function abandonDraw(address token) external nonReentrant {
        Period memory p = periods[token];
        if (p.status != DRAWING || block.timestamp < p.requestedAt + DRAW_TIMEOUT) revert WrongStatus();
        delete requestToken[requestOf[token]];
        periods[token] = Period(p.id, IDLE, p.start, 0, p.requestedAt, p.drawnAt);
        emit DrawAbandoned(token, p.id, p.status);
    }

    /// @dev The prizes for `k` winners: the keeper's gas first (none for anyone else), then the payout share of the
    ///      rest, the big prize first and equal small prizes. What nobody won stays in the pool.
    function _prizes(address token, Config memory c, uint256 k)
        private
        returns (uint256[] memory amounts, uint256 gas, uint256 unawarded, uint256 left)
    {
        uint256 pl = pool[token];
        if (_isKeeper(msg.sender)) {
            QuoteFees memory f = quoteFees[launches[token].quote];
            gas = _gasFee(uint256(f.op) + uint256(f.transfer) * k, pl);
        }
        uint256 prize = (pl - gas) * c.payoutBps / BPS;
        uint256 big = c.smallPrizes == 0 ? prize : prize * c.bigBps / BPS;
        uint256 small = c.smallPrizes == 0 ? 0 : (prize - big) / c.smallPrizes;
        amounts = new uint256[](k);
        left = pl - gas;
        unawarded = prize;
        for (uint256 i; i < k; ++i) {
            amounts[i] = i == 0 ? big : small;
            left -= amounts[i];
            unawarded -= amounts[i];
        }
        pool[token] = left;
    }

    /// @dev The period's winning tickets in prize order (the big prize first), packed as `picks` keeps them.
    ///      Deterministic in the word: prize `i`, attempt `a` takes the ticket at `keccak256(word, i, a) % tickets`;
    ///      after `DRAW_ATTEMPTS` the tickets are scanned once round from `keccak256(word, tickets) % tickets`. Every
    ///      ticket is examined at most once (a bit per ticket) and each examination is charged to `DRAW_BUDGET`: the
    ///      work is bounded by the budget and the ticket count, never by how many holders are ineligible. Runs in
    ///      the VRF callback, whose gas the request fixes (see the contract notes on the gas guard).
    function _draw(address token, Period memory p, Config memory c, uint256 word)
        private
        view
        returns (uint256 packed)
    {
        uint256 prizes = 1 + uint256(c.smallPrizes);
        Draw memory d = Draw(
            token,
            p.id,
            word,
            p.tickets,
            new address[](prizes),
            new uint256[](prizes),
            0,
            new uint256[]((uint256(p.tickets) + 255) / 256),
            DRAW_BUDGET,
            p.tickets == 0 ? 0 : uint256(keccak256(abi.encode(word, p.tickets))) % p.tickets,
            0
        );
        for (uint256 i; i < prizes; ++i) {
            // No winner means every ticket was examined or the budget ran out: nothing left for later prizes.
            if (!_pick(d, i)) break;
        }
        packed = d.k;
        for (uint256 i; i < d.k; ++i) {
            packed |= d.indexes[i] << (8 + 16 * i);
        }
    }

    /// @notice The winners the launch's draw picked and their ticket indexes, the big prize first, while it waits
    ///         for `payout` (empty otherwise).
    function drawnOf(address token) public view returns (address[] memory winners, uint256[] memory indexes) {
        uint256 packed = periods[token].status == DRAWN ? picks[token] : 0;
        uint256 k = packed & 0xff;
        winners = new address[](k);
        indexes = new uint256[](k);
        for (uint256 i; i < k; ++i) {
            indexes[i] = (packed >> (8 + 16 * i)) & 0xffff;
            winners[i] = tickets[token][indexes[i]];
        }
    }

    /// @dev A draw in progress: the winners so far, the tickets already examined (one bit each) and the tickets it
    ///      may still examine.
    struct Draw {
        address token;
        uint32 period;
        uint256 word;
        uint256 n;
        address[] winners;
        uint256[] indexes;
        uint256 k;
        uint256[] seen;
        uint256 budget;
        /// @dev Where the fallback scan starts, and how many tickets it has passed (all prizes share one scan).
        uint256 scanFrom;
        uint256 scanned;
    }

    /// @dev Prize `i`: up to `DRAW_ATTEMPTS` random tickets, then the scan, which goes on from where an earlier
    ///      prize's scan stopped (what it passed has been examined), while the budget lasts. Returns whether a
    ///      winner was found (and records it).
    function _pick(Draw memory d, uint256 i) private view returns (bool) {
        if (d.n == 0) return false;
        for (uint256 a; a < DRAW_ATTEMPTS && d.budget != 0; ++a) {
            if (_examine(d, uint256(keccak256(abi.encode(d.word, i, a))) % d.n)) return true;
        }
        while (d.scanned < d.n && d.budget != 0) {
            if (_examine(d, (d.scanFrom + d.scanned++) % d.n)) return true;
        }
        return false;
    }

    /// @dev Examines the ticket at `idx` unless it was examined before or the budget is spent: its holder wins when
    ///      it has not won in this draw, is eligible and still holds what its tickets' buys delivered. A ticket of a
    ///      winner costs little (`REPEAT_COST`); the rest read the launch token (`CHECK_COST`). Running low on gas
    ///      ends the draw like a spent budget.
    function _examine(Draw memory d, uint256 idx) private view returns (bool) {
        // forge-lint: disable-next-line(incorrect-shift)
        uint256 bit = 1 << (idx & 255);
        if (d.budget == 0 || d.seen[idx >> 8] & bit != 0) return false;
        if (gasleft() < DRAW_RESERVE_GAS) {
            d.budget = 0;
            return false;
        }
        d.seen[idx >> 8] |= bit;
        address cand = tickets[d.token][idx];
        bool won;
        for (uint256 j; j < d.k && !won; ++j) {
            won = d.winners[j] == cand;
        }
        uint256 cost = won ? REPEAT_COST : CHECK_COST;
        d.budget = d.budget > cost ? d.budget - cost : 0;
        if (won || !_eligible(d.token, cand) || !_holds(d.token, cand, holders[d.token][cand].bought)) return false;
        d.winners[d.k] = cand;
        d.indexes[d.k++] = idx;
        return true;
    }

    // ---------------------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------------------

    struct State {
        uint32 period;
        /// @dev 0 idle (waiting for the start threshold and a valid buy), 1 active, 2 waiting for VRF, 3 drawn.
        uint8 status;
        uint64 start;
        /// @dev When the time fallback makes the period due.
        uint64 endsAt;
        uint16 tickets;
        uint16 ticketTarget;
        uint256 pool;
        uint256 pendingMeme;
        /// @dev The prize a draw now would share out (before the keeper's gas), its big and each small prize.
        uint256 prize;
        uint256 bigPrize;
        uint256 smallPrize;
        /// @dev True when the time fallback would skip the draw for a prize below the minimum.
        bool belowMinPrize;
        uint256 requestId;
        uint256 startThreshold;
        uint256 minBuy;
    }

    function config(address token) external view returns (Config memory c, address quote, address rewardToken) {
        c = configs[token];
        Launch memory l = launches[token];
        return (c, l.quote, l.rewardToken);
    }

    function state(address token) external view returns (State memory s) {
        Period memory p = periods[token];
        Config memory c = configs[token];
        s.period = p.id;
        s.status = p.status;
        s.start = p.start;
        s.endsAt = p.status == IDLE ? 0 : p.start + c.maxDuration;
        s.tickets = p.tickets;
        s.ticketTarget = c.tickets;
        s.pool = pool[token];
        s.pendingMeme = pendingMeme[token];
        (s.belowMinPrize, s.prize,) = _belowMinPrize(token, c);
        s.bigPrize = c.smallPrizes == 0 ? s.prize : s.prize * c.bigBps / BPS;
        s.smallPrize = c.smallPrizes == 0 ? 0 : (s.prize - s.bigPrize) / c.smallPrizes;
        s.requestId = requestOf[token];
        s.startThreshold = c.startThreshold;
        s.minBuy = c.minBuy;
    }

    /// @notice An account's tickets in the current period, the launch tokens their buys delivered (what it must
    ///         hold when the random word arrives to win) and whether it holds them now.
    function holderOf(address token, address account)
        external
        view
        returns (uint256 count, uint256 bought, bool holds)
    {
        uint32 id = periods[token].id;
        Holder memory h = holders[token][account];
        if (h.period == id && id != 0) (count, bought) = (h.tickets, h.bought);
        holds = _holds(token, account, bought);
    }

    function ticketAt(address token, uint256 index) external view returns (address) {
        return tickets[token][index];
    }
}
