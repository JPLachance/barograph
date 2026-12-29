# 11. Build the widgets on the user's Mac

- **Status:** Accepted
- **Date:** 2026-12-28

## Context

macOS shows a widget only if it is an extension in an app, and the extension must run in the App Sandbox. The
usual way to give it data is an *app group*, which needs an Apple Developer certificate. barograph
is compiled on the user's Mac, with the Command Line Tools and without a certificate.

## Options

- **A. An app from our releases, signed and notarized by Apple.** It is the way that Apple supports. It
  needs a paid certificate, signing secrets in CI, and a second way to install barograph.
- **B. Built on the Mac, and the app writes in the widget's own container.** It needs no certificate. But since
  macOS 14, macOS asks the user before an app opens the container of another one.
- **C. Built on the Mac, and the sandbox lets the widget read one folder of barograph.** It needs no certificate
  and no question to the user. It uses a *temporary exception*, an entitlement that the App Store refuses.

## Decision

C. A prototype on macOS 27.3, built with the Command Line Tools only, showed that macOS registers the extension, starts
it, and lets it read that folder and nothing else. barograph is not in the App Store, so its
rule does not apply.

Xcode also generates a file that describes the widget's settings to macOS. We wrote this file by hand, in
`config/widget/Metadata.appintents`, and a test compares it with the code.

Each setting of a widget is plain text. The usual types, `AppEntity` and `AppEnum`, do not work here: to
find them, macOS asks a service that refuses an app without an Apple Team ID. *Edit Widget* then shows and saves
the choice, but the widget gets nothing. `scripts/tests/widget-settings.swift` checks that each choice arrives.

macOS also ignores the settings of a build that it never saw start. So `install.sh` tells macOS about the widgets
after it starts the app.

The menu bar gives the widgets each value that it reads, so both show the same. Apple writes that a widget
gets 40 to 70 refreshes a day, but macOS 27.3 drew all of 218 in 9 minutes. If macOS holds some back, a widget shows
the time of its value, and *Old data* after 5 minutes.

Issue 27 asked for no measurable load on macOS's own widget processes. Live widgets do not meet that:
[What it costs](../explain/costs.md) has the numbers. We chose widgets that agree with the menu bar over that goal.

## Consequences

- One way to install, no secret in CI, and nothing new to download.
- The widget has no password and no network, and macOS enforces it.
- **A macOS update can break it:** Apple does not document the format of the metadata file. If that occurs, the
  menu bar and the dashboards still work, and option A stays possible. The check of the settings uses functions
  that are private to Apple, so it knows macOS 27 only.
- The snapshot is written while the widgets are on, also when none is placed: a new widget has data at once.
- The snapshot holds every item of the list in all ranges, not only what the placed widgets show. So a
  change in *Edit Widget* shows at once. The names of apps are not in it without `BAROGRAPH_WIDGETS=names`.

## Source

[Issue 27](https://github.com/JPLachance/barograph/issues/27).
