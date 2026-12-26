# Native fullscreen verification

## Review checks on macOS 27.4

On 2026-12-26, all 49 package tests passed with Swift 6.2 and 6.4. The Xcode test target also passed all 49 tests. Both Xcode 26.3 and 27.2 built the release configuration. The build script verified the signatures of the controller and its embedded test app.

The rebuilt test app completed five native fullscreen cycles on the 1512 × 982 pt built-in display. The ordinary window measured 1512 × 949 pt. Extended and protected windows filled the panel, including during the cycle without animation. The protected content inset measured 32 pt and followed a replacement content view. Switching back to system fullscreen recovered the ordinary frame and content bounds. All five windows returned to their original frames. A separate read-only check matched all five windows to their live Space metadata.

The independent stock AppKit window also filled the panel and restored its frame. That check used the already installed 0.3.3 controller. The browser and permission-dependent checks below describe earlier runs. They have not been repeated with the revised controller.

### Pointer processing

The recognizer used to copy every movement. A movement that has already reached the app now needs only its position. A movement held for later delivery still needs a copy. The following measurements compare optimized builds with commit `5ac02c9` on the same Mac.

| Path | Before, ns per event | After, ns per event |
| --- | ---: | ---: |
| Already forwarded | 94.8 ± 1.8 | 17.9 ± 0.6 |
| Held for possible replay | 96.9 ± 1.9 | 97.8 ± 1.3 |

Values are medians and median absolute deviations from 13 alternating trials per build and path. Each trial ran 2,000 gestures of 250 prebuilt events and checked the reveal count and final position. The change reduced time spent recognizing forwarded events by about 81%. The difference on held events was within run-to-run variation. These figures cover only the recognizer and say nothing about total app CPU usage or the configured gesture delay.

Run [`./Scripts/benchmark-push.sh`](../Scripts/benchmark-push.sh) to measure both paths on the current checkout. The [benchmark](../Verification/PushBenchmark.swift) uses fixed Dock timing and posts no input. CI checks the results of the gestures without imposing timing thresholds on shared runners.

## Hardware measurements on macOS 27.3

Tests ran on 2026-12-18 and 2026-12-19 on macOS 27.3 (26C60), Apple silicon, one built-in notched panel and the Dock at the bottom. The screen measured 1512 × 982 pt at 2× scale. The camera inset measured 32 pt. Ordinary AppKit fullscreen reserved 33 pt. The controller measures the actual gap on entry.

| Window | Native frame | Top gap | Independent check |
| --- | --- | --- | --- |
| Stock NSWindow, controller off | 1512 × 949 pt | 33 pt | Content height 949 pt |
| Stock NSWindow, controller on | 1512 × 982 pt | 0 pt | Content height 982 pt, top stripe visible |
| Helium, isolated profile and local page | 1512 × 982 pt | 0 pt | Embedded buttons visible at y = 50 pt with the document temporarily at y = 33 pt |
| Zen and Little Zen, isolated profile and local page | 1512 × 982 pt | 0 pt | Same document frame with the menu and 68 pt controls shown and hidden |
| TextEdit | 1512 × 982 pt | 0 pt | Document visible beside the camera |
| Preview | 1512 × 982 pt | 0 pt | First row of a panel-sized image visible |
| QuickTime Player | 1512 × 982 pt | 0 pt | First row of a panel-sized video visible |
| Visual Studio Code | 1512 × 982 pt | 0 pt | Electron window frame in WindowServer |
| Integrated Preview, Protect controls | 1512 × 982 pt | 0 pt | Content safe-area inset 32 pt |

Each ordinary app entered its own native fullscreen Space. The Helium test with hidden controls used the fullscreen shortcut. The separate executable in [Verification](../Verification/StockWindow.swift) uses an unmodified NSWindow, no kit and no integration key. It checks AppKit's fullscreen flag, window frame, content bounds, original display frame, scale, camera inset and restored frame. WindowServer checks on the separate application fixture also confirmed camera compatibility scaling was off.

## Padding and menu reveal

The ordinary AppKit window, its content and its content layout all measured **0 pt** from the left, right and bottom edges. The top gap stayed **33 pt** with the menu hidden and shown. The camera inset was 32 pt. Removing the measured gap once gave a full 982 pt of height. Adding any top padding to that layout would reduce the area beside the camera.

With a pinned 66 pt toolbar, the standard document started 99 pt from the top. Its first 33 pt were reserved for the menu. The extended toolbar occupied the top 66 pt and the document occupied the remaining 916 pt. During reveal the toolbar moved down 33 pt over the document and returned on dismissal. The document stayed at 916 pt. The test also exercised an auto-hiding 66 pt toolbar over a full 982 pt document.

### Keyboard checks

The controls shortcut briefly requests a native menu reveal. A second press releases it early. The shortcut leaves the pointer stationary. The following checks used the release controller code in a separate, authorized test host restricted to each fixture. Each application stayed at 1512 × 982 pt. All pointer samples matched the starting position, with 550 samples for Zen and 525 for each other application.

| Application | Entry | Stationary menu shortcut |
| --- | --- | --- |
| Preview | ⌃⇧⌘F, green override off | Menu and 88 pt toolbar, green button hit-tested as AXZoomButton |
| TextEdit | ⌃⇧⌘F, green override off | Menu, transparent title bar |
| QuickTime Player | Green button | Menu, transparent title bar |
| Visual Studio Code | Green button | Menu, transparent title bar |
| Zen | Green button | Menu, transparent title bar, 550 unchanged pointer samples |

The Settings and bundled test windows revealed their own controls with 500 unchanged pointer samples per test. With the override off, the ordinary test window and Settings both retained 949 pt on green-button entry. The fullscreen shortcut reached 982 pt and restored the original frame on exit. Custom keys survived restarting the controller.

## How the controller works

The controller responds to [Space changes](https://developer.apple.com/documentation/appkit/nsworkspace/activespacedidchangenotification), app activation, display changes, wake and policy changes. It resolves private SkyLight functions on its own connection to WindowServer. A short, bounded series of checks allows AppKit to finish its transition. There is no idle window polling.

1. Match the unmirrored built-in display by identifier, [safe area](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets) and the two regions beside the camera.
2. Find the native fullscreen parent Space (type 4), its single tile (type 5), owner process and matching window. Require an unmodified tile, no existing top reservation and a full-width window aligned to the bottom. If the gap is larger than the menu band, check for a visible full-width toolbar touching the top of the document. Require the toolbar to own the focused window's native controls. Measure the remaining gap against the menu and camera heights.
3. Ask `SLSSpaceSetEdgeReservation` to adjust only the top edge of the parent by the negative measured gap. On this panel the resulting tile runs from y = −33 to y = 982. AppKit applies its usual 33 pt inset and draws the app's own window from y = 0 to y = 982.
4. Clear the hidden menu backdrop for that Space using `SLSTransactionSetMenuBarSystemOverrideAlpha`. Confirm both the tile and the actual window cover the expected rectangles. If the app rejects the new geometry, restore the reservation and stop trying on that Space.
5. Keep the document stationary when the controls are in a separate title bar. Verify its parent group, window ID, owner and geometry. Position that group below the menu and hit-test the button. On retraction, restore a displaced toolbar only if the original document, child and placed frame still match. For embedded controls use the checks below.
6. Keep a push visible while the pointer is on the menu or controls. Release the override on departure or deactivation. The keyboard shortcut releases it on a second press or after four seconds. Wait for the native menu to close, including after a dropdown or an Escape key dismissal.
7. On disable, exclusion or quit, release the owned reservation and restore the backdrop. On restart, reconcile outstanding records against current Space identifiers, UUIDs, tiles and windows. Discard records for vanished Spaces. Separate records track the temporary slide and a menu reveal that could outlive the process.

### Dynamic toolbars in 0.3.3

The browser checks used Helium 0.23.4.1 and Zen 1.27b in separate profiles with a local test page. [Helium hides the standard fullscreen toolbar and disables mouse events on it](https://github.com/imputnet/helium/blob/main/patches/helium/macos/helium-immersive-fullscreen.patch). The detached toolbar in the test still reported full opacity and a successful move to y = 33 pt. Hit-testing there returned browser navigation. The usable controls belonged to the document.

The controller checks for a complete native close, minimize and zoom or fullscreen row in the covered band. It follows at most four full-window groups and inspects at most twelve children per level. It checks the window number, parent, button roles, geometry and enabled zoom button. It does not search page content or match browser names.

For a full-panel document with a free bottom edge, the controller changes the two native reservations in one call. On this panel, (top, bottom) goes from (−33, 0) to (0, −33) pt. The document moves to y = 33 pt at the same size. Both close and green must be reachable there. A failed check reverses the change. Dismissal restores both edges only when the Space, owner, window, single tile and both reservations still match.

In an isolated test, the real green button at (63, 50) exited Helium fullscreen. In Zen the detached green button at (62, 49) exited fullscreen with a stationary document. Switching Spaces with the pointer at the top exercised a native reveal without a push. The controller tracks native menu progress during activation and edge input so a new menu gets its opaque backdrop. If a covered title bar hit the document and the pointer was already at the edge, delivering that position once to the foreground window let Helium reveal its own toolbar.

Leaving File open for more than a second and pressing Escape with the pointer in the page returned the document to y = 0. Ending a test controller while the window was down left a live (0, −33) pt reservation. Restarting the same test controller restored (−33, 0) pt, cleared its display override and exposed the green button on the next push. A stationary shortcut in Helium's auto-hide layout showed just the menu. All 570 pointer samples stayed fixed.

The release test host recorded 1,492 Helium frame samples across a held push and a rapid return sequence. All were 982 pt high, at either y = 0 or y = 33 pt. The sequence used return intervals of 35, 60, 90, 140, 225 and 380 ms. All twelve pushes exposed the controls, and all twelve returns or departures restored the original position.

### Installed 0.3.3, build 6

After the macOS grant, Diagnostics reported **Allowed**, **Push at top edge** and **250 ms**. The installed app was the only controller for these checks. The tests used generated pointer and keyboard input on the built-in display.

| Check | Observed result |
| --- | --- |
| Helium with auto-hide | 12 of 12 pushes exposed the controls. All 12 departures or returns restored y = 0. All 1,487 frame samples kept the document at 982 pt high. |
| Helium in both toolbar layouts | The native green button exited fullscreen and restored the original 1448 × 905 pt window in each layout. |
| Zen with auto-hide | The document stayed at y = 0. The green button exited fullscreen and restored the original 1512 × 949 pt window. |
| Switch between Helium and Zen with the pointer at the edge | Both menus had a solid backdrop. Each app's actual buttons were reachable below it. |
| Keyboard and dropdown dismissal | The menu shortcut left the pointer unchanged in all 570 Helium and 550 Zen samples. Escape dismissed Helium's File menu and restored the window position. |
| Plain AppKit window and hidden or pinned toolbar | All document frames stayed fixed during reveal. Parking, a brief push and a sustained push matched the fullscreen Dock. |

The installed test window completed five native fullscreen cycles. All five restored the original frame. The browser fixtures left no menu visibility override or pending slide on exit. This run verified the two browser versions above. Other custom toolbars can expose different Accessibility hierarchies.

An Accessibility resize alone reported success and left the 33 pt gap intact, including in a run with 64 requests during entry. Changing the proposed content size, forcing a late frame change or removing only the black backdrop also failed to extend a stock window. Display compatibility mode changed the usable panel. None of those techniques is used for sizing.

[Integrated windows](Integration.md) handle their own AppKit tile calculation and toolbar. The controller skips apps that declare that integration to avoid applying the same expansion twice.

In shortcut-only mode, a fullscreen request identifies the exact process and window for up to three seconds during entry. On a match the controller records the request with that Space. Other windows of the same app keep their usual fullscreen layout. Exiting releases the entry.

## Lifecycle and settings checks

- TextEdit and Preview retained distinct fullscreen Spaces through repeated switches. Closing Preview left TextEdit at full height.
- Choosing **System fullscreen** for TextEdit restored 949 pt. Returning to **Default** restored 982 pt on the same document.
- The global disable shortcut changed the same stock window from 982 to 949 pt and back to 982 pt without changing the Space. Quitting and restarting the controller had the same effect.
- Interrupting a test host without normal cleanup during a reveal left a measurable display visibility override. Restart cleared it, reattached to the same Space and restored full height. Recovery also passed with the bar hidden.
- An authorized test host used the fullscreen command on a standard window. With relaunch memory enabled, an app that quit in fullscreen reopened at full height. A normal exit followed immediately by quit left the next window on the desktop.
- The integrated Preview and Settings restored their individual windows. The embedded test exercised native and immediate window animations, safe-area protection and live policy changes.

## Dock push

The target was the fullscreen Dock's continuous push, independent of the desktop Dock's ordinary hover delay. The reference was the arm64 Dock binary with SHA-256 `76d984d20013f6270edf3bd354783b6be20cf17860d0220ae2bfd81b5bda744b`. The addresses below identify that build only. The application uses none of these addresses.

| Observation | Local evidence address |
| --- | --- |
| Duration, maximum gap and angle preferences | 0x100084c44 |
| One-shot timer setup | 0x100085f3c |
| Drift computation | 0x100086384 |
| Event timestamps, integer deltas and restart conditions | 0x1000869b0 |
| Expiry and last movement check | 0x100086d14 |

1. Read the Dock preferences `digduration-duration`, `digduration-perframe` and `digduration-angle`. Absent overrides, this build uses 0.25 s, 0.1 s and 25. The values are single precision. A custom duration changes only the first value.
2. Arm a one-shot dispatch timer on entering the outermost point. Starting a push clears the accumulated deltas. The incoming sample starts the interval.
3. On each move, measure the gap from the previous event. For the bottom Dock, drift is the absolute accumulated horizontal displacement divided by the absolute accumulated vertical displacement, multiplied by 57.2957795. Calculate it **before** adding the current sample. A zero vertical displacement counts as zero drift.
4. Restart if the gap or drift is strictly greater than its limit. Discard the displacement of the restarting sample. Otherwise accumulate integer motion deltas. The top-edge version reverses the vertical sign.
5. At expiry, reveal only if the most recent movement is within the permitted gap. Parking at the edge for longer than that leaves the menu hidden. Leaving the edge cancels the pending push.

### Hardware observations with synthetic pointer input

The tests generated motion only while the owned fixture was frontmost. They measured native menu reveal, title-window alpha and Dock geometry. The installed 0.2.0 controller initially used normal macOS hover. After the user granted access on macOS 27.3, Diagnostics reported **Allowed**. With the same controller process and a separate stock NSWindow, the menu stayed hidden for 983 ms at rest. A continuous push started revealing it by the 269 ms sample. The real window controls were visible by 416 ms.

For 0.3.0, an authorized test host exercised the same push with a plain title bar, a hidden toolbar and a pinned toolbar. Only the child moved during reveal and dismissal. Quitting during a reveal returned the pinned toolbar to y = 33 pt and the document to y = 99 pt, verified in both AppKit and WindowServer. The installed build also passed the stationary keyboard check and default hover check without access. On the stock window the menu covered the traffic lights until the controller had access to move them.

### Relative movement and the Zen title bar

In 0.3.0 a test with absolute Quartz positions passed while the same gesture with relative input failed. Relative events kept arriving at y = 0, but a separate cursor query still returned y = 5, the last delivered position. The timer discarded a valid push. The recognizer now uses the final held event. Leaving the edge, dragging or cancelling the gesture discards that event.

The cross-app filter withholds ordinary mouse moves at depths below 5 pt, including fractional positions in the menu agent's hover region. Only the outermost point participates in the push. Drag events pass through. On a successful delayed push the filter checks the saved position, pressed buttons, foreground process, display, Space, tile and window. It delivers the final held move once through the session event stream. The zero-delay setting passes the original event directly through.

Withholding a relative move also held the visible cursor. In a one-event flick from y = 260 pt to the top, a capture including the cursor showed the arrow still at 260 pt. The filter now uses [CGWarpMouseCursorPosition](https://developer.apple.com/documentation/coregraphics/cgwarpmousecursorposition(_:)) only to display the actual withheld position without generating a hover. It skips identical positions. It sets the event source's suppression interval to zero for that update and restores it immediately. The same flick reached y = 0 with the menu hidden. Reversing by 1, 4, 5, 16, 77 or 260 pt put the cursor at the corresponding depth and cancelled the push.

Zen can hide the native title bar by changing its opacity while retaining the last position. In 0.3.0 the hidden bar stayed at y = 33 pt, ready to appear by itself on a later approach. The old 220 ms menu override could also expire before macOS completed a reveal during a sideways slide. Tests with a separate Zen profile showed the menu at the top, controls at y = 33 pt and the document at y = 0. On dismissal the hidden controls returned to y = 0. After a long slide, placement checks resumed when the pointer settled and AppKit exposed the controls. The green button on a separate AppKit window accepted a click and exited fullscreen. Quitting during a pinned toolbar reveal restored the native layout. Switching Spaces cleared the display override.

The green button was hit-tested at (62, 49) in both regular Zen and Little Zen. A mouse down and up there exited fullscreen and restored the original 1280 × 854 pt and 1200 × 800 pt windows respectively. Moving onto the buttons kept the menu visible. The stationary keyboard shortcut showed the menu while Zen kept its buttons transparent.

The menu agent can read the current cursor position while handling an earlier move. This triggered five unwanted reveals in 18 rapid approaches. Waiting up to 16 ms in 0.3.1 passed 36 repeated attempts. Two later traces exposed a slower case. The last delivered move was at y = 5, but the menu agent read y = 3 in Zen and y = 2 in an ordinary AppKit window. In the latter case the input reached y = 2 about 29 ms after the delivered move. The regression test replays that sequence.

In 0.3.2 the controller retains the latest position inside the top 5 pt until 40 ms have passed since the last delivered move. If the interval has already elapsed the cursor updates immediately. A move away cancels the pending position. The push timer still starts on the original edge contact. A short push and a parked pointer stayed hidden in the paired Dock check. A sustained push revealed the corresponding controls at each edge.

Leaving the controls immediately rearms the detector. The same interval allows macOS to register the departure before a rapid return can reverse the hide animation. In Zen, 14 returns between 15 and 350 ms kept both bars hidden. The pushes before and after each return showed both bars without a change in document size.

The following comparisons used generated motion on the built-in panel. Relative tests used IOHID deltas in a separate test process. The app itself never generates a push.

| Motion | Observed result |
| --- | --- |
| Reach the edge and stop | Hidden |
| Sustained push ending 1 pt short of the top | Hidden |
| Continuous vertical push into the edge | Revealed |
| Stop just before expiry, within the permitted gap | Revealed |
| Pause longer than the gap, then continue | Timer restarted |
| Sustained diagonal deltas of 3 across and 4 into the edge | Hidden |
| Repeated lateral deltas with zero vertical delta after arrival | Revealed at both edges |
| Custom 500 ms push | Still hidden at the 402 ms sample, revealing by the 654 ms sample |

The Dock and top edge agreed on the paired motions. Screenshots showed the actual menu and traffic lights in Zen, Preview and the SwiftUI sidebar. AppKit animates the title bar independently of the system menu. They can finish a frame apart. These tests use generated input and cannot establish identical timing for every physical mouse, trackpad, system build, drag or multi-monitor arrangement.

## Repeat the checks

Build and run the commands in the [README](../README.md). The system script runs one stock executable against the live controller. The second hardware script invokes the embedded Preview for a baseline and four integrated cycles including an initially excluded window. Both scripts fail on unexpected geometry or restoration.

Run `./Scripts/verify-system.sh --controls` for the stationary shortcut check. Press the configured menu shortcut when prompted in the test window. The test reads the Space's actual menu progress because `NSMenu.menuBarVisible()` stayed false throughout a measured fullscreen reveal. It checks resize and move callbacks plus 20 ms samples of frame, content bounds, layout and pointer through retraction.

Check the pointer after granting Accessibility to the installed controller. Open a normal document in TextEdit, enter fullscreen, park the cursor at the top, push farther, move away and repeat at the Dock. Check the real window controls with a short push that ends just before the timer. Try the delay slider, then restore Match Dock. In Applications select System fullscreen for TextEdit and repeat the test. The menu should resume its normal behavior. Return to Default and confirm the content reaches the top again.

For dynamic toolbars, use a local page in separate Helium and Zen profiles. With auto-hide on, leave the pointer parked on the top edge. Push upward, then move onto the green button. Confirm the menu has a solid background, the row stays reachable and the page keeps its size. Repeat with the pointer at the top while switching between the two fullscreen Spaces. Open File, move the pointer back into the page, wait at least a second and press Escape. Confirm the lower edge returns without more pointer input. Finally click green and check the original window frame.

External display and Split View exclusions have automated geometry tests. Physical multi-display, live tiling, login after a real sign-in and builds beyond those listed above remain unverified. The tests preserved the existing login setting.
