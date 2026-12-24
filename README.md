# TrackDeck

Hold ⌘ and your Mac's trackpad becomes a control surface.

| While holding ⌘ | What it does |
|---|---|
| Tap the top edge | Previous, Play/Pause, Next |
| Slide the left edge | Screen brightness |
| Slide the right edge | Volume |
| Draw a circle in the middle | Mute, or open Mission Control or an app of your choice |
| Swipe down with three fingers | Screenshot of the whole screen |
| Swipe down with two fingers | Screenshot of an area you drag out |

Buttons, circles and swipes show a small pop-up below the camera, in the same clear Liquid Glass as the Mac's sliders. It follows light and dark mode,
your accent colour and the Liquid Glass slider in System Settings > Appearance. Volume and brightness show the
Mac's own sliders. Shortcuts such as ⌘C and ⌘Tab keep working: any key press switches the surface off.

## Install

Needs macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`). Liquid Glass needs macOS 26;
older versions get a blurred panel. It has only been used on macOS 27 on an Apple silicon MacBook.

```bash
git clone https://github.com/Incredrocko/TrackDeck.git
cd TrackDeck
./build.sh
open TrackDeck.app
```

Allow TrackDeck under System Settings > Privacy & Security > Accessibility when macOS asks. It is used to press the
Mac's own volume, brightness, media and screenshot keys, and to hold scrolling still during a screenshot swipe.

Settings are in the menu bar icon: the hold key, what a circle does, the trackpad overlay and Open at Login.
Screenshots use the shortcuts set in System Settings > Keyboard > Keyboard Shortcuts > Screenshots.

## Building again

macOS ties the Accessibility permission to the app's signature. Without a signing certificate every build counts as a
new app, and has to be allowed again:

```bash
tccutil reset Accessibility local.trackdeck
```

To keep the permission across builds, create a self-signed code signing certificate named `TrackDeck Local Signing`
(Keychain Access > Certificate Assistant > Create a Certificate); `build.sh` uses it when it is there.

`./test.sh` runs the checks. `./test.sh --hardwaretest` briefly changes the real volume, mute and brightness.

## Good to know

macOS has no public way to read the whole trackpad, set brightness, send media commands or draw the clear glass of its
own sliders, so TrackDeck uses private frameworks for those. A macOS update could break them, and the app cannot go on the App Store.

It makes no network connections and does not record typing: it only checks when a key was last pressed, to tell a
shortcut from a held ⌘. The app is signed with the hardened runtime, so other programs cannot load code into it and
use its Accessibility permission.

## Licence

[MIT](LICENSE)
