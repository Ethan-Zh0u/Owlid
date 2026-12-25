<div align="center">
  <img src="assets/marketing/owlid-0.7.8.png" alt="Owlid app icon" width="112" height="112">
  <h1>Owlid</h1>
  <p>Keep your MacBook awake with the lid closed, monitor temperatures, and tune both fans.</p>
  <p><strong><a href="https://github.com/Ethan-Zh0u/Owlid/releases/download/v0.7.8/Owlid-0.7.8.dmg">Download Owlid 0.7.8 for Mac</a></strong> · <a href="https://github.com/Ethan-Zh0u/Owlid/releases/latest">Release notes and ZIP</a></p>
  <p>
    <a href="https://github.com/Ethan-Zh0u/Owlid/actions/workflows/macos.yml"><img src="https://img.shields.io/github/actions/workflow/status/Ethan-Zh0u/Owlid/macos.yml?style=for-the-badge&label=build" alt="Build status"></a>
    <a href="https://github.com/Ethan-Zh0u/Owlid/releases"><img src="https://img.shields.io/github/v/release/Ethan-Zh0u/Owlid?style=for-the-badge&label=version" alt="Latest release"></a>
    <img src="https://img.shields.io/badge/Language-EN_%2F_ZH-6b6157?style=for-the-badge" alt="English and Simplified Chinese">
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--or--later-4f6d5a?style=for-the-badge" alt="GPL-2.0-or-later"></a>
  </p>
  <p>
    <a href="#features">Features</a> ·
    <a href="#supported-hardware">Supported hardware</a> ·
    <a href="#install">Install</a> ·
    <a href="#lid-behavior">Lid behavior</a> ·
    <a href="#safety">Safety</a> ·
    <a href="#license">License</a>
  </p>
</div>

![Owlid 0.7.8 lid controls and live temperature and fan readings](assets/marketing/overview-0.7.8.jpg)

On supported MacBook Pro models, choose **Custom control** to apply one fan curve or fixed speed with the lid open or closed. The **Keep awake with lid closed** switch works independently. Choose **System automatic** to return fan control to macOS.

## Features

- Closed-lid wake with optional display brightness and lid-glass effects
- One fan curve shared by both fans, with hardware limits applied automatically
- Drag-to-edit temperature curves and fixed-speed control
- CPU, GPU, or individual sensor as the control source
- Automatic saving, validation, undo, and recovery when fan state changes
- Menu bar display choices for temperature, fan speed, or the Owlid wordmark
- English and Simplified Chinese interface
- Touch ID support through the native macOS authorization dialog when available

### Quick menu and menu bar

Switch between automatic and custom control from the quick menu. In **Menu bar**, choose which temperature and fan speed to display.

![Owlid quick menu and menu bar settings](assets/marketing/menu-bar-0.7.8.jpg)

## Supported hardware

| MacBook model | Closed-lid control | Fan control |
| --- | --- | --- |
| MacBook Pro | Available on supported Apple silicon models | Available when fan sensors are supported |
| MacBook Air | Available | Not exposed |
| MacBook Neo | Available | Not exposed |

Fan control is intentionally hidden when Owlid cannot identify supported fan hardware. Air and Neo still offer read-only temperature monitoring and the Owlid wordmark in the menu bar. Pro models can choose the combined temperature and fan-speed display, either reading alone, or the Owlid wordmark.

## Install

### Download the app

Download the DMG from the [latest release](https://github.com/Ethan-Zh0u/Owlid/releases/latest), open it, and drag `Owlid.app` to Applications. The release build requires macOS 13 or later on an Apple silicon MacBook. A ZIP package is also available on the same release page.

The app is ad hoc signed and unnotarized, so macOS may ask you to approve it on first launch. Fan control may request one-time administrator approval to install its restricted helper.

**General → Launch at login** starts Owlid in the background. Open the updated app from Applications once to migrate an enabled login item from `open` to **Owlid**.

### Build from source

Owlid is a native Swift and AppKit application. Building from source requires Xcode Command Line Tools, macOS 13 or later, and an Apple silicon Mac.

```sh
./build.sh
open "dist/Owlid.app"
```

The build creates the application in `dist/Owlid.app`.

## Lid behavior

Closing or opening the lid keeps the selected fan mode active while the Mac is awake. To keep the Mac running after you close it, turn on **Keep awake with lid closed**.

The same target is sent to both fans, then limited independently by each fan's hardware range. Their reported RPM can therefore differ.

## Fan control

Owlid starts in monitoring mode. Select **Custom control** to start adjusting the fans. **System automatic** returns control to macOS and keeps your saved preset.

Choose **Temperature curve** or **Fixed speed**. Drag a point on the chart to edit it. Changes are saved after the gesture ends. Text fields remain available for precise values, and right-clicking can insert or remove a node.

![Custom curve with the lid open or closed, targeting 3500 RPM at a CPU average of 65°C](assets/marketing/curve-0.7.8.png)

The screenshots use simulated readings and an example preset named **Studio**.

If another fan utility is active, a complete fan state cannot be read, or a fan remains at 0 RPM for at least 10 seconds, Owlid pauses writes and starts its recovery path. A force-terminated process cannot guarantee an immediate hand-back, so the next launch checks the state before writing again.

## Closed-lid tools

- **Keep awake with lid closed** prevents sleep while the setting is enabled. Turn it off before putting the Mac in a bag.
- **Set internal display brightness to 0** applies while closed-lid wake is active and attempts to restore the previous brightness after opening.
- **Lid glass** follows the lid angle and gradually blurs the internal display without requesting Screen Recording permission.

Closed-lid wake uses `pmset -a disablesleep` and remains active after Owlid exits until you turn it off. External displays keep their own idle-sleep behavior.

## Safety

- Run one fan utility at a time.
- Watch temperature and RPM readings the first time you enable custom control.
- At a CPU or GPU peak of 100°C, Owlid overrides the curve or fixed speed and requests each fan's maximum speed. Below 100°C, the selected setting takes over again. This threshold is an Owlid software policy. macOS and firmware provide the primary thermal safeguards.
- Undocumented SMC keys vary by Mac model, and hardware or firmware can reject a request.
- Owlid never reads or stores an administrator password. The native macOS authorization flow can use Touch ID and keeps the password fallback provided by macOS.

## Build and test

```sh
./test.sh
./test.sh --mock
./Tools/verify-package.sh
```

The mock controller supports CI and Macs without fan hardware. Hardware test results are recorded in [TESTING.md](TESTING.md).

## Open-source components

Owlid includes adaptations from [FanControl](https://github.com/gmaxio/fancontrol/tree/6f2c195fa991b189311de7d787b2d5ee66e29ea5), [ClamShell](https://github.com/nthanhtin/ClamShell/tree/976f8999d7013792dd1aeb9280aca8c92424234), and [SideEye](https://github.com/ishmael07/SideEye/tree/e82605ded630ae5453cfaa0bd43f86c97efd9cdd). License notices are collected in [NOTICE](NOTICE).

## License

Owlid is distributed under the [GNU General Public License v2.0 or later](LICENSE).
