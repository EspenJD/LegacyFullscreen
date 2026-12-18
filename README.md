# LegacyFullscreen

LegacyFullscreen extends native macOS fullscreen windows to the top of a notched MacBook display. Use the app’s green button or its normal shortcut. Its own content fills the area on both sides of the camera. Mission Control, Space switching and the Dock stay under macOS control.

**All apps are enabled by default.** The controller adjusts the native fullscreen Space. Ordinary apps require no change or plug-in. Tests on macOS 27.3 covered TextEdit, Preview, QuickTime Player, Visual Studio Code and a standalone AppKit executable. See [hardware results and limits](Docs/Verification.md).

The deployment target is macOS 26 or newer. This personal build uses private SkyLight and AppKit interfaces. A macOS update can change them. Repeat the display check after updating.

## Try it

1. Open LegacyFullscreen. Use the diagonal arrows in the menu bar to open Settings.
2. In General, leave **Default layout** on **Behind camera**. Put a TextEdit document on the built-in display and click its green button. Full height works immediately.
3. For the Dock-style push, [set up access for other apps](#access-for-other-apps). Until access is granted, ordinary apps use macOS hover.
4. With push enabled, touch the top edge and stop. The menu stays hidden. Keep pushing upward to show the real menu and window controls. Move away to hide them. For ordinary apps the window returns to its regular fullscreen height while the menu is open, then expands again.
5. Use **Disable LegacyFullscreen** or quit to restore the normal layout. The current fullscreen Space stays open.

The controller requires a single native fullscreen tile with a measurable camera-band gap. It leaves external displays, mirroring, Split View, [camera compatibility scaling](https://support.apple.com/en-us/102125) and custom borderless windows alone. The camera itself still covers the center of the top band. An app can also choose to keep its own controls or media inset.

## Access for other apps

On macOS 27.3, **Open Privacy Settings…** in General takes you to **System Settings → Privacy & Security → System & App Protection Override**. A separate permission dialog may never appear. The original 0.2.0 build called this button **Request Accessibility…**.

Select LegacyFullscreen. If the app is missing, click **+** and choose the installed copy. Review the access options macOS offers. Apple explains [what each level of access allows](https://support.apple.com/en-us/149699). Full-height layout works with this permission off.

Earlier macOS versions call the pane **Device Control and Data Access** or [Accessibility](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac). After granting access, return to LegacyFullscreen. General should show **Push at top edge**, and Diagnostics should show **Allowed**.

## Settings

| Control | Behavior |
| --- | --- |
| Behind camera | Use the whole panel. Content in the middle of the top band can be obscured. |
| Protect controls | Give safe-area controls a top inset in [integrated windows](Docs/Integration.md), including Settings and the bundled test window. Other apps use system fullscreen in this mode. |
| System fullscreen | Let macOS choose the layout for this app. |
| Remember fullscreen | With Accessibility, remember an app that quit in fullscreen. When you launch it again, request fullscreen on its first focused window on the built-in panel. Integrated windows remember their individual identifiers. |
| Animate integrated windows | Choose the window animation in Settings and the test window. Other apps and macOS retain their normal animations. |
| Reveal delay | Match the Dock's fullscreen push duration or choose 0–1000 ms. Zero reveals immediately at the edge. |
| Show in | Use the menu bar, run in the background, or show a Dock icon as well. Open the app again in Finder to bring Settings back. |
| Launch at login | Register this copy of the controller with macOS. The setting starts off. |
| Applications | Choose **System fullscreen** to exclude an app. Choose **Default** to clear the override. Use **Add Applications…** for an app that is closed. |
| Shortcuts | Record global keys for Settings and enable/disable. The optional fullscreen shortcut requires Accessibility in other apps. Escape cancels recording. |
| Diagnostics | Check display geometry, native interface availability, extended Spaces, the last layout result, Accessibility and the Dock delay. |

## Build and verify

Use Xcode with the macOS 26 SDK or newer and Swift 6.2 or newer. The Xcode project and the Swift package are included. All dependencies are local.

```sh
./Scripts/build.sh
open .build/Build/Products/Release/LegacyFullscreen.app
```

The build script uses local ad hoc signing. Copy the entire app bundle if you move it. Keep it in a stable location before enabling launch at login. For development, run `./Scripts/compile_and_run.sh`. Regenerate the project with XcodeGen after changing the project specification or the target file lists.

```sh
swift test --scratch-path .build/swift
./Scripts/verify-system.sh
./Scripts/verify-native.sh
```

Keep the controller running with the default layout and close the bundled test window. The system check builds and ad hoc signs a separate AppKit test app with no link to LegacyFullscreenKit. Launch Services opens it for one cycle. The test verifies the actual content size, unchanged screen geometry and restored window. The native check runs five cycles with the embedded test app. Both checks briefly switch Spaces and send no key presses or pointer movements.

## Privacy and distribution

Layout uses Space and window geometry. The controller reads app metadata and Dock timing preferences locally. While an extended window is in front, the push filter observes mouse movement and withholds move events in the top four points. A successful push releases the final move at its original position, after verifying the active app, window and Space. The filter never repositions the pointer, records keys or intercepts clicks. Optional shortcuts use registered hotkeys. Accessibility also permits the optional fullscreen command and relaunch behavior.

The controller saves active reservation identifiers for recovery. Relaunch memory stores app identifiers only. It never opens a document or launches a remembered app. There is no screen capture, mirroring, scaling, injection, modification of installed apps or change to Dock preferences. This local ad hoc build has no Developer ID signature or notarization.

## Credits

The [AppKit documentation](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets), [UTM](https://github.com/utmapp/UTM/blob/main/Platform/macOS/Display/VMDisplayWindow.swift), [OmacVM](https://github.com/gillesgoetsch/OmacVM/blob/main/docs/adr/0044-fullpanel.md), [NotchFill](https://github.com/squallsama/NotchFill/blob/main/docs/RESEARCH.md) and [SpaceJumper](https://github.com/alberti42/SpaceJumper/blob/main/Sources/SkyLightBridge/SkyLightBridge.m) provided background on fullscreen layout and menu behavior. Implementation and artwork are original to this project.

[MIT License](LICENSE)
