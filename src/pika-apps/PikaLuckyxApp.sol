// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { PikaPrizeAppBase } from "./PikaPrizeAppBase.sol";
import { PikaLuckyxDraw } from "./PikaLuckyxDraw.sol";

/// @notice Chainlink VRF v2.5 client types (`VRFV2PlusClient`): the extra arguments the wrapper takes, and the
///         coordinator's request struct (versions 1 to 4 asked the coordinator on a subscription).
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

/// @notice The Chainlink VRF v2.5 wrapper (direct funding) the template calls from version 5: each request is paid
///         in BNB with the request, at the request's gas price, with no subscription to keep funded.
interface IPikaVRFV2PlusWrapper {
    function calculateRequestPriceNative(uint32 callbackGasLimit, uint32 numWords) external view returns (uint256);
    function estimateRequestPriceNative(uint32 callbackGasLimit, uint32 numWords, uint256 requestGasPriceWei)
        external
        view
        returns (uint256);
    function requestRandomWordsInNative(
        uint32 callbackGasLimit,
        uint16 requestConfirmations,
        uint32 numWords,
        bytes calldata extraArgs
    ) external payable returns (uint256 requestId);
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
///      - `requestDraw` (anyone; the keeper normally) asks Chainlink VRF for one random word through the VRF v2.5
///        wrapper (direct funding, version 5): the caller sends the request's price in BNB with the call (the
///        wrapper's `calculateRequestPriceNative`, at the call's gas price; anything above is sent back), so there is
///        no subscription to keep funded. For a keeper the pool pays back the VRF fee and its gas in quote (at most 10%
///        together); anyone else pays its own request. Should the answer not come within `VRF_RETRY_DELAY`, a keeper
///        may ask again (`redraw`), at the platform's cost.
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
///        `DRAW_BUDGET`, or when the callback's gas runs low (`PikaLuckyxDraw.RESERVE_GAS`), so the callback always
///        finishes whatever the tickets are (audit 2026-11-30, H-3): a prize is left out when no eligible holder is
///        left, or when the budget ran out first, which takes 14 tickets whose holders cannot win (version 5; the
///        budget keeps the callback, examined tickets stored for a redraw included, within its 500,000 gas). With
///        the 500,000 callback gas the budget binds before the gas guard and the outcome depends on the word and the
///        state only; with less, whoever submits the coordinator's fulfilment could warm storage first and let the
///        guard bind later.
///      - `redraw` (a keeper, version 5): a draw that left prizes out while tickets it has not examined remain may go
///        on with a new random word, up to `MAX_REDRAWS` times a period. The winners so far stand; the new word's
///        callback draws the remaining prizes, the same way, from the tickets no earlier word of the period examined
///        (a ticket found short once stays out). The new word is unknown until its own callback, so funding a wallet
///        in between is the allowed play of holding, not a way to pick the winner. The pool pays the keeper back
///        the VRF fee and its gas for each redraw, like a request.
///      - `payout` (a keeper for the first `KEEPER_WINDOW` after the last word arrived, anyone after that) pays the
///        drawn winners: the prize is the pool, less the keeper's gas (`op` plus `transfer` per winner, at most 10%),
///        times the launch's payout share; the big prize takes its share of it, the small prizes split the rest
///        equally. Prizes left out stay in the pool, like the payout share's complement. Winners need not hold any
///        more. A redraw without an answer for `VRF_RETRY_DELAY` does not hold the period up: anyone may then pay the
///        winners drawn so far.
///      - A first draw that got no answer within `DRAW_TIMEOUT` of its request can be abandoned by anyone
///        (`abandonDraw`): the period ends without prizes and the pool waits for the next one. A drawn period, or one
///        waiting for a redraw, cannot be abandoned: its winners are fixed and anyone may pay them.
contract PikaLuckyxApp is PikaPrizeAppBase {
    bytes32 public constant KEY = "luckyx";
    uint16 public constant VERSION = 5;
    /// @notice Random draws per prize before the fallback scan, the work one word may spend examining tickets (14
    ///         full checks: `PikaLuckyxDraw`) and the new words a period's draw may ask for after its first.
    uint256 public constant DRAW_ATTEMPTS = PikaLuckyxDraw.ATTEMPTS;
    uint256 public constant DRAW_BUDGET = PikaLuckyxDraw.BUDGET;
    uint256 public constant MAX_REDRAWS = PikaLuckyxDraw.MAX_REDRAWS;
    /// @notice The least callback gas the VRF settings may give, and the most (the BSC coordinators' 2,500,000 less
    ///         the wrapper's overheads).
    uint32 internal constant MIN_CALLBACK_GAS = 500_000;
    uint32 internal constant MAX_CALLBACK_GAS = 2_400_000;
    /// @dev `PikaVRFV2PlusClient.argsToBytes(ExtraArgsV1(true))`: pay the wrapper in BNB.
    bytes internal constant NATIVE_PAYMENT =
        hex"92fd13380000000000000000000000000000000000000000000000000000000000000001";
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

    /// @notice Chainlink VRF v2.5 settings (the registry's owner). From version 5 `coordinator` is the VRF v2.5
    ///         wrapper (direct funding: each request paid in BNB with it) and the wrapper's own key hash and
    ///         subscription serve, so `keyHash` and `subId` are kept for the layout only; `nativePayment` must be true.
    ///         Versions 1 to 4 asked the coordinator itself on the platform's subscription.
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
    mapping(address token => mapping(address account => PikaLuckyxDraw.Holder)) private holders;
    /// @notice The launch's pending (or last) VRF request and the word it returned.
    mapping(address token => uint256) public requestOf;
    mapping(address token => uint256) public wordOf;
    mapping(uint256 requestId => address token) private requestToken;
    /// @dev The tickets the launch's last draw picked, the big prize first: the count in bits 0–7, ticket `i`'s index
    ///      in bits `8 + 16 i` (at most 6 prizes, at most 1,000 tickets).
    mapping(address token => uint256) private picks;
    /// @dev The draw of the launch's period across its words (version 5; `PikaLuckyxDraw.Progress`).
    mapping(address token => PikaLuckyxDraw.Progress) private progress;
    /// @dev The tickets a period's draw examined, one bit each (256 a slot), kept with `progress`.
    mapping(address token => mapping(uint32 period => mapping(uint256 slot => uint256))) private examinedBits;

    error NotCoordinator();
    error VrfNotConfigured();
    error WrongStatus();
    /// @notice The call sent less BNB than the VRF request costs at its gas price (`price`).
    error VrfFeeShort(uint256 price);
    error RefundFailed();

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

    /// @notice The VRF v2.5 wrapper, confirmations and callback gas the draws use. The registry's owner only.
    function setVrfConfig(VrfConfig calldata v) external {
        _requireOwner();
        if (
            v.coordinator.code.length == 0 || v.callbackGasLimit < MIN_CALLBACK_GAS
                || v.callbackGasLimit > MAX_CALLBACK_GAS || !v.nativePayment
        ) revert InvalidParams();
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
        PikaLuckyxDraw.Holder memory h = holders[token][trader];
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
    ///         fallback with a prize below the minimum it only restarts the period's clock. Anyone may call it, sending
    ///         at least the wrapper's price at the call's gas price in BNB (the rest comes back); the pool pays a
    ///         keeper back.
    function requestDraw(address token) external payable nonReentrant returns (uint256 requestId) {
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
                _refund(0);
                return 0;
            }
        }
        return _ask(token, p, _requestGas(token), byTime);
    }

    /// @notice Ask for another word, keeper-only, with BNB sent as for `requestDraw`:
    ///         - a retry, when the last request has had no answer for `VRF_RETRY_DELAY` (a first word or a redraw):
    ///           its answer is ignored from then on; at the platform's cost;
    ///         - a redraw, when the drawn word left prizes out (`canRedraw`): the new word draws them from the tickets
    ///           no earlier word of the period examined, at most `MAX_REDRAWS` times a period; the pool pays the
    ///           keeper back.
    function redraw(address token) external payable nonReentrant returns (uint256 requestId) {
        _requireKeeperCaller();
        Period memory p = periods[token];
        bool byTime = p.tickets < configs[token].tickets;
        if (p.status == DRAWING && block.timestamp >= p.requestedAt + VRF_RETRY_DELAY) {
            delete requestToken[requestOf[token]];
            return _ask(token, p, 0, byTime);
        }
        if (!_canRedraw(token, p)) revert WrongStatus();
        ++progress[token].redraws;
        return _ask(token, p, _requestGas(token), byTime);
    }

    /// @dev One request for the period (a first word, a retry or a redraw): the word asked for, the period waiting
    ///      for it, the pool's payback (`gas`, already taken from the pool) sent, the caller's spare BNB returned.
    function _ask(address token, Period memory p, uint256 gas, bool byTime) private returns (uint256 requestId) {
        uint256 price;
        (requestId, price) = _request(token);
        p.status = DRAWING;
        p.requestedAt = uint64(block.timestamp);
        periods[token] = p;
        emit DrawRequested(token, p.id, requestId, p.tickets, byTime, gas);
        _reimburse(token, launches[token].quote, OP_REQUEST, gas);
        _refund(price);
    }

    /// @dev What the pool pays back for a request: the VRF fee and the operation's gas to a keeper (at most
    ///      `MAX_GAS_SHARE_BPS`), nothing to anyone else (who pays its own request). Taken from the pool here.
    function _requestGas(address token) private returns (uint256 gas) {
        if (!_isKeeper(msg.sender)) return 0;
        QuoteFees memory f = quoteFees[launches[token].quote];
        uint256 pl = pool[token];
        gas = _gasFee(uint256(f.vrf) + f.op, pl);
        pool[token] = pl - gas;
    }

    /// @dev One random word from the wrapper, paid from the call's BNB at its gas price; returns what it cost.
    function _request(address token) private returns (uint256 requestId, uint256 price) {
        VrfConfig memory v = vrf;
        // A proxy upgraded from version 4 or earlier keeps its coordinator until `setVrfConfig` names the wrapper; the
        // coordinator prices nothing, so the request fails until then.
        if (v.coordinator == address(0) || v.callbackGasLimit < MIN_CALLBACK_GAS) revert VrfNotConfigured();
        IPikaVRFV2PlusWrapper w = IPikaVRFV2PlusWrapper(v.coordinator);
        price = w.calculateRequestPriceNative(v.callbackGasLimit, 1);
        if (msg.value < price) revert VrfFeeShort(price);
        requestId = w.requestRandomWordsInNative{ value: price }(
            v.callbackGasLimit, v.requestConfirmations, 1, NATIVE_PAYMENT
        );
        requestToken[requestId] = token;
        requestOf[token] = requestId;
    }

    /// @dev Sends the caller back the BNB it sent beyond `spent`.
    function _refund(uint256 spent) private {
        uint256 back = msg.value - spent;
        if (back == 0) return;
        (bool ok,) = payable(msg.sender).call{ value: back }("");
        if (!ok) revert RefundFailed();
    }

    /// @notice The VRF answer (VRF v2.5 consumer entry; from the wrapper since version 5): stores the word and draws
    ///         the winners from it, in the transaction that makes the word known; `payout` pays them. A redraw's word
    ///         draws the prizes still left out. An answer to an unknown or superseded request is ignored.
    function rawFulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) external {
        if (msg.sender != vrf.coordinator) revert NotCoordinator();
        address token = requestToken[requestId];
        if (token == address(0) || randomWords.length == 0) return;
        delete requestToken[requestId];
        Period memory p = periods[token];
        if (p.status != DRAWING || requestOf[token] != requestId) return;
        uint256 word = randomWords[0];
        wordOf[token] = word;
        picks[token] = PikaLuckyxDraw.draw(
            tickets[token],
            holders[token],
            examinedBits[token][p.id],
            progress[token],
            PikaLuckyxDraw.Args(
                token, creatorOf[token], p.id, p.tickets, 1 + uint256(configs[token].smallPrizes), word, picks[token]
            )
        );
        p.status = DRAWN;
        p.drawnAt = uint64(block.timestamp);
        periods[token] = p;
        emit RandomnessFulfilled(token, p.id, requestId, word);
    }

    /// @notice Pay the winners the draw picked; the period ends. A keeper for the first `KEEPER_WINDOW` after the
    ///         last word arrived (reimbursed from the pool), anyone after that. While a redraw waits for its word, only
    ///         once it has waited `VRF_RETRY_DELAY` (anyone): the winners drawn so far are paid and its answer, should
    ///         it come, is ignored.
    /// @param minRewardRate For a keeper paying in the launch's reward token: the least reward-token units it accepts
    ///        per `RATE_UNIT` units of quote. Zero, or any other caller, pays in quote.
    function payout(address token, uint256 minRewardRate) external nonReentrant {
        _requireRegistered(token);
        Period memory p = periods[token];
        if (p.status == DRAWN) {
            _requireTurn(p.drawnAt);
        } else if (!_redrawing(token, p) || block.timestamp < p.requestedAt + VRF_RETRY_DELAY) {
            revert WrongStatus();
        } else {
            delete requestToken[requestOf[token]];
        }
        Config memory c = configs[token];
        (address[] memory winners, uint256[] memory indexes) = _picked(token);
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

    /// @notice End a period whose first draw got no answer within `DRAW_TIMEOUT` of its request: no prizes, the
    ///         tickets lapse, the pool stays for the next period. Anyone may call it. A late answer to the abandoned
    ///         request is ignored. A drawn period is not abandoned, nor one waiting for a redraw: their winners are
    ///         fixed and anyone may pay them.
    function abandonDraw(address token) external nonReentrant {
        Period memory p = periods[token];
        if (p.status != DRAWING || _redrawing(token, p) || block.timestamp < p.requestedAt + DRAW_TIMEOUT) {
            revert WrongStatus();
        }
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

    /// @notice The winners the launch's draw picked and their ticket indexes, the big prize first, while it waits
    ///         for `payout` or a redraw (empty otherwise).
    function drawnOf(address token) public view returns (address[] memory winners, uint256[] memory indexes) {
        Period memory p = periods[token];
        if (p.status == DRAWN || _redrawing(token, p)) return _picked(token);
        return (new address[](0), new uint256[](0));
    }

    function _picked(address token) private view returns (address[] memory winners, uint256[] memory indexes) {
        return PikaLuckyxDraw.picked(tickets[token], picks[token]);
    }

    /// @dev Whether the period waits for a redraw's word (its first word is in, with its picks).
    function _redrawing(address token, Period memory p) private view returns (bool) {
        PikaLuckyxDraw.Progress memory g = progress[token];
        return p.status == DRAWING && g.period == p.id && g.redraws != 0;
    }

    /// @dev Whether a drawn period may ask for another word: prizes left out, tickets no word examined, redraws left.
    function _canRedraw(address token, Period memory p) private view returns (bool) {
        PikaLuckyxDraw.Progress memory g = progress[token];
        return p.status == DRAWN && g.period == p.id && g.redraws < MAX_REDRAWS && g.examined < p.tickets
            && picks[token] & 0xff < 1 + uint256(configs[token].smallPrizes);
    }

    /// @notice Whether a keeper may `redraw` the launch's period now: drawn, prizes left out, tickets no word of the
    ///         period examined, redraws left.
    function canRedraw(address token) external view returns (bool) {
        return _canRedraw(token, periods[token]);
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
        PikaLuckyxDraw.Holder memory h = holders[token][account];
        if (h.period == id && id != 0) (count, bought) = (h.tickets, h.bought);
        holds = _holds(token, account, bought);
    }
}
