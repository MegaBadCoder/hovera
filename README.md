# Hovera

Floating virtual monitors for RayNeo and VITURE AR glasses on macOS.

Hovera creates several virtual displays and keeps them anchored as you turn your head. Look left for mail, straight ahead for code, right for the browser. The cursor moves between screens using your head direction; this is not eye tracking.

[Русская версия](README.ru.md)

> Independent project, not affiliated with RayNeo, TCL or VITURE. The installed application is named **Hovera.app**.

## Demo

https://github.com/user-attachments/assets/7d449022-eced-481d-9bd0-7422d0288ef4

The 1:56 demo shows the view rendered for the glasses. [Download the MP4 (13.5 MB)](https://github.com/MegaBadCoder/hovera/releases/download/v0.3.0/Hovera-demo-720p.mp4).

## Features

- 2–4 virtual monitors placed around your head. RayNeo uses its USB IMU; VITURE Luma Ultra uses the official VITURE SDK.
- Independent rotational reprojection refreshes the view using the latest head pose while the scene or captured desktop is still being updated.
- Up to 120 Hz output on both supported glasses families, using the display modes offered by macOS.
- Stillness-only stabilization, Adaptive VSync and experimental scanout compensation; see [Stabilization](#stabilization).
- The cursor jumps to the screen you look at, including your MacBook's built-in display.
- Gather the screens in front of you, blank the MacBook display and keep the cursor out, or make the screen under your gaze the primary display for the menu bar, Dock and new windows.
- Move screens with ⌃⌥ + mouse drag; resize them and move them closer or further away.
- A compass (the glasses' magnetometer) keeps "forward" from drifting. It remembers the field separately for each gaze direction, so its orientation-dependent error does not push screens around.
- A compass indicator in the menu bar shows tracking state and changed magnetic fields; calibration and camera status appear in the app menu.
- Horizon grid and manual view calibration.
- Set the scale of each monitor under Screens → Resolution & Scale. The default is 1920×1080 at 100%. HiDPI options let you enlarge the interface while keeping the panel in place. [Modes and limitations (Russian)](docs/tasks/preview-screen-resolution.md).
- Screens pinned to the wall using the MacBook camera: Hovera learns the shape of the glasses on your face once (menu "Learn the glasses shape", turn your head for 20 seconds), then finds them in each frame and moves the picture with your head. Face points come from the MediaPipe face landmark model converted to CoreML; head rotation comes from the gyroscope, so tracking holds even where the face is no longer visible. Menu items "Head position from the glasses" and "Guided camera calibration".
- Background motion detection checks whether the MacBook camera moved before applying camera-based position and heading corrections; it can be toggled in the Camera menu.
- Adjustable picture stabilization (off, weak, medium or strong).
- Interface in English or Russian: menu → Settings → Русский / English. The choice applies at once and is remembered; the macOS permission dialogs follow the system language.

## Requirements

- macOS 15 or later.
- Apple Silicon Mac.
- RayNeo Air-series glasses (USB `1bbb:af50`) or VITURE Luma Ultra (`35ca:1104`). Other VITURE models are not validated by this integration.
- Xcode 16 / Swift 6 toolchain to build.

## VITURE Luma Ultra

Virtual monitors run at 120 Hz. The official SDK supplies head tracking and, where supported by the SDK and firmware, automatic lens tint switching when looking at a physical monitor. See the [setup and hardware verification guide (Russian)](docs/viture.md).

## Download

[Download Hovera 0.4.3 for Apple Silicon](https://github.com/MegaBadCoder/hovera/releases/download/v0.4.3/Hovera-0.4.3-macOS-arm64.zip) · [Release notes and SHA-256](https://github.com/MegaBadCoder/hovera/releases/tag/v0.4.3)

Quit any running copy of Hovera, Hovera Preview, RayDesk or SpaceWalker. Unzip the archive, move `Hovera.app` to Applications and open it. The VITURE libraries are included. If you used Preview, grant permissions separately to Hovera from its menu bar icon.

The app is not notarized yet. If macOS blocks the first launch, open it once, then use System Settings → Privacy & Security → "Open Anyway".

## Build and run

```bash
./build.sh
open /Applications/Hovera.app
```

Choose **Allow Screen Recording…** in the glasses menu to show virtual panels. For screen dragging and cursor control, choose **Allow mouse control…** and enable Accessibility. **Camera** access is needed for the optional camera tracking features. Log: `~/Library/Logs/RayDesk.log`. Tests: `swift test`.

Building VITURE support requires the macOS arm64 XR Glasses SDK from the [official developer portal](https://www.viture.com/developer). Put `libglasses.dylib` and `libcarina_vio.dylib` in `Vendor/viture/aarch64`, or set `VITURE_SDK_DIR` to their directory before running `build.sh`. The SDK binaries are not stored in Git. See [VITURE setup](docs/viture.md).

Close SpaceWalker and other applications using the glasses tracker before running Hovera.

The build is signed with your first "Apple Development" identity if you have one, otherwise ad hoc. An unsigned or ad-hoc build loses the Screen Recording permission after every rebuild.

The script verifies the signature before swapping apps and keeps the previous version alongside the new one with a `.previous.<timestamp>` suffix. For hardware testing, run `HOVERA_PREVIEW=1 ./build.sh`. The separate `/Applications/Hovera Preview.app` has its own macOS permissions. Quit Hovera before launching Preview.

### If the glasses are connected but panels are missing

Open the app menu to see whether Hovera is waiting for the display, tracking data, panel capture or frame presentation. Check Screen Recording access and both SDK libraries for [VITURE](docs/viture.md). macOS can detect the display even if the tracking SDK fails to start.

If the connection drops, Hovera uncovers the MacBook display and suspends gaze-based cursor movement. A sustained disconnect releases virtual displays. Hovera restores panel geometry on reconnection, though macOS may move application windows. Look for `session`, `RayNeo:` and `VITURE:` in the log. The previous log is kept as `RayDesk.log.1`.

## Controls

All shortcuts are ⌃⌥ (Control + Option) + key and work from any app.

- `R` — "forward" becomes where you look.
- `Space` — pick the screen under your gaze, it immediately centres on your gaze, then press again to place it where you look: aim and pick, move your gaze, press again. `G` — grab / release a screen without moving it.
- `⇧M` — move mode: `←` / `→` / `↑` / `↓` move the selected screen horizontally and vertically, `⇧↑` / `⇧↓` — closer and further.
- `↑` / `↓` — closer / further; `=` / `-` — bigger / smaller; `⇧↑` / `⇧↓` — tilt the screen back / forward (5° steps, up to 60°).
- `A` — arrange screens around the monitor you look at. If it covers the grid centre, it aligns with the grid axes. Otherwise it stays in place. All panels keep their sizes. Choose the joining style in the Screen joining menu.
- Drag a panel within 3° of each axis to snap it to the unoccupied grid centre. Snapping uses your head position at the time of placement.
- `⇧,` / `⇧.` — rotate the screen you look at counterclockwise / clockwise around its centre in 1° steps. The rectangle and its content rotate together; its centre and plane normal stay fixed.
- `⇧G` — gather the screens in front of you. `⇧B` — blank the MacBook and keep the cursor off it; press again to restore it. `⇧P` — make the screen under your gaze primary, moving the menu bar, Dock and new windows into the glasses; press again to make the MacBook primary.
- `⇧←` / `⇧→` — turn the screen under your gaze by 2°; a joined side monitor swings around the shared edge like on a real stand.
- `⌘↑` / `⌘↓` — tilt all screens together.
- Mouse with ⌃⌥ held — drag a screen: edges and corners snap beside, above, below or diagonally when its centre is within 3° of the target position. Menu → Screen joining lets you disable magnetism and choose a gap of 0, 1, 2, 5, 10, 20 or 50 cm in virtual space. The gap applies on the next snap or arrangement around a screen; settings persist. Scroll — closer / further; with ⌃⌥⇧ held, scroll tilts the screen.
- Menu → "Border around the screens" hides the screen borders, e.g. for films; a screen being dragged still shows its border.
- `D` — horizon grid; `C` — manual grid calibration: `←` / `→` forward, `↑` / `↓` horizon, `,` / `.` roll.
- `J` — force the cursor to where you look.
- `W` — move the active window to the screen you look at (it keeps its place on the screen and shrinks if it does not fit).
- `K` — compass calibration: about 25 s of slowly turning your head in all directions, including tilting to the shoulders.
- `Z`, then click — temporarily enlarge the selected screen 2×, center the clicked point in your view, and face the screen toward your eyes. Other screens are hidden; the enlarged screen stays anchored in space. Press `Z` again to restore the original layout or cancel point selection. The selection click is not sent to the application. Editing the layout ends zoom.
- `S` — look at the first screen and press, then look at the second and press again to swap their places. A thick border marks the first screen. Selecting it again cancels; looking between screens keeps the selection. Windows stay on their displays.
- `Shift+Z` — meditation mode: screens fade out, you float in space with calm generated music (see below).
- `[` / `]` — field of view; `9` / `0` — less / more motion prediction; `H` — hide the picture; `V` — record a video of the glasses to `~/Movies`; `M` — mark “I am looking at the middle screen”: logs how far the world has drifted without resetting anything; `Q` — quit.

## Stabilization

The **Picture** menu keeps these controls separate:

- **Keep screens fixed when turning** enables rotational world lock for RayNeo and VITURE.
- **Picture stabilisation → Off / Weak / Medium / Strong** controls the existing stillness-only filter while world lock is enabled. Selecting a strength disables Adaptive VSync, which bypasses this filter. Turning the filter off preserves world lock and scanout compensation. Without world lock, the same levels control the general orientation filter.
- **Adaptive VSync at rest** changes presentation synchronization according to the stillness detector while preserving predicted micro-rotations. It is an alternative to stillness pose filtering.
- **Scanout compensation** predicts different orientations for the top and bottom of the display. The experimental default is top-to-bottom over one refresh period: 8.33 ms at 120 Hz. Actual optical scanout timing and direction have not been measured. The additional prediction stays within the tracker horizon; a saturated horizon can disable this correction.
- **Stillness threshold** changes the detector tolerance, not the filter strength. The optional sphere indicator shows the actual detector state.

Scanout compensation can be compared on/off in the same session. These controls do not guarantee complete elimination of heartbeat shake. [Scanout in Hovera 0.4.0](docs/releases/0.4.0.md).

## Gyro scale calibration (RayNeo)

Worn on the head, a gyro that under- or over-counts turns by a few percent makes the screens lag behind your head and then slowly swing back into place. Menu → "Calibrate the gyro scale (glasses on the table)": stand the glasses on the table as if worn, press one temple against the edge of the laptop, wait for the status prompt in the menu bar, turn them two full turns and press the temple back against the same edge. The correction is saved. On the author's pair the gyro under-counted by 3.3 %.

## Meditation mode

⌃⌥⇧Z fades the screens out and surrounds you with space: stars, slowly drifting nebulae and a planet below. The sky is drawn procedurally on the GPU and stays put as you turn your head. Press ⌃⌥⇧Z again to get your screens back.

The sound is generated on the fly, no audio files: soft chords without a melody and ocean waves. "Neural effect" (menu → Meditation) adds a gentle 6 Hz pulse to the music volume, similar in spirit to brain.fm; off / low / medium / high. "Breathing" shows a glowing ring in front of you: 4 s inhale, 6 s exhale. The cursor does not follow your gaze while meditating.

## How tracking works

RayNeo:

- Gyroscope integration, tilt corrected by the accelerometer (complementary filter).
- Worn on the head, the gyro's zero point wanders by up to 0.5°/s and jumps when you adjust the glasses. Only an absolute reference can hold "forward", so the compass gently pulls the heading toward the magnetic field.
- The compass is off by up to ~14° when you look to the side. Hovera keeps a separate field reference per 15° gaze sector and compares the compass only with what it saw in the same head orientation.
- Without a compass calibration, the gyro's zero point is learned in moments of stillness.

VITURE Luma Ultra uses callback-delivered poses from the official SDK, with optional extrapolation. Positional 6DoF and gyro fusion are off by default; rotational world lock does not require them. A stale or unstable pose restricts prediction.

Tests replay recorded head motion and check jitter, lag and drift in world axes, alongside CPU/GPU reprojection and menu behavior.

## Recording sensor data

For debugging tracking you can record raw IMU data to `~/Library/Logs/RayDesk-imu` (30-minute files, the last 4 are kept, up to ~300 MB):

```bash
defaults write local.raydesk recordIMU -bool true
```

## Limitations

- Default placement is rotation-only (3DoF). Optional camera-based position estimates and VITURE positional tracking do not establish reliable room-scale tracking. Press ⌃⌥R to recenter if the view shifts.
- Hand-camera features remain experimental and are not required for monitor tracking.
- Uses the private `CGVirtualDisplay` API to create displays.
- Not notarized yet.

## Acknowledgements

Protocol details and ideas came from these open projects:

- [RayNeo-Air-3S-Pro-OpenVR](https://github.com/verncat/RayNeo-Air-3S-Pro-OpenVR)
- [ar-drivers-rs](https://github.com/badicsalex/ar-drivers-rs)
- [XRLinuxDriver](https://github.com/wheaney/XRLinuxDriver) and [Breezy Desktop](https://github.com/wheaney/breezy-desktop)
- [Fusion](https://github.com/xioTechnologies/Fusion)
- [XRealDesk](https://github.com/PlunderStruck/XRealDesk)
- [MediaPipe Face Landmarker](https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker) — face landmark network (Apache 2.0), converted to CoreML by `tools/facemesh-coreml`

## License

[MIT](LICENSE) for the project code. The VITURE runtime libraries are third-party software and are not covered by this project's MIT license.
