# YAAHA

YAAHA (Yet Another Auction House AddOn) helps World of Warcraft players understand market prices, evaluate crafting costs, and find worthwhile auction-house deals.

> [!IMPORTANT]
> YAAHA is under active development and is not yet ready for a public release. Features, settings, and saved data may change while the addon is being built.

Install and enable both `YAAHA` and `YAAHA_AuctionDB` in your AddOns folder.

## Features

- Scan the auction house to see current prices, availability, and price trends in item tooltips.
- Check reagent costs, estimate crafting profit, and see what items can yield when disenchanted, prospected, or milled.
- Find bargains for vendor flips and material breakdowns. You choose which auctions to bid on or buy.
- Track personal and realm sales, share market data with eligible guildmates, and see your vendor-flip profit at a glance.

If you run a full auction-house scan with another addon, YAAHA updates its own
market data from that scan too. One full scan is enough to update both addons.

## Supported game versions

YAAHA's current auction-house workflow supports:

- World of Warcraft Classic Era
- WoW Classic: Forever
- The Burning Crusade Classic
- Wrath of the Lich King Classic and Titan Reforged

Support for Mists of Pandaria Classic and Retail, including their shared
auction-house and commodity systems, remains under active development and
testing.

## Getting started

1. Visit an auction house and use YAAHA's tab to scan the current market and search for deals.
2. Open profession windows so YAAHA can record the recipes known by that character.
3. Open relevant merchants to refresh prices for vendor-supplied crafting materials.
4. Hover over items to view the enabled YAAHA tooltip information.

Tooltip prices, costs, and breakdown estimates are per item. Hold **Shift** to
see totals for the stack. On faction-based clients, **Alt** shows Neutral
auction-house data and **Ctrl** shows opposite-faction data when available.

Reagent costs and breakdown values can use market history up to 60 days old.
These estimates may still be available when an item has no current listings.

## Options

Enter `/yaaha`, use **Esc > Options > AddOns > YAAHA**, or click YAAHA's minimap or Broker icon.

[Public API documentation](API/API.md)

## License

See the [license](LICENSE) for terms of use and distribution.

