# Building Lyra Glass

Lyra Glass builds on a Mac with Apple silicon and macOS 26 or later.

## 1. Install the tools

Install Xcode, open it once, and make it the one your Mac builds with. The
command line tools alone can't build Lyra Glass:

```bash
sudo xcode-select --switch /Applications/Xcode.app
```

Then install the rest with Homebrew:

```bash
brew install cmake ninja pkg-config fftw onnxruntime qt
```

The interface is SwiftUI and Metal. The radio engine shared with Lyra still
uses Qt's Core and Gui libraries, version 6.11 or later, so the build needs `qt`.

## 2. Build the WDSP library

```bash
tools/build_wdsp_macos.sh
```

This fetches WDSP 2.11 from the TAPR `OpenHPSDR-wdsp` repository, checks that
it is the exact commit Lyra expects, and builds `build/_native/libwdsp.dylib`.
Set `WDSP_UPSTREAM` to another clone's URL or path to fetch it from there.

Run the script again whenever `third_party/wdsp_posix/` changes, because
those files go into the library. Then build the app again, as in step 3.

## 3. Build the app

```bash
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/qt -DLYRA_GLASS=ON
```

```bash
cmake --build build --target lyra_glass -j8
```

The result is `build/Lyra Glass.app`. The build also makes `lyra.app` in the same
folder. You don't need it.

### The Deep CW model

The build puts the Deep CW model from `third_party/deepcw/` into the app. It
has its own license (AGPL 3.0), which goes in beside it. To use another copy
of the model, add `-DLYRA_DEEPCW_MODEL_DIR=/path/to/the/folder` to the first
command in this step.

## 4. First launch

- The first launch works out the fastest signal processing for your Mac. It
  took 3.5 minutes on an M5 and 13 minutes on a slower test Mac. Later
  launches skip it.
- macOS asks for access to your **local network**. Allow it: Lyra Glass finds
  the radio by a broadcast on that network.
- Transmit is always off when Lyra Glass starts.

## 5. Make a copy that runs on another Mac (optional)

The app from step 3 uses the libraries Homebrew installed, so it runs only on
a Mac that has them. This puts them inside the app and signs it again:

```bash
BUNDLE_ID=com.n9bc.lyra-glass tools/package_macos.sh "build/Lyra Glass.app"
```

The signature is ad hoc by default. Set `SIGN_ID` to your own Developer ID to
sign it for other people. The script does not notarize the app.
