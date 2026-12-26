# Night Depth

Night Depth uses the iPhone's LiDAR Scanner to show what's in front of you in the dark. It draws the shape of things, not their color or printed detail.

It needs an iPhone Pro or Pro Max (12 Pro or newer) with iOS 17 or later.

## Install it from Windows

Only a Mac can build iPhone apps, so GitHub builds this one on its Macs for you. You need a free GitHub account, a USB cable, and an Apple ID.

1. On GitHub, create a new repository. Public repositories build for free. Private ones use your monthly allowance.
2. Unzip this project. Choose **uploading an existing file** on the new repository's page, drag in everything inside the `NightDepth` folder (including the `.github` folder), and commit.
3. Open the **Actions** tab and wait for **Build iPhone app** to finish. Open that run, download **NightDepth** from the bottom of the page, and unzip it to get `NightDepth.ipa`.
4. Install [Sideloadly](https://sideloadly.io) on your PC. Connect your iPhone, drag in `NightDepth.ipa`, enter your Apple ID, and select **Start**.
5. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode** and restart. Then go to **Settings > General > VPN & Device Management** and trust your Apple ID.

With a free Apple ID the app stops opening after 7 days. Repeat step 4 to renew it. A paid Apple Developer account lasts a year.

## Install it from a Mac

Open `NightDepth.xcodeproj` in Xcode. Under **Signing & Capabilities**, pick your team and change the bundle identifier to something unique. Connect the iPhone and select **Run**.

## Controls

- **Green, White, Red:** night vision looks. Red also turns every control red, to help your eyes stay adjusted to the dark.
- **Distance:** colors things by how far away they are, from warm (near) to deep blue (far).
- **Lines:** glowing outlines, plus a line for every 25 cm of distance.
- **Range:** how far the picture reaches. Lower it to make nearby things stand out.
- **Camera:** mixes in the normal camera, which adds detail when there's a little light.
- **Buzz:** vibrates faster as something ahead gets closer than about 1.2 m (4 ft).
- **Round button:** saves the whole picture to Photos.
- **Adjust** (the sliders button, top left): five sliders for smoothness, shadows, outlines, brightness, and color. 50 is the standard look, and **Reset** puts them all back.
- **Tap** the picture to hide or show the controls. **Pinch** to zoom. **Double-tap**, or use the corner button, to switch between a full screen and the whole picture.

## Limits

- The scanner reaches about 5 m (16 ft). Past that, the picture goes dark or becomes unreliable.
- Glass, mirrors, and shiny or very dark surfaces can be invisible or show at the wrong distance.
- Thin objects, stairs, and drop-offs can be missed. Don't rely on the app to walk, climb, or drive in the dark.

## Code

- `DepthCamera.swift` runs the LiDAR camera and measures distances.
- `DemoRoom.swift` is a made-up room for the simulator, used for the cloud build's screenshots.
- `Shaders.swift` cleans up the depth and draws each look on the GPU.
- `NightRenderer.swift` sends frames to the GPU and makes saved pictures.
- `Tuning.swift` holds the Adjust sliders' values.
- `NightModel.swift` holds the settings, buzz, and saving.
- `ContentView.swift` is the screen.
