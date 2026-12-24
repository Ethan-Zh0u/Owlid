<div align="center">
  <img src="assets/README-icon.png" alt="Owlid icon" width="128">
  <h1>Owlid</h1>
  <p>A focused macOS utility for closed-lid control, temperature curves, and coordinated fan control on Apple silicon MacBook Pro.</p>
  <p>
    <a href="https://github.com/Ethan-Zh0u/Owlid/actions/workflows/macos.yml"><img src="https://img.shields.io/github/actions/workflow/status/Ethan-Zh0u/Owlid/macos.yml?style=for-the-badge&label=build" alt="Build status"></a>
    <a href="https://github.com/Ethan-Zh0u/Owlid/releases"><img src="https://img.shields.io/github/v/release/Ethan-Zh0u/Owlid?style=for-the-badge&label=version" alt="Latest release"></a>
    <img src="https://img.shields.io/badge/Language-EN_%2F_%E4%B8%AD%E6%96%87-6b6157?style=for-the-badge" alt="English and Simplified Chinese">
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--or--later-4f6d5a?style=for-the-badge" alt="GPL-2.0-or-later"></a>
  </p>
  <p>
    <a href="#features">Features</a> ·
    <a href="#build-and-run">Build and run</a> ·
    <a href="#how-it-works">How it works</a> ·
    <a href="#safety-and-limitations">Safety and limitations</a> ·
    <a href="#license">License</a>
  </p>
</div>

<hr>

![Owlid closed-lid control](assets/marketing/hero.png)

Owlid keeps the MacBook useful with the lid closed while giving you a clear, shared fan curve for both fans. Open the lid and macOS can resume its own thermal control. Close the lid and Owlid applies the saved curve automatically.

## Features

![Owlid fan curve editor](assets/marketing/fan-curve.png)

- Closed-lid control for Apple silicon MacBook Pro
- A single temperature curve shared by both fans
- Direct curve editing by dragging points on the chart
- Per-fan hardware limits applied automatically by the controller
- CPU maximum, CPU average, GPU maximum, or an individual sensor as the control source
- System automatic control while open and curve-based control while closed
- Menu bar readings for temperature and fan speed
- Closed-lid wake, brightness, and glass effects in one settings window
- Automatic saving with validation, undo, and recovery when a fan state changes
- Touch ID support through the macOS authorization dialog when available

![Owlid closed-lid fan control](assets/marketing/lid-control.png)

## Build and run

Owlid is a native Swift and AppKit application. It needs the Xcode Command Line Tools and a Mac with Apple silicon.

```sh
./build.sh
open "dist/Owlid.app"
```

The build creates an ad hoc signed application in `dist/Owlid.app`. It does not install external packages. The app is currently distributed as an unnotarized build.

## Tests

Run the full test entry point from the repository root.

```sh
./test.sh
```

For CI and Macs without fan hardware, use the dual-fan mock controller.

```sh
./test.sh --mock
```

Package verification checks the extracted app, ad hoc signature, architecture, resources, helper arguments, configuration validation, and SHA-256 output.

```sh
./Tools/verify-package.sh
```

The hardware test record is available in [TESTING.md](TESTING.md).

## How it works

### Open lid and closed lid behavior

With **Closed-lid curve control** enabled, Owlid follows this sequence.

- **Open lid** uses macOS system thermal control. Owlid keeps the saved curve ready without applying it.
- **Closed lid** enables the selected preset and computes one target RPM from the selected temperature source.
- Each fan receives that target within its own hardware range, so the displayed RPM can differ between the two fans.

Disable the option when the same Owlid curve should control the fans in both lid states. Fan control and closed-lid wake are independent settings.

### Fan curves

Choose **Temperature curve** or **Fixed speed**. A curve must contain at least two points. Temperature increases from left to right, and target speed cannot decrease as temperature rises. The chart extends its temperature range when a reading exceeds the usual 110°C view.

Drag a point to change its temperature and target RPM. Changes save automatically after the gesture ends. Text fields remain available for precise input. Right-click a point to insert or remove a node. The editor prevents points from crossing and keeps RPM within the selected fan's hardware limits.

The same curve drives both fans. Owlid calculates one target and clamps it independently for each fan. This keeps the user-facing logic unified while respecting different hardware ranges.

### Fan state and recovery

Owlid starts in monitoring mode. Select **Custom control** to enable fan writes. Select **System automatic** to return control to macOS while keeping the saved preset.

If another fan utility is active, or if the controller cannot read a complete fan state, Owlid pauses writes and explains the detected condition. If a fan remains in manual mode, the app offers a recovery action to restore system automatic control. Owlid rechecks the state before applying a preset again.

During normal exit, sleep, an abnormal reading, or a persistent zero-RPM reading, Owlid attempts to restore system control. If the process is force-terminated or the hardware rejects a request, macOS and the hardware firmware determine the final state.

### Closed-lid tools

- **Keep awake with lid closed** keeps the Mac running on power or battery. Close the setting before putting the Mac in a bag.
- **Set internal display brightness to 0** takes effect while closed-lid wake is active and attempts to restore the previous brightness after opening.
- **Lid glass** follows the lid angle and gradually blurs the internal display. It uses a private macOS layer interface and does not request Screen Recording permission.
- **Menu bar display** lets you choose the temperature source, fan readings, temperature unit, and whether units are shown.

Closed-lid wake calls `pmset -a disablesleep`, so the setting remains active after Owlid exits until you turn it off. When only the internal display is online, Owlid also requests that display idle sleep stays blocked. External displays keep their own idle-sleep behavior. macOS can still lower brightness or disable the internal display. If the previous brightness is not restored after opening, use the brightness keys.

Lid glass starts calculating from 120 degrees. It waits for more than 8 degrees of movement from the last stable position before showing the effect. The area near the hinge stays clearer and the bottom 10 percent remains clear. When the lid stays above 20 degrees for about 0.7 seconds, the effect fades out and the current position becomes the next starting point. A confirmed closed lid or an angle of 3 degrees or less removes the effect immediately. Opening to 6 degrees or more resumes tracking.

## Configuration and permissions

Configuration lives in `~/Library/Application Support/LidControl/`. On first use, Owlid imports compatible presets from `~/.config/fancontrol/` and then maintains its own files.

Fan writes use the restricted helper path `/Library/PrivilegedHelperTools/io.github.gmaxio.fancontrol.smc`, adapted from the upstream FanControl project. Monitoring works without installing the helper. The one-time authorization flow installs only this component and preserves the current macOS sleep settings. Touch ID is handled by macOS. Owlid never reads or stores the administrator password.

## Safety and limitations

- A CPU or GPU group maximum of 95°C raises an Owlid-controlled target to the relevant fan limit.
- A fan that has been confirmed at 0 RPM for at least 10 seconds pauses custom control and starts the system-control recovery path.
- A fan controlled by macOS may legitimately report 0 RPM while the lid is open.
- A crashed or force-terminated process cannot guarantee a hand-back to macOS. The next launch checks the state before writing again.
- Undocumented SMC keys vary by Mac model. Hardware or firmware can reject a request.
- Run one fan utility at a time and watch the live temperature and RPM readings the first time you enable custom control.

## Supported environment

- Apple silicon MacBook Pro with readable fan sensors
- macOS 13 or later
- Fan control is exposed only after the hardware is identified as a supported MacBook Pro

CPU maximum and average values are calculated from available `Tp` and `Te` sensors. GPU maximum uses the `Tg` group. These are summaries of readable sensors and may map differently from other monitoring tools. Fan labels follow the upstream two-fan identifiers `0` and `1`. Unknown sensors are shown by their SMC key.

## Open-source components

Owlid is adapted from [gmaxio/FanControl](https://github.com/gmaxio/fancontrol/tree/6f2c195fa991b189311de7d787b2d5ee66e29ea5). Lid-angle reading and mapping are adapted from [ClamShell](https://github.com/nthanhtin/ClamShell/tree/976f8999d7013792dd1aeb9280aca8c92424234). The progressive glass layer is adapted from [SideEye](https://github.com/ishmael07/SideEye/tree/e82605ded630ae5453cfaa0bd43f86c97efd9cdd). License notices are collected in [NOTICE](NOTICE).

## License

Owlid is distributed under the [GNU General Public License v2.0 or later](LICENSE).
