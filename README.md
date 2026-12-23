# Trove

A file manager for the Mac that finds everything, fast. It looks and works like the Finder, in your colors.

![Trove](docs/word.png)

- **Search** every file by name as you type, with filters such as `type:pdf`, `size:>5mb` or `after:2026-01`
- **List and grid** side by side, with previews, and sound that plays right in the list
- **Color tags and Google Drive** as you know them from the Finder
- **Plugins** for Word, PowerPoint, Excel, Blender, Ableton Live, Splice and Claude, each with a page of its own
- **Six themes**, in light and dark

![Themes](docs/themes.png)

## Install

1. Download `Trove.zip` from the [latest release](../../releases/latest), open it and move Trove to your Applications folder.
2. Open Trove. The first time, macOS says that it can't check the app: go to **System Settings > Privacy & Security** and click **Open Anyway**.
3. For search in all folders, allow Trove under **Privacy & Security > Full Disk Access**.

Trove looks for new versions by itself. It needs macOS 15 or later.

## Privacy

Trove has no account and collects nothing. Its index and settings stay on your Mac (`~/Library/Application Support/Trove` and `~/Library/Preferences/local.Trove.plist`). It goes online only to ask GitHub for a new version.

## Build it yourself

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open Trove.xcodeproj
```

Your own signing settings go into `Config/Local.xcconfig`, which Git ignores. With a stable signature, macOS keeps Trove's permissions after every build:

```
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = YOURTEAMID
```

`FileCore` holds the index, search and everything else without a window, with tests: `cd FileCore && swift test`. The app is in `App`. A new plugin starts in `App/Plugins.swift`.
