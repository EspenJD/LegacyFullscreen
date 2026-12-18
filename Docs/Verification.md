# Native fullscreen verification

## What was measured

Tests ran on 2026-12-18 on macOS 27.3 (26C60), Apple silicon, one built-in notched panel and the Dock at the bottom. The screen measured 1512 × 982 pt at 2× scale. The camera inset measured 32 pt. Ordinary AppKit fullscreen reserved 33 pt. The controller measures the actual gap on entry.

| Window | Native frame | Top gap | Independent check |
| --- | --- | --- | --- |
| Stock NSWindow, controller off | 1512 × 949 pt | 33 pt | Content height 949 pt |
| Stock NSWindow, controller on | 1512 × 982 pt | 0 pt | Content height 982 pt, top stripe visible |
| TextEdit | 1512 × 982 pt | 0 pt | Document visible beside the camera |
| Preview | 1512 × 982 pt | 0 pt | First row of a panel-sized image visible |
| QuickTime Player | 1512 × 982 pt | 0 pt | First row of a panel-sized video visible |
| Visual Studio Code | 1512 × 982 pt | 0 pt | Electron window frame in WindowServer |
| Integrated Preview, Protect controls | 1512 × 982 pt | 0 pt | Content safe-area inset 32 pt |

Each ordinary app entered its own native fullscreen Space with its green button and returned to the exact original window frame on exit. The separate executable in [Verification](../Verification/StockWindow.swift) uses an unmodified NSWindow, no kit and no integration key. It checks AppKit's fullscreen flag, window frame, content bounds, original display frame, scale, camera inset and restored frame. WindowServer checks on the separate application fixture also confirmed camera compatibility scaling was off.

## How the controller works

The controller responds to [Space changes](https://developer.apple.com/documentation/appkit/nsworkspace/activespacedidchangenotification), app activation, display changes, wake and policy changes. It resolves private SkyLight functions on its own connection to WindowServer. A short, bounded series of checks allows AppKit to finish its transition. There is no idle window polling.

1. Match the unmirrored built-in display by identifier, [safe area](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets) and the two regions beside the camera.
2. Find the native fullscreen parent Space (type 4), its single tile (type 5), owner process and matching window. Read only geometry for the specified window. Require an unmodified tile, no existing top reservation, a full-width window aligned to the bottom and a gap consistent with the menu and camera heights.
3. Ask `SLSSpaceSetEdgeReservation` to adjust only the top edge of the parent by the negative measured gap. On this panel the resulting tile runs from y = −33 to y = 982. AppKit applies its usual 33 pt inset and draws the app's own window from y = 0 to y = 982.
4. Clear the hidden menu backdrop for that Space using `SLSTransactionSetMenuBarSystemOverrideAlpha`. Confirm both the tile and the actual window cover the expected rectangles. If the app rejects the new geometry, restore the reservation and stop trying on that Space.
5. When the real menu is shown, restore the normal tile so AppKit places the title bar and traffic lights below the menu. Content can reflow while the controls are visible. Reapply the measured reservation after retraction. The brief visibility override hands control back to macOS after 220 ms or earlier if the pointer leaves.
6. On disable, exclusion or quit, release the owned reservation and restore the backdrop. On restart, reconcile any outstanding records against current Space identifiers, UUIDs, tiles and windows. Discard records for vanished Spaces. A separate record tracks a menu reveal that could outlive the process.

An Accessibility resize alone reported success and left the 33 pt gap intact, including in a run with 64 requests during entry. Changing the proposed content size, forcing a late frame change or removing only the black backdrop also failed to extend a stock window. Display compatibility mode changed the usable panel. None of those techniques is used for sizing.

[Integrated windows](Integration.md) handle their own AppKit tile calculation and toolbar. The controller skips apps that declare that integration to avoid applying the same expansion twice.

## Lifecycle and settings checks

- TextEdit and Preview retained distinct fullscreen Spaces through repeated switches. Closing Preview left TextEdit at full height.
- Choosing **System fullscreen** for TextEdit restored 949 pt. Returning to **Default** restored 982 pt on the same document.
- The global disable shortcut changed the same stock window from 982 to 949 pt and back to 982 pt without changing the Space. Quitting and restarting the controller had the same effect.
- Interrupting a test host without normal cleanup during a reveal left a measurable display visibility override. Restart cleared it, reattached to the same Space and restored full height. Recovery also passed with the bar hidden.
- An authorized test host used the optional fullscreen command on a standard window. With relaunch memory enabled, an app that quit in fullscreen reopened at full height. A normal exit followed immediately by quit left the next window on the desktop.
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

The tests generated motion only while the owned fixture was frontmost. They measured native menu reveal, title-window alpha and Dock geometry. The installed controller initially used normal macOS hover. After the user granted access on macOS 27.3, Diagnostics reported **Allowed**. With the same controller process and a separate stock NSWindow, the menu stayed hidden for 983 ms at rest. A continuous push started revealing it by the 269 ms sample. The real window controls were visible by 416 ms. Moving away restored the 982 pt frame. These measurements supplement the earlier tests with an authorized test host.

The cross-app filter sees mouse movement only while a managed app is in front. It withholds motion up to four points from the edge to prevent the earlier macOS hover. Only the outermost point participates in the push. On a successful delayed push, it delivers the final held mouse move once through the session event stream. This allows the menu and AppKit's detached window controls to stay visible if the pointer stops just before the timer expires. It checks the original position, foreground process, display, Space, tile and window before delivery. No movement is invented. The zero-delay setting passes the original event directly through.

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

The Dock and top edge agreed on the paired motions. Screenshots showed the actual menu, title and traffic lights above Preview and the SwiftUI sidebar. The exact visible timing also depends on event coalescing and Apple's animation. These tests cannot establish identical timing for every mouse, trackpad, system build, drag or multi-monitor arrangement.

## Repeat the checks

Build and run the commands in the [README](../README.md). The system script runs one stock executable against the live controller. The second hardware script invokes the embedded Preview for a baseline and four integrated cycles including an initially excluded window. Both scripts fail on unexpected geometry or restoration.

Check the pointer after granting Accessibility to the installed controller. Open a normal document in TextEdit, enter fullscreen, park the cursor at the top, push farther, move away and repeat at the Dock. Check the real window controls with a short push that ends just before the timer. Try the delay slider, then restore Match Dock. In Applications select System fullscreen for TextEdit and repeat the test. The menu should resume its normal behavior. Return to Default and confirm the content reaches the top again.

External display and Split View exclusions have automated geometry tests. Physical multi-display, live tiling, login after a real sign-in and other macOS builds remain unverified. The system login item was left off.
