# Changelog

English notes start with 0.74.0. Earlier versions are only in [CHANGELOG.md](CHANGELOG.md) (Chinese).

## Unreleased

- Pop pauses clipboard checks when the screen locks or sleeps, the user switches, or the Mac sleeps. Only new copies are processed after you return. Hold to Quit and Mouse Wheel now share Pop’s permission monitor and no longer poll for Accessibility permission separately.

## 0.75.0 (2026-12-27)

- Switch between translation and dictionary with ⌘D. Browse local definitions by part of speech, sense and example. Looking up a word directly leaves translation engines idle.
- Look up capitalized or quoted words, camelCase and snake_case. Toggle split words with ⌘I or use ⌘1 through ⌘6 to browse individual definitions.
- Look up words split across PDF lines, typographic ligatures and dotted abbreviations. Split-word translation keeps surrounding quotes and brackets.
- Pop recognizes more English commands and keeps names like IPv6 and OAuth2 intact. If a language pair is unavailable, the card can suggest an installed source language.
- Expand long source text or retry a single failed engine in Compare. Rapid streaming updates are grouped, and switching spelling can reuse a completed short translation.
- Arrow keys skip unavailable actions on the ring and in More. The list highlights the selection and shows the keys for slots 10 through 12.
- Holding Return while opening a list no longer triggers its first action. Confirming quickly won't run a ring action twice.
- Changing the highlighted action creates fewer temporary lists. Pop also checks file links before opening them.

## 0.74.0 (2026-12-04)

- **English release notes**: With the English interface, Settings → Updates, the notice after an update and the GitHub release page show English notes.
- **Frequent actions first**: All Actions puts the actions you use most and most recently on this kind of content at the top. When you often pick an action from All Actions that isn't on the ring, Settings → Ring suggests putting it there. You can turn this off or clear the history in Settings → General; it stays on this Mac.
- **Update notes**: When you're a few versions behind, Settings → Updates lists what changed in each version in between and says how many versions the update includes.
- **Ring keys**: Slots 11 and 12 of the ring can be picked with the two keys to the right of 0 (- and = on a US keyboard). With VoiceOver on, the ring reads out the action you point at, and why it's unavailable.
- Reading the selection in apps without a Copy menu no longer waits for the main thread to mute the alert sound; it skips muting while the main thread is busy.
- **Idle power**: Once Accessibility access is granted, Pop no longer checks it every second; it checks again when the system's list changes, when Pop becomes active and after the Mac wakes. While the screen is locked, off or another user is active, the clipboard is checked every 5 seconds.
- **Clipboard history**: Deleted items no longer stay in the database file. If the database is damaged and can't be opened, Pop sets it aside and starts a new history, and Settings → Clipboard shows the name of the saved copy. Text containing zero characters, and text recognized in images, is saved in full instead of being cut off at the first zero.
- **Appearance setting**: Settings → General lets you choose Light, Dark or Follow System. The ring, cards, notices and every action's window follow it.
- **Ring closing**: The ring no longer flashes when it closes as you release the mouse button.
- **Glass outline**: On macOS 26, glass gets an inner highlight, a thin outer line and a soft shadow, so its edges show on white backgrounds too.
