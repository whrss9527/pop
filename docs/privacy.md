# Pop privacy policy

Pop is a free, open-source right-click toolbox for the Mac by whrss9527.

**Pop collects no data.** It has no account, no servers, no analytics, no advertising and no tracking.

- Everything Pop does with the text, images or files you select happens on your Mac.
- Clipboard history, settings and plugins are stored on your Mac.
- Pop connects to the internet only when you choose an action that needs it:
  - A website search opens in your browser.
  - AI actions send the selected text to the AI service you set up yourself (your own endpoint and API key; the key is kept in your keychain). On macOS 26 AI actions can use Apple's on-device model instead, which doesn't leave your Mac.
  - Translation uses Apple's on-device Translation framework by default (macOS may download a language first). If you switch the translation engine to DeepL or AI in Settings, the selected text goes to DeepL with your own DeepL key, or to your AI service.
  - Expanding a short link requests that link and each address it redirects to, to show where it leads.
  - Saving a web page loads the address you selected.
- Send to Phone serves the selected file or text from your Mac to your phone over the local network; it doesn't go through the internet.
- The version from GitHub checks GitHub for updates (the release list, and the changelog of a new version so you can see what changed in between), downloads updates and plugins from GitHub releases, and reads the plugin library list from GitHub (or the jsDelivr mirror of the same file). The Mac App Store version does none of this.

Questions: https://github.com/whrss9527/pop/issues
