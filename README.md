# StreamTally

A Mac app that shows what you sold on a Whatnot show: every item with its quantity, and your sales before and after fees.

- **Pick any show**, live or past, from the list on the left.
- **Items sold**: quantity, average price and sales for each item. Numbered auctions ("Booster #12", "Booster #13") are grouped on one line; untick *Group numbered items* to see them separately.
- **Count packs**: counts one "3x Booster" as 3 of "Booster".
- **Sales before fees, fees, and sales after fees.** Item prices only, without shipping or sales tax. Failed and cancelled orders are never counted, and giveaways have their own tab.
- **Export** the list and totals as a spreadsheet (.csv), or **Save to Exports Folder** (⇧⌘E) to put it straight into Documents/StreamTally Exports.

## Install

Needs macOS 14 or newer, on Apple Silicon or Intel.

1. Download the .dmg from [Releases](../../releases/latest), open it and drag StreamTally into Applications.
2. The first time, macOS blocks it because it isn't from the App Store. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
3. In [Whatnot's developer dashboard](https://www.whatnot.com/dashboard/developer?tab=tokens), create a personal access token with **read** access to **orders**, **shows** and **shipments**, and **write** access to **reports** (Whatnot asks for "write" to make a report; StreamTally never changes anything), and paste it into StreamTally. It's kept in your Mac's Keychain.

## 1-click updates

When a new version is out, a bar at the top of the window says so. Click **Update**, and StreamTally downloads the new version, checks its fingerprint, closes, replaces itself and opens again. Your token and settings are kept. You can also use **StreamTally → Check for Updates…**, or Settings, where automatic checks can be turned off. (Version 1.0.0 had no updater, so install 1.1.0 from Releases once by hand.)

## From Terminal

StreamTally can also save a show's spreadsheet without opening its window, using the account connected in the app:

```
/Applications/StreamTally.app/Contents/MacOS/StreamTally --list-shows
/Applications/StreamTally.app/Contents/MacOS/StreamTally --export 2026-12-11 --count-packs
```

- `--export` takes `latest`, a show's id, a day (`2026-12-11`) or words from the show's title. It saves into Documents/StreamTally Exports as `Whatnot sales <day> <time>.csv` (or where `--out` says) and prints the file's path. If more than one show matches, it lists them and you run it again with one's id.
- `--count-packs` / `--no-count-packs` and `--no-group` change how items are counted; without them, the app's settings are used.
- `--help` lists everything.

## Requests folder

For tools that can write files but can't run Mac apps (this is how Claude asks), StreamTally answers requests left as files while it's open. Write `Documents/StreamTally Exports/Requests/<any name>.json`:

```json
{"show": "2026-12-21", "countPacks": true}
```

Within a few seconds StreamTally saves that show's spreadsheet into Documents/StreamTally Exports, removes the request and writes `<any name>.result.json` next to it, with `ok`, the spreadsheet's path (`csv`), the show, sales before fees, fees, sales after fees and whether that's an `estimate`. If no show or more than one matches, `ok` is false and `matches` lists them; ask again with one's id. `show` takes the same things as `--export`; `countPacks` and `group` default to true. Results are removed after a day. You can turn this off in Settings.

## Where "after fees" comes from

Once Whatnot has finished a show's numbers, StreamTally shows Whatnot's own estimated earnings. Until then the amount is marked **estimate**: your commission plus payment processing (2.9% + 30¢ per order, on the price with shipping and tax). While the show is open, StreamTally checks every 3 minutes and switches to Whatnot's numbers as soon as its API has them (its website shows them sooner).

For the estimate, the commission is worked out for each order: the rate Whatnot charged on your latest finished show, less any Whatnot promotion running when the order was placed (such as 50% off, December 24–26, 2026). You can set your own rate in Settings, or for a single show with the **%** button.

Whatnot's API doesn't announce promotions, so they're listed in [promotions.json](promotions.json), which StreamTally reads when it opens or refreshes. Days are in your Mac's time zone, and `off` is the percent taken off the commission.

 What giveaways cost you to ship is taken off too, from the cost Whatnot lists on each shipment. That needs a token that can read **shipments**; without it, StreamTally says the estimate leaves shipping out.

### Shipping charges

Whatnot charges some shipping costs to your balance later, such as a required signature or a package heavier than its label, and leaves them out of a show's earnings. StreamTally takes them off, so "after fees" matches what you're really paid. The amounts come from Whatnot's own financial report, which names the show each charge belongs to. That report runs about a day behind, so until a signature's charge is in it, StreamTally uses Whatnot's published price (USPS $4.36, UPS $6.25) and says it's expecting it. Other charges show up once Whatnot lists them.

## Good to know

- Whatnot allows about 2 requests a second and gives each order's items one order at a time, so a 100-order show takes about a minute the first time. The totals appear first. After that it's remembered on your Mac.
- Whatnot can't list a single show's orders, so an old show takes longer: StreamTally reads back through your orders to its date.

## Releasing an update

Change the number in `VERSION` and push to `main`. GitHub builds and tests the app, then publishes a release with the `.dmg` and a `latest.json` that the in-app updater reads.
