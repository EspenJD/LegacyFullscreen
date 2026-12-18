# Native fullscreen verification

## What was measured

Tested on 2026-12-18 with macOS 27.3 (26C60), Apple silicon, one notched built-in panel and the Dock at the bottom. The logical frame was 1512 × 982 pt at 2× scale. The camera inset was 32 pt. AppKit reserved 33 pt in ordinary fullscreen. Use the actual frame difference for layout and the camera inset for controls.

| Test | Content size | Top gap | Control inset in Preview |
| --- | --- | --- | --- |
| Plain NSWindow | 1512 × 949 pt | 33 pt | 0 pt |
| Behind camera | 1512 × 982 pt | 0 pt | 0 pt |
| Protect controls | 1512 × 982 pt | 0 pt | 32 pt |
| System fullscreen | 1512 × 949 pt | 33 pt | 0 pt |

The green button entered a fullscreen Space with a single tile. Both Space and tile covered the panel in every case. In the integrated case the actual AppKit content view filled the panel too. A screenshot of the top edge showed the calibration ruler's first row. The display was outside safe-aperture compatibility mode. Exiting restored the exact pre-entry frame.

The controller and Preview ran as separate processes. A global shortcut changed the live Preview frame from 982 to 949 pt and back without changing the Space identifier. Quitting the controller and relaunching it had the same effect. The built-in test window and the controller's SwiftUI Settings window both passed fullscreen restoration across launches. Tests covered both native window animation preferences. AppKit still owns the Space transition.

## Why an app has to participate

Apple describes the default safe-area behavior in [NSScreen.safeAreaInsets](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets). On this build AppKit decides whether to reserve menu space inside the window's process. Its fullscreen content controller asks the Space for the notch frame. The visible tile calculation then removes the revealed menu height.

I tested these requests against a plain window owned by the test app.

- Accessibility reported a successful size change, but the measured frame never grew. Position was read-only. In a separate run, 64 size requests during the native transition also left the gap intact.
- A proposed content size from the public window delegate and a late frame change were constrained to the same smaller rectangle.
- The WindowServer tile already covered the whole display. Requests to enlarge it or change its safe-aperture reveal produced no extra content.
- Clearing the black backdrop alone exposed no additional app pixels.

The kit instead lets the window itself return the complete eligible tile. It uses a normal subclass override of the private AppKit selector `_visibleTileFrameForFullScreen`. The header declares an existing method. It installs no category implementation, method replacements or hooks in other processes. SkyLight controls the hidden backdrop and the menu reveal on the active display. Activation is limited to a key integrated fullscreen window in a single tile. The app uses no mirror display, borderless substitute, pixel stretching or event redirection.

The working path for another app starts in its [window creation code](Integration.md). An OS interface that lets the owner opt into a full tile across processes would also change what a standalone controller can do. This build found no general external control that achieves it.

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

The tests posted motion only while the owned fixture was frontmost. They measured native menu reveal, title-window alpha, and the Dock window. The shipped app does not post input.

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

Build and run the commands in the [README](../README.md). The hardware script invokes the app's embedded Preview. It uses one ordinary window and four integrated cycles including an initially excluded window. It fails on unexpected geometry or restoration.

Check the pointer manually after the script. Park the cursor at the top, push farther, move away and repeat at the Dock. Try the delay slider, then restore Match Dock. Use Applications to select System fullscreen for Preview and repeat the test. The menu should resume its normal behavior. Leaving fullscreen should restore the earlier frame.

External display and Split View exclusions have automated geometry tests. Physical multi-display, live tiling, login after a real sign-in and other macOS builds remain unverified. The system login item was left off.
