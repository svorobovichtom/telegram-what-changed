# What Changed

Hold an edited message, tap "edited" and watch it rewind to what was really sent. Then drag a tape of versions to
play every edit back, word by word, in the bubble itself.

[![Hold Max's edited message, tap "edited today at 14:07", the message rewinds to the original with "great" struck in red, "way" and "kind" crumbling, the tape of versions on Edit 1, then Edit 4: frames from the demo](media/preview.jpg)](media/demo.mp4)

**Demo video:** [`media/demo.mp4`](media/demo.mp4) (night), [`media/demo-light.mp4`](media/demo-light.mp4) (day)

## Why

"edited" tells you that a message changed, not how. The first version is often the honest one: the joke before it was
softened, the time before it moved, the price before it went up. Today you only know if you happened to read it
before the edit.

## What it does

1. **Hold an edited message.** Telegram's menu opens as it does today: the chat blurs, the bubble lifts, reactions
   above, actions below. The first row, "edited today at 14:07", gets a chevron. Today that row does nothing.
2. **Tap it.** The reactions and the actions fade away. A tape runs out across the screen under the message: a long
   tick per version and short ticks between them, a fixed needle, a glass pill over it with the version and its time.
3. **The message rewinds to the original** in one morph: the words added since grow out of it in reverse, the words
   that were removed come back.
4. **Drag the tape.** Each edit plays out in the bubble: the words removed get a red strike and crumble away, the kept
   words slide to their new places, the new words grow in and stay lit for a moment. The bubble resizes with the text,
   the pill rolls to the next version, the phone ticks. Let go and it settles on the nearest version. A tap on a tick
   goes straight there in one morph.
5. **Tap outside.** The message plays forward to its current text and goes back into the chat.

Nothing existing changes: tap, swipe to reply, double-tap to react and the other menu items work as they do. A message
with no versions keeps its "edited" row as it is today.

## Edge cases

- **Day and night themes:** the tape is lit in the accent by day and in white at night (the Voice Scrub tape colours).
- **Many edits:** the tape is as long as it needs to be. A jump across several versions plays as one morph, not as a
  flicker through every edit between them.
- **Where the versions come from:** Telegram keeps no edit history. An edit replaces the text, and old versions exist
  only in a channel's admin log. The app would keep the text a message had when an edit arrives, so it shows only the
  versions this phone received. A message edited before you got it has no history, and nothing new is asked of the
  server.
- **Reduce Motion:** words fade instead of falling and growing, the tape fades in instead of unfurling, the pill
  swaps its label without rolling.
- **Not covered by the demo:** messages with media, entities (links, formatting), RTL text, the people
  who would rather their edits stayed private (a setting, like read receipts?).

## How it works

| Piece | Where |
| --- | --- |
| The feature: versions per message, the "edited" row's action, the rewind, the drag, the close | `Feature/WhatChangedFeature.swift` |
| The word morph: per-version layout from the chat's own text layout, the word diff, strike, crumble, grow | `Feature/TextMorph.swift` |
| The tape: ticks, needle, pill, unfurl, rubber band, flick, tap to jump | `Feature/VersionTapeView.swift` |
| The demo chat and its hands-free playback with a drawn finger | `App/DemoCrit.swift`, `App/DemoScenario.swift` |
| Telegram's chat and message menu, rebuilt in plain UIKit for the demo | `Vendor/TelegramShell` |

In Telegram-iOS:

- The menu's "edited" row is `ChatReadReportContextItem` with `info: .edited` and `action: nil`
  (ChatInterfaceStateContextMenus.swift:2353-2358). The concept gives it an action.
- The menu already lifts the message out of the chat over a blur (`ContextController`); the history plays there.
- "edited" in the bubble is a prefix of the time string (ChatMessageDateAndStatusNode.swift:610-614).
- Prod reveals text glyph by glyph for streamed drafts (`TextRevealController`,
  ChatMessageTextBubbleContentNode.swift:1013): neighbouring machinery for animating text per glyph.

## Run

Open `WhatChanged.xcodeproj`, pick an iPhone simulator, Run. No dependencies, UIKit, iOS 26+.
Hold Max's last message, tap "edited today at 14:07". `-autoplay` as a launch argument plays the demo by itself,
`-light` follows the system appearance instead of forcing dark.

---

The chat screen is transcribed from [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) (GPL-2.0). A UX prototype, not a client.

