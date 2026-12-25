# Owlid hardware acceptance and release checks

## Build and regression

Run these checks in a graphical login session on an Apple silicon Mac. Run them as a regular user. The test program does not write to real fans.

```sh
./build.sh
./Tools/verify-package.sh
./test.sh --mock
./test.sh --mock-air
./test.sh
```

The first four commands are suitable for GitHub Actions. The final command runs on a MacBook Pro with two readable fans and a readable CPU temperature. It reads the real hardware and then uses simulated registers for write paths. Test files and screenshots go into `.build`. Package verification creates `dist/SHA256SUMS.txt`.

The mock suite covers the following cases.

- Importing an older preset with two points on one side and five on the other, while keeping five points in the unified editor. A user-saved two-point curve stays two points.
- Text entry, dragging, fixed-speed round trips, undo, legacy backup, concurrent edits, and Celsius/Fahrenheit changes. System automatic mode saves presets without taking over the fans.
- One shared target with independent hardware limits. The suite covers foreign manual mode, delayed controller reads, one-sided write failure, timeouts, sustained zero RPM, sensor loss, curve control at 99°C, and last-resort full speed at 100°C. It does not intentionally stall or overheat hardware.
- Unknown lid state, an offline internal display, an external display, brightness write failure, reconnection, handing control back before sleep, and reacquiring it after wake.
- The authorization decision paths, post-authorization helper and sleep-state verification, cancellation handling, and separate actions for the Quick menu settings button and the main-window button. The mock suite does not invoke macOS SecurityAgent, Touch ID, or the administrator password prompt.

## Hardware steps

Record the power source, external displays, and existing settings first. Keep the Mac on a ventilated desk and save other work. The following command records five minutes of read-only samples once per second. The sampler does not request a sleep-prevention assertion.

```sh
./Tools/probe.sh 300
```

The record contains the timestamp, lid angle, clamshell flag, system sleep flag, display state, panel brightness, display wake assertion, dim preference, fan readings, and temperature readings. It checks `/Applications/Owlid.app` by default. Set `OWLID_APP` to use another installation. Blank fields mean that a value was unavailable. The two fan rows are read in order, so one sample can be temporarily out of sync during a transition.

1. Enable **Custom control** with the lid open. Both fan modes should become `1`, and both targets should follow the selected curve. Enable closed-lid wake and closed-lid brightness `0`, close the lid for 15 seconds, and open it again. Both fans should remain in mode `1` and continue following the selected curve in both lid states.
2. Turn off closed-lid brightness `0` while keeping closed-lid wake enabled, then close the lid. Confirm that sampling continues, the internal display remains online, `active=1`, `asleep=0`, and brightness remains nonzero. The display wake assertion is held only when the internal display is the only display. Opening the lid should release it. A brightness reading cannot prove that the panel is physically emitting light.
3. Choose **System automatic** and turn off closed-lid wake. Confirm that both fans are released in both lid states. Close the lid and wait for actual system sleep, then open it and unlock the Mac. Check `pmset -g log` for the Clamshell Sleep and Wake events. Both fans should remain automatic. A display turning off is not enough evidence that the computer slept.
4. Quit normally and read both fan modes again. A new launch should start in monitoring mode. Restore the original power, brightness, and fan settings. Closed-lid wake is a persistent system setting and can remain enabled after the app exits.

## Acceptance expectations

The fan-control acceptance path covers a MacBook Pro on power with the internal display available. The custom-control session applies in both lid states, while system automatic mode releases both fans to macOS.

| Scenario | Observation |
| --- | --- |
| Custom control while open | Both fans report `mode=1` and follow the selected target. |
| Custom control while closed | Both fans remain in `mode=1` and continue following the selected target. |
| System automatic | Both fans report `mode=0` in either lid state. |
| Auto-save and recovery | `./test.sh --mock` and the read-only hardware path passed. Coverage includes auto-save, linked fan control, foreign manual mode, conflicts, timeouts, abnormal readings, stall protection, system hand-back, retry recovery, and fixed quick-menu width during live updates. |

For an upgrade with launch at login enabled, check that macOS lists Owlid and the old Owlid agent is gone. Verify that a manual launch opens the window and a login launch stays quiet. Compare the three menu bar controls in the English and Chinese display snapshots.

The 0.7.4 menu bar release was additionally checked with `./test.sh --mock`, `./test.sh --mock-air`, a read-only Pro regression, package verification, and the arm64 release build. A physical MacBook Air or MacBook Neo was not available for this release check.

Real lid transitions use the existing privileged fan-write component. High-temperature protection and stall behavior are validated with simulated inputs only. MacBook Air and MacBook Neo are intentionally lid-only and do not expose fan control. They still read temperatures without fan-write access and offer temperature or the Owlid wordmark in the menu bar. Their closed-lid wake path, long battery sessions, and external-display combinations should be checked on the target build before a wider release.

## Distribution

The local package uses an ad hoc signature. A valid package signature does not establish Developer ID signing, notarization, or Gatekeeper acceptance. The source and release package should come from the same version and include `LICENSE`, `NOTICE`, and the corresponding source. Before release, recheck privileged-component installation and upgrade behavior on a separate device, including authorization cancellation, compatibility with an older helper, and recovery. Do not publish `.build`, hardware CSV files, personal configuration, or old files from `dist`.

Before a public release, perform one manual administrator-authorization check on the target Mac. Start the setup from General settings, complete it with Touch ID when offered, and verify that the helper is setuid-root and the closed-lid sleep value is unchanged. Repeat once with **Cancel** and verify that neither the helper nor the sleep setting changes. This manual step is intentionally separate from the mock suite.
