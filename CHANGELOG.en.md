# Changelog

English notes start with 0.74.0. Earlier versions are only in [CHANGELOG.md](CHANGELOG.md) (Chinese).

## Unreleased

- **English release notes**: With the English interface, Settings → Updates, the notice after an update and the GitHub release page show English notes.
- **Update notes**: When you're a few versions behind, Settings → Updates lists what changed in each version in between and says how many versions the update includes.
- **Ring keys**: Slots 11 and 12 of the ring can be picked with the two keys to the right of 0 (- and = on a US keyboard). With VoiceOver on, the ring reads out the function you point at, and why it's unavailable.
- Reading the selection in apps without a Copy menu no longer waits for the main thread to mute the alert sound; it skips muting while the main thread is busy.
- **Idle power**: Once Accessibility access is granted, Pop no longer checks it every second; it checks again when the system's list changes, when Pop becomes active and after the Mac wakes. While the screen is locked, off or another user is active, the clipboard is checked every 5 seconds.
- **Clipboard history**: Deleted items no longer stay in the database file. If the database is damaged and can't be opened, Pop sets it aside and starts a new history, and Settings → Clipboard shows the name of the saved copy. Text containing zero characters, and text recognized in images, is saved in full instead of being cut off at the first zero.
