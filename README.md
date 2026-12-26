<p align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/Icon-256.png" width="112" alt="LegacyFullscreen app icon">
</p>

<h1 align="center">LegacyFullscreen</h1>

<p align="center">
  Fullscreen windows that use the whole display on a MacBook with a notch.
</p>

<p align="center">
  <a href="#build-and-open">Build and open</a> ·
  <a href="#shortcuts">Shortcuts</a> ·
  <a href="#grant-access">Permissions</a> ·
  <a href="#settings">Settings</a> ·
  <a href="Docs/Verification.md">Test results</a>
</p>

<p align="center">
  <img src="Docs/Images/before-after.svg" width="860" alt="One notched display split at the camera. On the left, macOS fullscreen leaves a 33 pt black strip above a 949 pt window. On the right, LegacyFullscreen fills the display with a 982 pt window.">
  <br>
  <sub>Illustration, drawn to scale from measurements on a 1512&nbsp;×&nbsp;982&nbsp;pt built-in display.</sub>
</p>

macOS normally leaves a black strip above a fullscreen window, level with the camera. LegacyFullscreen gives that space to the window.

- **It works with ordinary apps.** They need no plug-in or changes, and all apps are on by default.
- **It is still native fullscreen.** Mission Control, Spaces and the Dock stay under macOS control. The window gets taller, and nothing is stretched.
- **The menu bar is still there.** It appears over the page when you ask for it, and the page keeps its size.

| Requirement | Details |
| --- | --- |
| Mac | A MacBook with a camera notch |
| macOS | 26 or newer. Hardware checks on 27.3 and 27.4 |
| To build it | Xcode with the macOS 26 SDK or newer, and Swift 6.2 or newer |

> [!IMPORTANT]
> LegacyFullscreen uses private macOS interfaces in SkyLight and AppKit. A macOS update can change them, so check fullscreen again after you update.

## Build and open

```sh
git clone https://github.com/EspenJD/LegacyFullscreen.git
cd LegacyFullscreen
./Scripts/build.sh
open .build/Build/Products/Release/LegacyFullscreen.app
```

Everything the build needs is in the repository. The app is signed ad hoc on your Mac, with no Developer ID signature or notarization.

To keep the app, copy all of `LegacyFullscreen.app` to a permanent place such as Applications. Do this before you grant access or turn on **Launch at login**.

## Try it

1. Open LegacyFullscreen. Settings opens the first time. After that, use the diagonal arrows in the menu bar.
2. Put a TextEdit document on the built-in display and click its green button. The window now reaches the top edge.
3. To go back to the normal layout, choose **Disable LegacyFullscreen** from the arrows menu, or quit. Your fullscreen Space stays open.

This part needs no permission. To show the menu with a push, [grant access](#grant-access) first.

## Show the menu bar

<p align="center">
  <img src="Docs/Images/menu-reveal.svg" width="760" alt="Stopping the pointer at the top edge leaves the menu hidden. Continuing to push upward reveals the menu and traffic lights over the page.">
  <br>
  <sub>Illustration of the top left of the display, with access granted.</sub>
</p>

**With the pointer**, move to the top edge and keep pushing up for about a quarter of a second. It is the same push that shows the Dock in fullscreen. Move back into the page to hide the menu.

**With the keyboard**, press **⌃⇧⌘M**. The pointer stays where it is. Press again to hide the menu, or wait four seconds.

The position of the red, yellow and green buttons depends on the app.

- **In a separate title bar**, as in Zen and standard Mac windows. The title bar appears below the menu and the page stays still.
- **Inside the page**, as in Helium. The whole window slides down by the height of the menu, 33 pt on the test display. Its bottom edge is out of view until the menu closes.

## Shortcuts

| Default keys | Action |
| --- | --- |
| **⌃⇧⌘F**<br>Control Shift Command F | Enter or exit LegacyFullscreen in the focused window |
| **⌃⇧⌘M**<br>Control Shift Command M | Show or hide the menu bar and any available traffic lights |

Change or clear them in **Settings → Shortcuts**. You can also set keys there for Settings and for turning LegacyFullscreen on or off.

Some apps hide their traffic lights until the pointer reaches the edge. In those apps **⌃⇧⌘M** shows only the menu, and a push shows both.

**To keep the green button as macOS made it**, turn off **Override green fullscreen button**. Then **⌃⇧⌘F** extends only the window you choose, until it leaves fullscreen.

## Grant access

Standard windows reach the top edge without access. Grant access to control other apps' windows and customize the top-edge push.

| Feature | Without access | With access |
| --- | --- | --- |
| Full height from the green button | Yes | Yes, also with a pinned toolbar |
| Menu by keyboard in other apps | On a single display. The menu can cover the traffic lights | Yes, with any available traffic lights below it |
| Menu by pointer | Normal macOS hover | Push at the top edge |
| **⌃⇧⌘F** in other apps | No | Yes |
| Remember fullscreen between launches | [Integrated windows](Docs/Integration.md) only | Yes |

With multiple displays connected, the menu shortcut needs access to identify the focused window in other apps.

Follow these steps on macOS 27.3 and later.

1. In **General**, click **Open Privacy Settings…** to open **System Settings → Privacy & Security → System & App Protection Override**. macOS may not show a separate dialog.
2. Select LegacyFullscreen. If it is missing, click **+** and choose your copy of the app. Apple explains [what each level of access allows](https://support.apple.com/en-us/149699).
3. Return to LegacyFullscreen. **General** should show **Push at top edge**, and **Diagnostics** should show **Allowed**.

Earlier versions of macOS 27 call the pane **Device Control and Data Access**. macOS 26 calls it [Accessibility](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac).

<details>
<summary><b>If access or the window controls do not work</b></summary>

- **You rebuilt or replaced the app.** System Settings may still list the old build. Choose **Diagnostics → Refresh Diagnostics**. If it still says **Not granted**, open the details for LegacyFullscreen in System Settings, choose **Remove Access**, and add the new copy. The **Live Activity** switch controls only the indicator.
- **The menu covers an app's buttons.** Use the app's own **Exit Full Screen** command.
- **You want to know what happened last.** **Diagnostics → Last controls check** shows the last app and result. **Menu only** can be normal with the keyboard shortcut.
- **Only one app says Access denied.** Save your work and try reopening that app.

</details>

## Settings

<p align="center">
  <img src="Docs/Images/settings.svg" width="730" alt="The General page in Settings, with switches for LegacyFullscreen, the green button, remembered fullscreen, window animation and launch at login, and menus for the layout, reveal delay and app location.">
  <br>
  <sub>Illustration of the General page with default settings and access granted.</sub>
</p>

<details>
<summary><b>What each setting does</b></summary>

| Setting | What it does |
| --- | --- |
| Default layout → Behind camera | Uses the whole display. The camera can cover content in the middle of the top strip. |
| Default layout → Protect controls | Moves controls below the camera in [integrated windows](Docs/Integration.md), including Settings and the test window. Other apps use system fullscreen. |
| Default layout → System fullscreen | Leaves the layout to macOS. |
| Override green fullscreen button | Extends windows from the green button and from the app's own fullscreen command. On by default. |
| Remember fullscreen | Integrated windows remember their own state. For other apps that quit in fullscreen, LegacyFullscreen waits up to four seconds on the next launch for a focused window on the built-in display. |
| Animate integrated windows | Animates Settings and the test window. Other apps keep their normal animation. |
| Reveal delay | Matches the Dock, or uses 0 to 1000 ms. At 0 the menu appears as soon as you reach the edge. |
| Show in | Shows the app in the menu bar, in the background, or in the Dock and menu bar. If you hide it, open the app again in Finder to get Settings back. |
| Launch at login | Opens this copy of the app when you log in. Off by default. If macOS requires approval, choose **Open Login Items**. |
| Applications | Sets the layout for one app. Choose **System fullscreen** to leave an app out, or **Default** to clear your choice. |
| Diagnostics | Shows the display size, macOS support, the last results and the access status. |

</details>

## Limits

- The camera still covers the middle of the top strip. If that hides something you need, set that app to **System fullscreen**.
- It works on the built-in display with one fullscreen window. It leaves external displays, mirroring, Split View, [camera compatibility scaling](https://support.apple.com/en-us/102125) and custom borderless windows alone.
- An app can keep its own controls or its own margin at the top.
- The hardware tests used one built-in display. A real multi-display setup, live Split View, launch after a real login and macOS versions other than 27.3 and 27.4 are untested.

On macOS 27.3, Helium, Zen, TextEdit, Preview, QuickTime Player, Visual Studio Code and a plain AppKit window all measured 1512 × 982 pt with no gap at the top. On 27.4 the AppKit and integrated test windows reached the same height. [See the measurements and test results](Docs/Verification.md).

## Privacy

LegacyFullscreen runs locally. It has no networking code, takes no screenshots and keeps no keystroke log. It leaves your Dock settings and other apps' files alone.

- **It reads** window and Space positions, app names and identifiers, and the Dock's timing settings.
- **It saves** your settings, the identifiers of apps and integrated windows to remember, and temporary layout records so it can recover after a crash. It never opens documents or launches the apps it remembers.
- **With access**, it finds the traffic lights, moves separate title bars below the menu and checks which control would receive a click. While an extended window is in front, it holds back pointer moves in the top 5 points to tell a push from a stop. Pressing a mouse button cancels a pending push. Clicks and drags pass through unchanged. It can also send the current pointer position to that window once, so the window shows its own controls.

## Develop

[![macOS tests and build](https://github.com/EspenJD/LegacyFullscreen/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/EspenJD/LegacyFullscreen/actions/workflows/ci.yml)

Run the unit tests, then the checks on a real notched display.

```sh
swift test --scratch-path .build/swift
./Scripts/verify-system.sh
./Scripts/verify-native.sh
```

Before the two display checks, start LegacyFullscreen with its default settings and close the test window. The checks switch Spaces for a moment and send no key presses or pointer moves.

`./Scripts/benchmark-push.sh` measures the push recognizer without moving the pointer. [Read the performance results](Docs/Verification.md#pointer-processing).

`./Scripts/verify-system.sh --controls` also checks the menu. Keep the pointer still below the top strip and press **⌃⇧⌘M** once when the window asks.

`./Scripts/compile_and_run.sh` builds and opens a debug version. If you change `project.yml` or the list of source files, regenerate the Xcode project with XcodeGen.

To add safe-area control and window restoration to your own Mac app, see [Integrate a native window](Docs/Integration.md).

## Credits

[AppKit documentation](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets), [UTM](https://github.com/utmapp/UTM/blob/main/Platform/macOS/Display/VMDisplayWindow.swift), [OmacVM](https://github.com/gillesgoetsch/OmacVM/blob/main/docs/adr/0044-fullpanel.md), [NotchFill](https://github.com/squallsama/NotchFill/blob/main/docs/RESEARCH.md) and [SpaceJumper](https://github.com/alberti42/SpaceJumper/blob/main/Sources/SkyLightBridge/SkyLightBridge.m) provided background on fullscreen layout and menu behavior.

The code, icon and illustrations are original to this project.

## License

[MIT](LICENSE)
