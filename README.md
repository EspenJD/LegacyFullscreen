# LegacyFullscreen

LegacyFullscreen lets a Mac app draw beside the camera housing on a MacBook display. Use the green button to enter a normal macOS fullscreen Space. The Dock keeps its system settings. Push the pointer into the top edge to reveal the menu bar, toolbar and window controls.

**Compatibility is per app.** This build works in the included Settings and Preview windows. Other apps need to adopt [LegacyFullscreenKit](Docs/Integration.md). Adding an app in Settings only selects a declared integration. The controller cannot extend an ordinary third-party window from another process.

The target is macOS 26 or newer. Hardware testing covers macOS 27.3 on a notched MacBook. The app uses private AppKit and SkyLight interfaces. A macOS update can change them. Run the display check after updating.

## Try it

1. Open LegacyFullscreen. Use the diagonal arrows in the menu bar to reopen Settings.
2. Choose **Open Test Window**. Click the green button or press Control–Command–F.
3. Check the ruler along the top edge. **Top gap** should read **0 pt**. The camera itself still covers pixels in the middle.
4. Rest the pointer at the very top. Then keep moving upward into the edge. The normal menu and window controls appear. Move back into the content to dismiss them.
5. Exit fullscreen with the green button or Control–Command–F. Use **Disable LegacyFullscreen** in the status menu to switch back to system fullscreen.

The display check uses the built-in, unmirrored notched screen. External monitors, split tiles and screens without a camera cutout keep their standard layout.

## Settings

| Control | Behavior |
| --- | --- |
| Behind camera | Use the whole panel. Content in the middle of the top band can be obscured. |
| Protect controls | Keep the full canvas and give controls that follow the safe area a top inset. |
| System fullscreen | Let macOS choose the layout for this app. |
| Remember fullscreen | Reopen a previously fullscreen, identified window when the app presents it again. |
| Animate fullscreen window | Use AppKit's normal window animation. Turning it off changes the window immediately. macOS still moves between Spaces. |
| Reveal delay | Match the Dock's fullscreen push duration or choose 0–1000 ms. Zero reveals immediately at the edge. |
| Show in | Use the menu bar, run in the background, or show a Dock icon as well. Open the app again in Finder to bring Settings back. |
| Launch at login | Register this copy of the controller with macOS. The setting starts off. |
| Applications | View detected apps, set a layout for each integrated app or choose Default to remove its override. |
| Shortcuts | Record global shortcuts for Settings and enable/disable. The fullscreen shortcut applies inside integrated windows. Escape cancels recording. |
| Diagnostics | Check the display geometry, native interface availability, integrations and Dock duration. |

## Build and verify

Use Xcode with the macOS 26 SDK or newer and Swift 6.2 or newer. The Xcode project and the Swift package are included. All dependencies are local.

```sh
./Scripts/build.sh
open .build/Build/Products/Release/LegacyFullscreen.app
```

The build script uses local ad hoc signing. Copy the entire app bundle if you move it. Keep it in a stable location before enabling launch at login. For development, run `./Scripts/compile_and_run.sh`. Regenerate the project with XcodeGen after changing the project specification or the target file lists.

```sh
swift test --scratch-path .build/swift
./Scripts/verify-native.sh
```

The second command uses the built-in display and briefly switches Spaces five times. Close Preview first. It checks actual AppKit geometry, content size, safe insets, live switching and restoration. It sends no key presses or pointer movements. See [verification notes](Docs/Verification.md) for the separate gesture tests.

## Privacy and distribution

The controller reads running app names, bundle metadata and Dock timing preferences locally. The kit uses the participating app's own mouse events. The shipped app requires no Accessibility, Input Monitoring or Screen Recording grants. It does not capture or scale frames, modify installed apps, or change Dock preferences. The build is for local use. It has no Developer ID signature or notarization.

## Credits

The [AppKit documentation](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets), [UTM](https://github.com/utmapp/UTM/blob/main/Platform/macOS/Display/VMDisplayWindow.swift), [OmacVM](https://github.com/gillesgoetsch/OmacVM/blob/main/docs/adr/0044-fullpanel.md), [NotchFill](https://github.com/squallsama/NotchFill/blob/main/docs/RESEARCH.md) and [SpaceJumper](https://github.com/alberti42/SpaceJumper/blob/main/Sources/SkyLightBridge/SkyLightBridge.m) provided background on fullscreen layout and menu behavior. Implementation and artwork are original to this project.

[MIT License](LICENSE)
