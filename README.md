# Screenshot Shelf

A small Mac menu bar app that keeps your latest screenshots one click away, ready to drag into a message, an email or Claude.

![The markup window and the list of latest screenshots](screenshot.png)

- Click the menu bar icon or press **⇧⌘2** to see your latest screenshots.
- Drag one out, or click it to copy. ⌘-click to pick several.
- Hover to zoom in.
- Search by the words inside your screenshots.
- Click the pencil to add arrows, boxes or text, or to black something out. It saves a copy and leaves the original alone.
- It pops up by itself after each new screenshot.

Everything stays on your Mac. The app never uses the internet.

## Set it up with Claude Code

Paste this into Claude Code on your Mac:

> Set up the Mac app at https://github.com/kinnerproperties/screenshot-shelf for me. Clone it to ~/Developer/screenshot-shelf and read the code first to make sure it's safe. Check that Apple's Command Line Tools are installed, and if they aren't, help me install them. Then run ./build.sh, open "Screenshot Shelf" from the Applications folder in my home folder, and tell me how to use it. If macOS asks for access to my screenshots folder, remind me to click Allow.

## Set it up yourself

Needs macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/kinnerproperties/screenshot-shelf.git
cd screenshot-shelf
./build.sh
open "$HOME/Applications/Screenshot Shelf.app"
```

## Good to know

- The first time it reads the words in your screenshots takes a minute or more. After that, each new one is quick.
- Those words are saved in `~/Library/Application Support/Screenshot Shelf`, readable only by you.
- To start it with your Mac, right-click the menu bar icon and choose **Open at login**.
- To remove it, turn off **Open at login**, quit it, then delete the app and the folder above.
