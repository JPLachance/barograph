# Show the last hours or days on your Mac's desktop

barograph can put widgets on your desktop and in Notification Center. Each one shows how a metric
changed over the last 6 hours, 24 hours, 7 days or 30 days, and how old its data is.

You need macOS 14 or later. The [menu bar view](menu-bar.md) gives the widgets their data, so turn on
both:

```bash
BAROGRAPH_MENUBAR=on BAROGRAPH_WIDGETS=on barograph install
```

This restarts barograph and keeps your data.

## Add a widget

1. Right-click the desktop, and select *Edit Widgets*.
2. Search for *barograph*.
3. Drag the widget to the desktop, in one of three sizes.
4. Right-click the widget, and select *Edit "Trend"*. Choose the metric, the range and the style.

You can add more widgets, each with its own metric.

| Style | Shows |
|---|---|
| *Value and trend* | The latest value, and a line without axes |
| *Chart* | A line with its times and values |
| *Value and average* | The latest value beside the average of the range |

Click a widget to open the dashboard for its range. If you quit the menu bar view, the first click starts
it again.

**Not in the list?** Run `barograph status`. It says if macOS knows the widgets.

## Choose what the widgets offer

The widgets offer the same metrics as the menu bar. To add one, use *Show in Menu Bar* or *Edit
Items…* in the [menu of the menu bar view](menu-bar.md). A new metric is in the list after a few seconds.
A widget remembers its metric by name: if you rename one of your own metrics, choose it again.

To also offer the apps that use the most CPU, memory or energy, set `names`:

```bash
BAROGRAPH_MENUBAR=on BAROGRAPH_WIDGETS=names barograph install
```

These lists show the names of your apps to all who see your screen. They cover 6 or 24 hours.

## Read a widget

A widget shows the same value as the menu bar, and changes with it. The trend is read again every 5 minutes.
macOS decides how often a widget can change. If it holds one back, the menu bar is right, and the time in the
widget says how old its value is.

| You see | Meaning |
|---|---|
| *Updated 10:42 AM* | When barograph read the value, or the list of apps |
| A gap in the line | barograph recorded nothing then, for example because your Mac slept |
| `–` and *No recent data* | The metric has no value from the last minute |
| Pale, with *Old data* | No new data for 5 minutes. The menu bar view or the database does not run, or macOS delays the widgets. |
| *This trend could not be read* | The database did not answer in time. barograph tries again after 5 minutes. |
| *Waiting for barograph* | There is no data yet. If it stays, check that barograph is in the menu bar. |
| *No longer in your list* | You removed this metric from the menu bar |

Each point of a line is the average of one sixtieth of the range, for example 24 minutes in 24 hours.
Short peaks look lower than they were. For ranges over 24 hours, barograph calculates this average from one
value every 5 minutes.

## Turn them off

```bash
BAROGRAPH_WIDGETS=off barograph install
```

This removes the widgets and their copy of your data. `BAROGRAPH_MENUBAR=off` does the same.
