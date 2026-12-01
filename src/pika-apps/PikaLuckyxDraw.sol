// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { IPikaAppToken } from "./interfaces/IPikaApps.sol";

/// @notice The LUCKYX draw (`PikaLuckyxApp`, version 5), a linked library so the template stays within the contract
///         size limit: called by delegatecall from the template's VRF callback, it works on the template's own
///         storage, passed in as references. Nothing here is callable on its own storage in any useful way: the
///         library holds none.
/// @dev The rules (docs/PIKA_APPS_FOMOX_LUCKYX.md, sections 16 and 17): prize `i`, attempt `a` takes the ticket at
///      `keccak256(word, i, a) % tickets`; after `ATTEMPTS` the tickets are scanned once round from
///      `keccak256(word, tickets) % tickets`, all prizes sharing the scan. A ticket wins when its holder has not won in
///      the period, is eligible (the same rule as `PikaPrizeAppBase._eligible`) and still holds what its tickets' buys
///      delivered. Every ticket is examined at most once a period (a bit per ticket) and each examination is charged
///      to `BUDGET`; running below `RESERVE_GAS` ends the draw like a spent budget, so the callback can always store
///      its result. A redraw's word (`Progress` of the period) starts from the winners and the examined tickets the
///      earlier words left and draws the prizes still open. When prizes are left out, tickets remain unexamined and a
///      redraw is still allowed, the examined tickets are stored for it; the progress is stored then and after every
///      redraw's word.
library PikaLuckyxDraw {
    /// @notice Random draws per prize before the fallback scan.
    uint256 internal constant ATTEMPTS = 24;
    /// @notice The work one word may spend examining tickets, all prizes together: a ticket of an account that won
    ///         already costs `REPEAT_COST` (one storage read), any other `CHECK_COST` (eligibility and balance are
    ///         read from the launch token: about 20,000 gas from cold storage in the shipped bytecode). So a word
    ///         examines at most 14 tickets that need the full check, and stores them for a redraw, inside the 500,000
    ///         callback gas with the budget, not the gas guard, ending it (version 4 allowed 20 and stored nothing).
    uint256 internal constant BUDGET = 42;
    uint256 internal constant REPEAT_COST = 1;
    uint256 internal constant CHECK_COST = 3;
    /// @notice New words a period's draw may ask for after its first.
    uint256 internal constant MAX_REDRAWS = 3;
    /// @dev The draw stops examining tickets once less gas than this is left: enough for the result's stores in the
    ///      worst case (the picks, the word, the period, the progress and four fresh slots of examined tickets).
    uint256 internal constant RESERVE_GAS = 180_000;

    /// @dev Per launch and account, reused across periods: its tickets in `period` and the launch tokens its
    ///      tickets' buys delivered in `period` (what it must still hold when the word arrives to win).
    ///      `unusedSoldPeriod` was the last period it sold in (versions 1 and 2); kept for the storage layout.
    struct Holder {
        uint32 period;
        uint16 tickets;
        uint32 unusedSoldPeriod;
        uint128 bought;
    }

    /// @dev The draw of a launch's period `period` across its words: the redraws asked for and the tickets examined
    ///      so far. Written by a callback only when a redraw may follow it.
    struct Progress {
        uint32 period;
        uint8 redraws;
        uint16 examined;
    }

    /// @dev What the template knows of the period being drawn.
    struct Args {
        address token;
        address creator;
        uint32 period;
        uint256 tickets;
        uint256 prizes;
        uint256 word;
        /// @dev The picks stored by the period's earlier words (read only for a redraw).
        uint256 earlier;
    }

    /// @dev A draw in progress: the winners so far, the tickets already examined (one bit each) and the work left.
    struct Draw {
        Args a;
        address[] winners;
        uint256[] indexes;
        uint256 k;
        uint256[] seen;
        uint256 budget;
        /// @dev Where the fallback scan starts, and how many tickets it has passed.
        uint256 scanFrom;
        uint256 scanned;
        /// @dev Tickets examined in the period, earlier words included.
        uint256 examined;
    }

    /// @notice Draws the period's prizes from `a.word` and returns the winning tickets, the big prize first: the
    ///         count in bits 0–7, ticket `i`'s index in bits `8 + 16 i`.
    function draw(
        mapping(uint256 => address) storage tickets,
        mapping(address => Holder) storage holders,
        mapping(uint256 => uint256) storage bits,
        Progress storage progress,
        Args memory a
    ) public returns (uint256 packed) {
        uint256 slots = (a.tickets + 255) / 256;
        Draw memory d = Draw(
            a,
            new address[](a.prizes),
            new uint256[](a.prizes),
            0,
            new uint256[](slots),
            BUDGET,
            a.tickets == 0 ? 0 : uint256(keccak256(abi.encode(a.word, a.tickets))) % a.tickets,
            0,
            0
        );
        Progress memory g = progress;
        bool again = g.period == a.period;
        uint256[] memory stored = new uint256[](slots);
        if (again) {
            d.k = a.earlier & 0xff;
            for (uint256 i; i < d.k; ++i) {
                d.indexes[i] = (a.earlier >> (8 + 16 * i)) & 0xffff;
                d.winners[i] = tickets[d.indexes[i]];
            }
            for (uint256 j; j < slots; ++j) {
                stored[j] = d.seen[j] = bits[j];
            }
            d.examined = g.examined;
        }
        for (uint256 i = d.k; i < a.prizes; ++i) {
            // No winner means every ticket was examined or the budget ran out: nothing left for later prizes.
            if (!_pick(tickets, holders, d, i)) break;
        }
        packed = d.k;
        for (uint256 i; i < d.k; ++i) {
            packed |= d.indexes[i] << (8 + 16 * i);
        }
        _record(bits, progress, d, stored, again ? g.redraws : 0, again);
    }

    /// @dev Stores what a later redraw needs: the examined tickets when one may follow (prizes left out, tickets
    ///      unexamined, redraws left), and the progress then and after every redraw's word (review 2026-12-01,
    ///      finding 1: a redraw's word that examined every ticket left must not leave the earlier count behind, or
    ///      another redraw would examine again the tickets this word found short).
    function _record(
        mapping(uint256 => uint256) storage bits,
        Progress storage progress,
        Draw memory d,
        uint256[] memory stored,
        uint256 redraws,
        bool again
    ) private {
        bool more = d.k < d.a.prizes && d.examined < d.a.tickets && redraws < MAX_REDRAWS;
        if (more) {
            for (uint256 j; j < stored.length; ++j) {
                if (d.seen[j] != stored[j]) bits[j] = d.seen[j];
            }
        }
        if (more || again) {
            // At most 1,000 tickets and `MAX_REDRAWS` redraws.
            // forge-lint: disable-next-line(unsafe-typecast)
            (progress.period, progress.redraws, progress.examined) = (d.a.period, uint8(redraws), uint16(d.examined));
        }
    }

    /// @notice The winning tickets `packed` names and their holders, the big prize first.
    function picked(mapping(uint256 => address) storage tickets, uint256 packed)
        public
        view
        returns (address[] memory winners, uint256[] memory indexes)
    {
        uint256 k = packed & 0xff;
        winners = new address[](k);
        indexes = new uint256[](k);
        for (uint256 i; i < k; ++i) {
            indexes[i] = (packed >> (8 + 16 * i)) & 0xffff;
            winners[i] = tickets[indexes[i]];
        }
    }

    /// @dev Prize `i`: up to `ATTEMPTS` random tickets, then the scan, which goes on from where an earlier prize's
    ///      scan stopped, while the budget lasts. Returns whether a winner was found (and records it).
    function _pick(
        mapping(uint256 => address) storage tickets,
        mapping(address => Holder) storage holders,
        Draw memory d,
        uint256 i
    ) private view returns (bool) {
        uint256 n = d.a.tickets;
        if (n == 0) return false;
        for (uint256 a; a < ATTEMPTS && d.budget != 0; ++a) {
            if (_examine(tickets, holders, d, uint256(keccak256(abi.encode(d.a.word, i, a))) % n)) return true;
        }
        while (d.scanned < n && d.budget != 0) {
            if (_examine(tickets, holders, d, (d.scanFrom + d.scanned++) % n)) return true;
        }
        return false;
    }

    /// @dev Examines the ticket at `idx` unless it was examined before or the budget is spent.
    function _examine(
        mapping(uint256 => address) storage tickets,
        mapping(address => Holder) storage holders,
        Draw memory d,
        uint256 idx
    ) private view returns (bool) {
        // forge-lint: disable-next-line(incorrect-shift)
        uint256 bit = 1 << (idx & 255);
        if (d.budget == 0 || d.seen[idx >> 8] & bit != 0) return false;
        if (gasleft() < RESERVE_GAS) {
            d.budget = 0;
            return false;
        }
        d.seen[idx >> 8] |= bit;
        ++d.examined;
        address cand = tickets[idx];
        bool won;
        for (uint256 j; j < d.k && !won; ++j) {
            won = d.winners[j] == cand;
        }
        uint256 cost = won ? REPEAT_COST : CHECK_COST;
        d.budget = d.budget > cost ? d.budget - cost : 0;
        if (won || !_eligible(d.a.token, d.a.creator, cand)) return false;
        uint256 bought = holders[cand].bought;
        if (bought != 0 && IPikaAppToken(d.a.token).balanceOf(cand) < bought) return false;
        d.winners[d.k] = cand;
        d.indexes[d.k++] = idx;
        return true;
    }

    /// @dev `PikaPrizeAppBase._eligible`: not a contract (an EIP-7702 delegated wallet counts as a wallet), not the
    ///      creator, not the creator fee wallet nor one of the launch's platform accounts.
    function _eligible(address token, address creator, address account) private view returns (bool) {
        if (account == address(0) || account == creator) return false;
        uint256 size = account.code.length;
        if (size != 0 && (size != 23 || bytes3(account.code) != 0xef0100)) return false;
        IPikaAppToken t = IPikaAppToken(token);
        return account != t.creatorFeeRecipient() && !t.isPlatformAccount(account);
    }
}
