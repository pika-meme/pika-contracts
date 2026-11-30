// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice An app template that wants to see every post-graduation pool trade of the launches bound to it (FOMOX,
///         LUCKYX). The launch hook (`PikaHook`, trade-feed generation 2) asks each notified fee slot of a launch once,
///         when the pool is registered at graduation (`tradeFeed`), and from then on calls `onTrade` after every swap
///         on that pool, with a fixed gas stipend and inside `try`: a feed that reverts or runs out of gas never fails
///         the swap. Limit-order fills and curve (inner-market) trades are not reported.
/// @dev Kept out of `IPikaApps.sol` on purpose: that file is compiled into the four OpenFour-audited contracts and any
///      change to it changes their metadata.
interface IPikaTradeApp {
    /// @notice True when the template wants `onTrade`. Read once per launch by the hook at graduation.
    function tradeFeed() external view returns (bool);
    /// @notice One pool swap of `token`, reported by the launch's hook right after it took the swap's fees.
    /// @param trader The trader behind the swap: the trader the Pika router names when the swap came through it,
    ///        the locker itself when it has no code, `tx.origin` otherwise (see `PikaHook`).
    /// @param buy True for a buy (quote in, meme out).
    /// @param quoteValue The trade's size in the quote asset: for a buy the quote the trader paid (the pool's input
    ///        plus the platform fee), for a sell the pool's gross quote output before fees.
    /// @param memeAmount The trade's size in the launch token: for a buy what the swap delivers (the pool's output
    ///        less the project fee), for a sell what the pool took. Since trade-feed generation 2.
    function onTrade(address token, address trader, bool buy, uint256 quoteValue, uint256 memeAmount) external;
}
