# LegacyFullscreen

LegacyFullscreen extends native macOS fullscreen windows to the top of a notched MacBook display. The window fills both sides of the camera. The real menu bar appears over the content without changing the window size. Mission Control, Space switching and the Dock stay under macOS control.

**All apps are enabled by default.** The controller adjusts the native fullscreen Space. Ordinary apps require no change or plug-in. Tests on macOS 27.3 covered Helium, Zen, TextEdit, Preview, QuickTime Player, Visual Studio Code and a standalone AppKit executable. See [hardware results and limits](Docs/Verification.md).

The deployment target is macOS 26 or newer. This personal build uses private SkyLight and AppKit interfaces. A macOS update can change them. Repeat the display check after updating.

## Try it

1. Open LegacyFullscreen. Use the diagonal arrows in the menu bar to open Settings.
2. In General, leave **Default layout** on **Behind camera**. Put a TextEdit document on the built-in display and click its green button. Full height works immediately.
3. For the Dock-style push, [set up access for other apps](#access-for-other-apps). Until access is granted, ordinary apps use macOS hover.
4. With push enabled, touch the top edge and stop. The menu stays hidden. Push farther upward for about a quarter of a second to show the menu and window controls with the default Dock timing. Move down onto the controls to use them. Move back into the document to hide them. The document keeps its size throughout.
5. Use **Disable LegacyFullscreen** or quit to restore the normal layout. The current fullscreen Space stays open.

The controller requires a single native fullscreen tile with a measurable camera-band gap. It leaves external displays, mirroring, Split View, [camera compatibility scaling](https://support.apple.com/en-us/102125) and custom borderless windows alone. The camera itself still covers the center of the top band. An app can also choose to keep its own controls or media inset.

### Where the traffic lights go

In Zen and standard AppKit windows, the title bar moves below the menu and the page stays still. Some apps, including Helium, draw the buttons inside the document. When LegacyFullscreen finds those buttons behind the menu, it slides the window down by one menu height without resizing it. On the test display the bottom 33 pt are out of view until the menu closes. There is no permanent top padding.

**Diagnostics → Last controls check** shows the last app and result. **Menu only** can be normal with the keyboard shortcut. If **Access denied** appears for just one app while the controller has permission, save your work and try reopening that app.

## Keyboard and green button

| Default shortcut | Action |
| --- | --- |
| **⌃⇧⌘F** (Control Shift Command F) | Enter or exit LegacyFullscreen for the focused window. |
| **⌃⇧⌘M** (Control Shift Command M) | Show the menu bar and available traffic lights in an extended Space. Press again to dismiss, or wait four seconds. |

The menu shortcut keeps the pointer still. Some apps keep their traffic lights hidden until the pointer reaches the edge. In those apps the shortcut shows the menu, and pushing at the top reveals the window controls. macOS can keep the menu open while you use it.

To keep ordinary macOS fullscreen for the green button and the app’s own fullscreen command, turn off **Override green fullscreen button** in General or Shortcuts. Use **⌃⇧⌘F** to extend a window. This applies to the selected window for that fullscreen session. App exclusions still apply. The switch starts on.

Change or clear the shortcuts in **Settings → Shortcuts**. Existing custom fullscreen keys take priority over the defaults.

## Access for other apps

On macOS 27.3, **Open Privacy Settings…** in General takes you to **System Settings → Privacy & Security → System & App Protection Override**. A separate permission dialog may never appear. The original 0.2.0 build called this button **Request Accessibility…**.

Select LegacyFullscreen. If the app is missing, click **+** and choose the installed copy. Review the access options macOS offers. Apple explains [what each level of access allows](https://support.apple.com/en-us/149699). Check the permission again after replacing a locally signed build.

**After an ad hoc update**, System Settings may still list the previous build. In LegacyFullscreen, choose **Diagnostics → Refresh Diagnostics**. If it still says **Not granted** while the system lists access, open the details for LegacyFullscreen in System Settings, choose **Remove Access** and add the new installed copy. The **Live Activity** switch controls only the indicator.

Standard windows can still extend automatically and show the menu by keyboard without this permission. The fullscreen shortcut in other apps, detection of pinned toolbars, placement of traffic lights, top-edge push and relaunch memory require access. If the menu covers an app's buttons, use the app's own **Exit Full Screen** command.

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
| Shortcuts | Choose keys for fullscreen, menu and window controls, Settings and enable/disable. Escape cancels recording. Delete clears a shortcut. |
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

Keep the controller running with the default layout and green button override on. Close the bundled test window. The system check builds and ad hoc signs a separate AppKit test app with no link to LegacyFullscreenKit. Launch Services opens it for one cycle. The test verifies the actual content size, unchanged screen geometry and restored window. The native check runs five cycles with the embedded test app. Both checks briefly switch Spaces and send no key presses or pointer movements.

To check a complete menu reveal, run `./Scripts/verify-system.sh --controls`. Leave the pointer still below the top band. Press the menu shortcut once when the test window asks. The check detects changes to the frame, document layout or pointer until the menu has fully retracted.

## Privacy and distribution

Layout uses Space and window geometry. The controller reads app metadata and Dock timing preferences locally. While an extended window is in front, the push filter withholds ordinary pointer moves in the top five points. Only the outermost point starts a push. The cursor follows the coordinates of the withheld moves. A successful push releases the final move at its original position after verifying the active app, window and Space. Drag events can cancel a push or dismiss the menu and always pass through. The filter never records keys or intercepts clicks. The menu shortcut does not move the cursor.

Cross-app shortcuts use registered hotkeys. The controls shortcut is active only for the foreground extended Space. Accessibility lets the controller identify the native buttons, move a detached title bar and check which controls receive clicks. If a Space switch leaves the menu covering the app's hover area, the controller can send the existing pointer position once to that fullscreen window. It does this only at the physical top edge with no mouse button pressed. The keyboard shortcut sends no pointer event.

The controller saves active reservation identifiers for recovery. Relaunch memory stores app identifiers only. It never opens a document or launches a remembered app. There is no screen capture, mirroring, scaling, injection, modification of installed apps or change to Dock preferences. This local ad hoc build has no Developer ID signature or notarization.

## Credits

The [AppKit documentation](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets), [UTM](https://github.com/utmapp/UTM/blob/main/Platform/macOS/Display/VMDisplayWindow.swift), [OmacVM](https://github.com/gillesgoetsch/OmacVM/blob/main/docs/adr/0044-fullpanel.md), [NotchFill](https://github.com/squallsama/NotchFill/blob/main/docs/RESEARCH.md) and [SpaceJumper](https://github.com/alberti42/SpaceJumper/blob/main/Sources/SkyLightBridge/SkyLightBridge.m) provided background on fullscreen layout and menu behavior. Implementation and artwork are original to this project.

[MIT License](LICENSE)
