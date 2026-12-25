<div align="center">
  <img src="Artwork/Owlid.png" alt="Owlid owl icon" width="112">
  <h1>Owlid</h1>
  <p>A macOS utility for closed-lid control and coordinated fan control on Apple silicon MacBooks.</p>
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

![Owlid closed-lid control](assets/marketing/hero.png)

Owlid keeps an Apple silicon MacBook useful with the lid closed. On supported MacBook Pro models, it can apply one temperature curve to both fans with the lid open or closed. Choose **System automatic** to return control to macOS.

## Features

- Closed-lid wake with optional display brightness and lid-glass effects
- One fan curve shared by both fans, with hardware limits applied automatically
- Drag-to-edit temperature curves and fixed-speed control
- CPU, GPU, or individual sensor as the control source
- Automatic saving, validation, undo, and recovery when fan state changes
- Menu bar display choices for temperature, fan speed, or the Owlid wordmark
- English and Simplified Chinese interface
- Touch ID support through the native macOS authorization dialog when available

![Owlid menu bar controls](assets/marketing/lid-control.png)

![Owlid fan curve controls](assets/marketing/fan-curve.png)

## Supported hardware

| MacBook model | Closed-lid control | Fan control |
| --- | --- | --- |
| MacBook Pro | Available on supported Apple silicon models | Available when fan sensors are supported |
| MacBook Air | Available | Not exposed |
| MacBook Neo | Available | Not exposed |

Fan control is intentionally hidden when Owlid cannot identify supported fan hardware. Air and Neo still offer read-only temperature monitoring and the Owlid wordmark in the menu bar. Pro models can choose the combined temperature and fan-speed display, either reading alone, or the Owlid wordmark.

## Install

### Download the app

Download the latest [DMG release](https://github.com/Ethan-Zh0u/Owlid/releases), open it, and drag `Owlid.app` to Applications. The release build does not require Xcode or Xcode Command Line Tools. A ZIP package is also available on the same release page.

The app is ad hoc signed and unnotarized, so macOS may ask you to approve it on first launch. Fan control may request one-time administrator approval to install its restricted helper.

**General → Launch at login** registers Owlid directly with macOS. Open the updated app from Applications to migrate an enabled login item that previously appeared as `open`.

### Build from source

Owlid is a native Swift and AppKit application. Building from source requires Xcode Command Line Tools, macOS 13 or later, and an Apple silicon Mac.

```sh
./build.sh
open "dist/Owlid.app"
```

The build creates the application in `dist/Owlid.app`.

## Lid behavior

When **Custom control** is enabled, Owlid applies the selected fan control in both lid states:

| State | Fan control |
| --- | --- |
| Lid open | Owlid applies the selected curve or fixed speed. |
| Lid closed | Owlid applies the selected curve or fixed speed. |

Choose **System automatic** when macOS should control the fans. Closed-lid wake and fan control are separate settings.

The same target is sent to both fans, then limited independently by each fan's hardware range. Their reported RPM can therefore differ.

Owlid follows the selected curve until the highest reported CPU or GPU temperature reaches 100°C. At that point, it requests each fan's maximum speed as a last-resort software response. macOS and the Mac firmware remain the primary thermal safeguards.

## Fan control

Choose **Temperature curve** or **Fixed speed**. Drag a point on the chart to edit it. Changes are saved after the gesture ends. Text fields remain available for precise values, and right-clicking can insert or remove a node.

Owlid starts in monitoring mode. Choose **Custom control** before enabling fan writes. Choose **System automatic** to return control to macOS while keeping the saved preset.

If another fan utility is active, a complete fan state cannot be read, or a fan remains at 0 RPM for at least 10 seconds, Owlid pauses writes and starts its recovery path. A force-terminated process cannot guarantee an immediate hand-back, so the next launch checks the state before writing again.

## Closed-lid tools

- **Keep awake with lid closed** prevents sleep while the setting is enabled. Turn it off before putting the Mac in a bag.
- **Set internal display brightness to 0** applies while closed-lid wake is active and attempts to restore the previous brightness after opening.
- **Lid glass** follows the lid angle and gradually blurs the internal display without requesting Screen Recording permission.

Closed-lid wake uses `pmset -a disablesleep` and remains active after Owlid exits until you turn it off. External displays keep their own idle-sleep behavior.

## Safety

- Run one fan utility at a time.
- Watch temperature and RPM readings the first time you enable custom control.
- Owlid follows the selected curve until a CPU or GPU group maximum reaches 100°C. It then requests each fan's maximum speed as a last-resort software response.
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
