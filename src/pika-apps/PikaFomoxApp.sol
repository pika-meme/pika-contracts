// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { PikaPrizeAppBase } from "./PikaPrizeAppBase.sol";

/// @notice FOMOX (需求 3.11.2): after graduation every valid buy (at least the launch's minimum, in quote) restarts a
///         countdown; when it runs out the last three buyers, by address, take the pool by rank, the round's
///         participants share a part by their valid buy amounts, and a seed stays for the next round.
/// @dev One proxy serves every launch that binds it; everything is keyed by the launch token. Parameters are fixed at
///      creation (`FomoxParams`). Rounds:
///      - A round starts with the first valid buy once the pool holds at least the launch's start threshold. Each
///        valid buy moves the deadline to now + the current countdown T (never to an earlier time than the deadline
///        already set: version 3), where T starts at `t0` and loses `shrinkStep`
///        for every full `shrinkInterval` the round has run, down to `minT`; every round starts again from `t0`. A buy
///        at or after the deadline does not count; the round waits for `settle`: a keeper's for the first
///        `KEEPER_WINDOW` after the deadline (it is reimbursed), anyone's after that. Between the deadline and the
///        settlement no buy counts.
///      - Ranks are by address: the last `RING` valid buys are kept, and a buyer counts only at its latest buy, so the
///        settlement walks back from the newest buy to the first three distinct eligible buyers. An address that sold
///        during the round (before the deadline) is disqualified (no rank, no participant share); so is any account
///        `_eligible` refuses at settlement or that no longer holds what its valid buys of the round delivered
///        (`boughtOf`, `_holds`), and the next buyers move up. Buys by such accounts (and sells by anyone)
///        still count for the countdown only when the buyer is eligible at the time of the buy: contracts, the
///        launch's platform accounts, its creator and fee wallet never move the countdown.
///      - At settlement the pool, less the keeper's gas (`op` plus `transfer` per winner, at most 10%), is split by
///        the launch's shares: places 1 to 3 are paid at once (in quote; in the launch's reward token when a keeper
///        settles and names a minimum rate, one swap for the three), the participants' share is set aside for
///        `distribute`, the seed share stays. Places nobody fills stay in the pool.
///      - `distribute` pays the set-aside share in batches, pro rata to each participant's valid buys in the round
///        (in quote, or in the reward token as above, one swap per batch); a keeper's for the first `KEEPER_WINDOW`
///        after the settlement, anyone's after that. A share not above the per-transfer gas fee, or of an account no
///        longer eligible or no longer holding what it bought in the round, goes back to the pool, as does the
///        rounding left after the last batch.
contract PikaFomoxApp is PikaPrizeAppBase {
    bytes32 public constant KEY = "fomox";
    uint16 public constant VERSION = 3;
    /// @notice Valid buys remembered per launch for the ranking (the newest `RING`).
    uint256 public constant RING = 32;
    /// @notice Most participants paid by one `distribute` call.
    uint256 public constant MAX_DISTRIBUTE = 100;

    uint8 internal constant KIND_FIRST = 1;
    uint8 internal constant KIND_SECOND = 2;
    uint8 internal constant KIND_THIRD = 3;
    uint8 internal constant KIND_PARTICIPANT = 4;
    uint8 internal constant OP_SETTLE = 1;
    uint8 internal constant OP_DISTRIBUTE = 2;

    /// @notice A launch's FOMOX parameters, `abi.encode(FomoxParams)`. Times in seconds; amounts in the launch's quote
    ///         asset (its own decimals); shares in basis points summing to 10,000.
    struct FomoxParams {
        uint32 t0;
        uint32 shrinkInterval;
        uint32 shrinkStep;
        uint32 minT;
        uint128 minBuy;
        uint128 startThreshold;
        uint16 firstBps;
        uint16 secondBps;
        uint16 thirdBps;
        uint16 participantsBps;
        uint16 seedBps;
        address rewardToken;
    }

    struct Config {
        uint32 t0;
        uint32 shrinkInterval;
        uint32 shrinkStep;
        uint32 minT;
        uint16 firstBps;
        uint16 secondBps;
        uint16 thirdBps;
        uint16 participantsBps;
        uint16 seedBps;
        uint128 minBuy;
        uint128 startThreshold;
    }

    /// @dev The launch's current (or last) round. `id` counts rounds from 1; `seq` counts its valid buys.
    struct Round {
        uint32 id;
        bool active;
        uint64 start;
        uint64 deadline;
        uint32 seq;
    }

    /// @dev Per launch and account, reused across rounds: the round of its entry and that entry's position (plus
    ///      one), the sequence number of its latest valid buy in that round, and the last round it sold in.
    struct Player {
        uint32 round;
        uint32 index;
        uint32 lastSeq;
        uint32 soldRound;
    }

    /// @dev One participant of a round and its valid buys in quote (zero once it sold in the round).
    struct Entry {
        address account;
        uint96 amount;
    }

    /// @notice A round's participant pool: the eligible buy total (`weight`, frozen at the deadline), the share set
    ///         aside at settlement, what is still unpaid, how far `distribute` has gone through the entries, and
    ///         when the round was settled.
    struct Distribution {
        uint256 weight;
        uint128 share;
        uint128 remaining;
        uint32 cursor;
        bool settled;
        uint64 settledAt;
    }

    mapping(address token => Config) private configs;
    mapping(address token => Round) private rounds;
    mapping(address token => address[RING]) private ring;
    mapping(address token => mapping(address account => Player)) private players;
    mapping(address token => mapping(uint32 round => Entry[])) private entries;
    mapping(address token => mapping(uint32 round => Distribution)) private distributions;
    /// @notice The launch tokens an account's valid buys of a round delivered: what it must still hold to rank or
    ///         share in that round.
    mapping(address token => mapping(uint32 round => mapping(address account => uint256))) public boughtOf;

    error RoundNotOver();
    error NotSettled();

    event RoundStarted(address indexed token, uint32 indexed round, uint256 pool);
    /// @notice A valid buy: the round now ends at `deadline`, `countdown` seconds after the buy or later (a buy just
    ///         past a shrink leaves the later deadline the buy before it set).
    event BuyRecorded(
        address indexed token,
        uint32 indexed round,
        address indexed buyer,
        uint256 amount,
        uint64 deadline,
        uint32 countdown,
        uint32 seq
    );
    /// @notice `seller` sold during the round: no rank and no participant share in it.
    event Disqualified(address indexed token, uint32 indexed round, address indexed seller);
    /// @notice Round over: `winners[i]` won `amounts[i]` of quote (zero address and amount for an unfilled place);
    ///         `participantsShare` is set aside for `distribute`; `gas` went to the keeper; `poolAfter` remains, the
    ///         seed and unfilled places included.
    event RoundSettled(
        address indexed token,
        uint32 indexed round,
        address[3] winners,
        uint256[3] amounts,
        uint256 participantsShare,
        uint256 participants,
        uint256 gas,
        uint256 poolAfter
    );
    /// @notice A participant's share returned to the pool: below the transfer fee, or the account not eligible or
    ///         not holding what it bought in the round.
    event ShareRolledOver(address indexed token, uint32 indexed round, address indexed account, uint256 amount);
    /// @notice Every participant of the round was handled; `rolled` (rounding) went back to the pool.
    event DistributionFinished(address indexed token, uint32 indexed round, uint256 rolled);

    constructor(address registry_, address v2Router_) PikaPrizeAppBase(registry_, v2Router_) { }

    function templateKey() external pure returns (bytes32) {
        return KEY;
    }

    function version() external pure virtual returns (uint16) {
        return VERSION;
    }

    // ---------------------------------------------------------------------------------------------------------
    // Registration
    // ---------------------------------------------------------------------------------------------------------

    /// @dev Ranges of 需求 3.11.2 (定稿 2026-11-28). The minimum buy and the threshold are quote amounts whose USDT
    ///      value the create page and the server check; on chain the minimum buy must only be positive.
    function _register(address token, bytes calldata params) internal override {
        if (params.length != 12 * 32) revert InvalidParams();
        FomoxParams memory p = abi.decode(params, (FomoxParams));
        if (
            p.t0 < 60 || p.t0 > 3600 || p.shrinkInterval < 600 || p.shrinkInterval > 21_600 || p.shrinkStep < 10
                || p.shrinkStep > 600 || p.minT < 30 || p.minT > p.t0 || p.minBuy == 0
        ) revert InvalidParams();
        if (
            p.firstBps < 3000 || uint256(p.secondBps) + p.thirdBps > 2000 || p.participantsBps > 3000
                || p.seedBps < 1000 || p.seedBps > 3000
                || uint256(p.firstBps) + p.secondBps + p.thirdBps + p.participantsBps + p.seedBps != BPS
        ) revert InvalidParams();
        _registerLaunch(token, p.rewardToken);
        configs[token] = Config(
            p.t0,
            p.shrinkInterval,
            p.shrinkStep,
            p.minT,
            p.firstBps,
            p.secondBps,
            p.thirdBps,
            p.participantsBps,
            p.seedBps,
            p.minBuy,
            p.startThreshold
        );
    }

    // ---------------------------------------------------------------------------------------------------------
    // Trades
    // ---------------------------------------------------------------------------------------------------------

    function _onTrade(address token, address trader, bool buy, uint256 quoteValue, uint256 memeAmount)
        internal
        override
    {
        Round memory r = rounds[token];
        if (!buy) {
            if (r.active && block.timestamp < r.deadline) _disqualify(token, r.id, trader);
            return;
        }
        Config memory c = configs[token];
        if (quoteValue < c.minBuy || !_eligible(token, trader)) return;
        if (!r.active) {
            uint256 p = pool[token];
            if (p < c.startThreshold) return;
            r = Round(r.id + 1, true, uint64(block.timestamp), 0, 0);
            emit RoundStarted(token, r.id, p);
        } else if (block.timestamp >= r.deadline) {
            return;
        }
        uint32 t = _countdown(c, r.start);
        // A buy never brings the round's end forward: just past a shrink the new countdown can end before the one
        // the last buy set, by up to a `shrinkStep` (audit 2026-12-03).
        uint64 end = uint64(block.timestamp + t);
        if (end > r.deadline) r.deadline = end;
        uint32 seq = ++r.seq;
        rounds[token] = r;
        ring[token][seq % RING] = trader;
        boughtOf[token][r.id][trader] += memeAmount;
        _recordBuy(token, r.id, trader, seq, quoteValue);
        emit BuyRecorded(token, r.id, trader, quoteValue, r.deadline, t, seq);
    }

    /// @dev Adds the buy to the account's entry for the round (creating it), unless the account sold in the round.
    function _recordBuy(address token, uint32 id, address trader, uint32 seq, uint256 quoteValue) private {
        Player memory pl = players[token][trader];
        pl.lastSeq = seq;
        if (pl.soldRound == id) {
            players[token][trader] = pl;
            return;
        }
        Entry[] storage list = entries[token][id];
        uint256 added;
        if (pl.round != id) {
            added = quoteValue > type(uint96).max ? type(uint96).max : quoteValue;
            list.push(Entry(trader, uint96(added)));
            pl.round = id;
            pl.index = uint32(list.length);
        } else {
            Entry storage e = list[pl.index - 1];
            uint256 room = type(uint96).max - e.amount;
            added = quoteValue > room ? room : quoteValue;
            e.amount += uint96(added);
        }
        players[token][trader] = pl;
        distributions[token][id].weight += added;
    }

    /// @dev A sell during the round: the account's buys in it stop counting for the participants' share.
    function _disqualify(address token, uint32 id, address trader) private {
        Player storage pl = players[token][trader];
        if (pl.soldRound == id) return;
        pl.soldRound = id;
        if (pl.round == id) {
            Entry storage e = entries[token][id][pl.index - 1];
            distributions[token][id].weight -= e.amount;
            e.amount = 0;
        }
        emit Disqualified(token, id, trader);
    }

    /// @dev The countdown a valid buy sets, `t0` less one `shrinkStep` per full `shrinkInterval` since the round
    ///      started, never below `minT`.
    function _countdown(Config memory c, uint64 start) private view returns (uint32) {
        uint256 cut = (block.timestamp - start) / c.shrinkInterval * c.shrinkStep;
        return cut >= uint256(c.t0) - c.minT ? c.minT : uint32(c.t0 - cut);
    }

    // ---------------------------------------------------------------------------------------------------------
    // Settlement
    // ---------------------------------------------------------------------------------------------------------

    /// @notice Close the round once its countdown ran out and pay the first three places: a keeper for the first
    ///         `KEEPER_WINDOW` after the deadline (reimbursed from the pool), anyone after that.
    /// @param minRewardRate For a keeper paying in the launch's reward token: the least reward-token units it accepts
    ///        per `RATE_UNIT` units of quote. Zero, or any other caller, pays in quote.
    function settle(address token, uint256 minRewardRate) external nonReentrant {
        _requireRegistered(token);
        Round memory r = rounds[token];
        if (!r.active || block.timestamp < r.deadline) revert RoundNotOver();
        _requireTurn(r.deadline);
        _resolveCreator(token);
        rounds[token].active = false;
        (address[3] memory winners, uint256[3] memory amounts, uint256 k) = _close(token, r);
        _payPlaces(token, r.id, winners, amounts, k, minRewardRate);
    }

    /// @dev Ranks the round, splits the pool and pays the keeper's gas; the places are paid by the caller.
    function _close(address token, Round memory r)
        private
        returns (address[3] memory winners, uint256[3] memory amounts, uint256 k)
    {
        (winners, k) = _winners(token, r);
        uint256 gas;
        uint256 part;
        uint256 left;
        (amounts, gas, part, left) = _split(token, r.id, k);
        emit RoundSettled(token, r.id, winners, amounts, part, entries[token][r.id].length, gas, left);
        _reimburse(token, launches[token].quote, OP_SETTLE, gas);
    }

    function _payPlaces(
        address token,
        uint32 id,
        address[3] memory winners,
        uint256[3] memory amounts,
        uint256 k,
        uint256 minRewardRate
    ) private {
        address[] memory to = new address[](k);
        uint256[] memory paid = new uint256[](k);
        uint8[] memory kinds = new uint8[](k);
        for (uint256 i; i < k; ++i) {
            // forge-lint: disable-next-line(unsafe-typecast)
            (to[i], paid[i], kinds[i]) = (winners[i], amounts[i], uint8(KIND_FIRST + i));
        }
        _payPrizes(token, to, paid, kinds, id, minRewardRate);
    }

    /// @dev Splits the pool for `k` winners: the keeper's gas first (none for anyone else), then the places, the
    ///      participants' share (set aside for `distribute`; none without participants) and what stays.
    function _split(address token, uint32 id, uint256 k)
        private
        returns (uint256[3] memory amounts, uint256 gas, uint256 part, uint256 left)
    {
        Config memory c = configs[token];
        uint256 p = pool[token];
        if (_isKeeper(msg.sender)) {
            QuoteFees memory f = quoteFees[launches[token].quote];
            gas = _gasFee(uint256(f.op) + uint256(f.transfer) * k, p);
        }
        uint256 d = p - gas;
        uint16[3] memory shares = [c.firstBps, c.secondBps, c.thirdBps];
        left = p - gas;
        for (uint256 i; i < k; ++i) {
            amounts[i] = d * shares[i] / BPS;
            left -= amounts[i];
        }
        Distribution storage dist = distributions[token][id];
        if (dist.weight != 0) part = d * c.participantsBps / BPS;
        dist.share = uint128(part);
        dist.remaining = uint128(part);
        dist.settled = true;
        dist.settledAt = uint64(block.timestamp);
        left -= part;
        pool[token] = left;
    }

    /// @dev The first three distinct eligible buyers, walking back from the newest buy of the round: a buyer counts
    ///      only at its latest buy, and not if it sold in the round, `_eligible` refuses it now or it no longer holds
    ///      what it bought in the round.
    function _winners(address token, Round memory r) private view returns (address[3] memory w, uint256 k) {
        uint256 n = r.seq < RING ? r.seq : RING;
        for (uint256 j; j < n && k < 3; ++j) {
            uint32 s = uint32(r.seq - j);
            address a = ring[token][s % RING];
            Player memory pl = players[token][a];
            if (pl.round != r.id || pl.lastSeq != s || pl.soldRound == r.id) continue;
            if (!_eligible(token, a) || !_holds(token, a, boughtOf[token][r.id][a])) continue;
            w[k++] = a;
        }
    }

    /// @notice Pay the next `maxCount` participants of a settled round (at most `MAX_DISTRIBUTE`): a keeper for the
    ///         first `KEEPER_WINDOW` after the settlement, anyone after that. A keeper takes each paid transfer's gas
    ///         fee (at most 10% of that payment) out of the payment.
    /// @param minRewardRate As for `settle`.
    function distribute(address token, uint32 round, uint256 maxCount, uint256 minRewardRate)
        external
        nonReentrant
        returns (bool done)
    {
        _requireRegistered(token);
        Distribution memory dist = distributions[token][round];
        if (!dist.settled) revert NotSettled();
        uint256 len = entries[token][round].length;
        if (dist.cursor >= len) revert NothingToDo();
        _requireTurn(dist.settledAt);
        _resolveCreator(token);
        if (maxCount > MAX_DISTRIBUTE) maxCount = MAX_DISTRIBUTE;
        uint256 end = dist.cursor + maxCount;
        if (end > len) end = len;
        Batch memory b = _batch(token, round, dist, end);
        dist.remaining -= uint128(b.used);
        dist.cursor = uint32(end);
        done = end == len;
        uint256 rolled = b.rolled;
        if (done) {
            emit DistributionFinished(token, round, dist.remaining);
            rolled += dist.remaining;
            dist.remaining = 0;
        }
        distributions[token][round] = dist;
        if (rolled != 0) pool[token] += rolled;
        _reimburse(token, launches[token].quote, OP_DISTRIBUTE, b.gas);
        uint8[] memory kinds = new uint8[](b.to.length);
        for (uint256 i; i < kinds.length; ++i) {
            kinds[i] = KIND_PARTICIPANT;
        }
        _payPrizes(token, b.to, b.amounts, kinds, round, minRewardRate);
    }

    /// @dev One `distribute` batch: who is paid what (net of the keeper's fee), the shares used up (paid, fees and
    ///      rolled over), what rolled over and the fees.
    struct Batch {
        address[] to;
        uint256[] amounts;
        uint256 used;
        uint256 rolled;
        uint256 gas;
        uint256 fee;
        bool keeper;
    }

    function _batch(address token, uint32 round, Distribution memory dist, uint256 end)
        private
        returns (Batch memory b)
    {
        b.fee = quoteFees[launches[token].quote].transfer;
        b.keeper = _isKeeper(msg.sender) && gasRecipient != address(0);
        b.to = new address[](end - dist.cursor);
        b.amounts = new uint256[](end - dist.cursor);
        uint256 n;
        for (uint256 i = dist.cursor; i < end; ++i) {
            Entry memory e = entries[token][round][i];
            if (e.amount == 0) continue;
            uint256 s = dist.share * uint256(e.amount) / dist.weight;
            b.used += s;
            if (
                s <= b.fee || !_eligible(token, e.account)
                    || !_holds(token, e.account, boughtOf[token][round][e.account])
            ) {
                b.rolled += s;
                emit ShareRolledOver(token, round, e.account, s);
                continue;
            }
            uint256 cut;
            if (b.keeper) {
                cut = s * MAX_GAS_SHARE_BPS / BPS;
                if (b.fee < cut) cut = b.fee;
                b.gas += cut;
            }
            b.to[n] = e.account;
            b.amounts[n++] = s - cut;
        }
        address[] memory to = b.to;
        uint256[] memory amounts = b.amounts;
        assembly ("memory-safe") {
            mstore(to, n)
            mstore(amounts, n)
        }
    }

    // ---------------------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------------------

    /// @notice What the project page shows.
    struct State {
        uint32 round;
        bool active;
        /// @dev True once the countdown ran out and the round waits for `settle`.
        bool ended;
        uint64 start;
        uint64 deadline;
        /// @dev The countdown a valid buy would set now (`t0` when no round is running).
        uint32 countdown;
        uint32 buys;
        uint256 participants;
        uint256 weight;
        uint256 pool;
        uint256 pendingMeme;
        uint256 startThreshold;
        uint256 minBuy;
    }

    function config(address token) external view returns (Config memory c, address quote, address rewardToken) {
        c = configs[token];
        Launch memory l = launches[token];
        return (c, l.quote, l.rewardToken);
    }

    function state(address token) external view returns (State memory s) {
        Round memory r = rounds[token];
        Config memory c = configs[token];
        s.round = r.id;
        s.active = r.active;
        s.ended = r.active && block.timestamp >= r.deadline;
        s.start = r.start;
        s.deadline = r.deadline;
        s.countdown = r.active ? _countdown(c, r.start) : c.t0;
        s.buys = r.seq;
        s.participants = entries[token][r.id].length;
        s.weight = distributions[token][r.id].weight;
        s.pool = pool[token];
        s.pendingMeme = pendingMeme[token];
        s.startThreshold = c.startThreshold;
        s.minBuy = c.minBuy;
    }

    /// @notice The current top three (who would win if the round ended now), by the settlement's rules.
    function leaders(address token) external view returns (address[3] memory w, uint256 count) {
        return _winners(token, rounds[token]);
    }

    /// @notice An account in the current (or last) round: its valid buys, whether it sold in it, whether it may
    ///         win now (eligible, and holding what it bought in the round), and its latest buy's sequence number.
    function playerOf(address token, address account)
        external
        view
        returns (uint256 amount, bool sold, bool eligible, uint32 lastSeq)
    {
        uint32 id = rounds[token].id;
        Player memory pl = players[token][account];
        sold = pl.soldRound == id && id != 0;
        if (pl.round == id && id != 0) {
            lastSeq = pl.lastSeq;
            if (pl.index != 0) amount = entries[token][id][pl.index - 1].amount;
        }
        eligible = !sold && _eligible(token, account) && _holds(token, account, boughtOf[token][id][account]);
    }

    function distributionOf(address token, uint32 round)
        external
        view
        returns (Distribution memory d, uint256 participants)
    {
        return (distributions[token][round], entries[token][round].length);
    }

    function entryAt(address token, uint32 round, uint256 index) external view returns (Entry memory) {
        return entries[token][round][index];
    }
}
