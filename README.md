# AutoDisplay for Windows

**Early preview (0.1.0-preview)** · Event-driven resolution and DPI scaling for laptop/monitor transitions, with external-monitor priority in Duplicate mode.

AutoDisplay is a PowerShell automation layer built on [DisplayConfig](https://github.com/MartinGC94/DisplayConfig) by MartinGC94. It is not a replacement for that library or affiliated with its author. Its contribution is deciding **when** to apply display settings and **which** display to prioritize, especially when mirroring creates a conflict.

## Behavior

| Windows projection mode | Policy |
| --- | --- |
| PC screen only | Preferred resolution and Windows recommended scale for the active screen. |
| Duplicate (two displays) | Select an external target, use its preferred resolution for the shared desktop, and use its independently observed recommended scale or a physical-size estimate. |
| Extend | Independently apply preferred resolutions and recommended scales; keep an existing external primary, otherwise choose an external monitor by sorted device path. Experimental, not runtime-validated. |
| Second screen only | Optimize active external displays. Experimental, not runtime-validated. |

Win + P projection mode is always the user's choice. AutoDisplay never intentionally changes it. In Duplicate mode there is one shared desktop, not independently configurable primary/secondary desktops. The external monitor is the policy target, not a separately assigned Windows primary display. Refresh rate and HDR are not intentionally changed, but display reconfiguration may affect them or desktop arrangement. If the user changes resolution or scaling while the topology and projection profile are unchanged, the listener ignores the notification. Startup and subsequent topology/profile changes reapply policy.

## Requirements

- Windows 11, interactive desktop session, Windows PowerShell 5.1 (not PowerShell 7).
- [DisplayConfig 6.1.0](https://www.powershellgallery.com/packages/DisplayConfig/6.1.0), pinned to the version used in the original tests. Install separately from PowerShell Gallery; no dependency DLL is redistributed.
- Physical monitors with usable device paths and Windows WMI information. Virtual/wireless or ambiguous monitor identities may be rejected.
- Task Scheduler registration access for the signed-in account. No administrator elevation is requested; local policy may block installation.

## Quick start

Download or clone this repository, inspect the scripts, and open Windows PowerShell in the extracted directory. For ZIP downloads marked as internet files, review the code before using `Unblock-File` on the three specific `.ps1` files. Do not relax machine-wide execution policy. The following setting applies only to the current PowerShell process:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
Install-Module DisplayConfig -RequiredVersion 6.1.0 -Repository PSGallery -Scope CurrentUser
```

Skip module installation if that version is already present. PowerShell Gallery/NuGet may prompt; review the prompts rather than marking the whole repository trusted. Then run the read-only foreground listener:

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File .\AutoDisplay.ps1
```

Connect/disconnect a monitor and read the proposed settings. Close the listener window to stop it. Dry-run mode does not change display settings or persist the scaling cache. To test actual corrections, add `-Apply`; this immediately applies the policy at startup and then on detected changes. Close the test listener before installing the scheduled task. Save your work first: resolution changes may move windows or temporarily blank screens.

## Install for automatic startup

```powershell
.\Install.ps1 -StartNow
```

The installer can install the pinned module if it is missing. It copies the reviewed source into `%LOCALAPPDATA%\AutoDisplay\AutoDisplay.ps1`, registers a limited, interactive logon task named `AutoDisplay`, and requests immediate start if `-StartNow` is supplied. Without that switch it starts on the next sign-in. It runs on battery power, has no runtime time limit, and is configured to avoid duplicate scheduled instances. The listener uses a native Windows message loop and five-second debounce, not continuous hardware polling. It logs locally. It may briefly show a console when launched depending on Windows behavior.

The installer refuses to overwrite an existing task or installed script. Existing personal v6 users can simply keep their tested version; this preview is not a required update. To migrate, stop the existing listener, back up its files, review this preview, and remove the previous installation before installing this one. Do not run both listeners together.

```powershell
Get-ScheduledTask -TaskName AutoDisplay
Get-Content "$env:LOCALAPPDATA\AutoDisplay\AutoDisplay.log" -Tail 30
```

Confirm actual scale and resolution in Windows Display Settings after closing and reopening it: the settings UI can show an earlier value. To pause, stop the task and disable its next logon trigger:

```powershell
Stop-ScheduledTask -TaskName AutoDisplay
Disable-ScheduledTask -TaskName AutoDisplay
```

Re-enable with `Enable-ScheduledTask -TaskName AutoDisplay` and `Start-ScheduledTask -TaskName AutoDisplay`.

## Remove

Close any manually launched listener, then run:

```powershell
.\Uninstall.ps1
```

The uninstaller validates the task action, stops and unregisters the task, and removes the installed script. It retains DisplayConfig, logs and scale cache by default. Use `-RemoveData` to remove the three known log/cache files as well. Uninstalling does not revert display preferences; restore those in Windows Settings if desired.

## How scale is chosen

For independent screens, use `Get-DisplayScale` recommendations from Windows via DisplayConfig after preferred resolution is applied. The module's preferred display mode is used for resolution; a native/preferred mode can be unavailable or incompatible with a shared desktop.

In Duplicate mode, independent DPI queries can fail because two targets share a desktop source. AutoDisplay uses a readable shared DPI source to apply scale, but chooses the scale based on the external target:

1. Use a cached Windows recommendation previously observed for that physical device path at its preferred resolution outside Duplicate mode.
2. Otherwise use WMI `WmiMonitorBasicDisplayParams` physical dimensions matched to the same monitor device path. Calculate PPI as `sqrt(width_px^2 + height_px^2) / diagonal_inches`. The scale estimate is `100 * PPI / 110`, rounded to the nearest supported standard step (100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500), with ties favoring the smaller value. If the requested scale exceeds the shared source's maximum, leave scale unchanged. The 110 logical PPI target is a heuristic, **not Microsoft's recommendation algorithm**. It does not model viewing distance or accessibility preferences.
3. If reliable size/recommendation is unavailable, leave scale unchanged. A preferred resolution change may still be attempted and verified separately.

Example estimates: 27-inch 1080p ≈ 82 PPI → 100%; 27-inch 4K ≈ 163 PPI → 150%. There are no fixed per-model profiles in the public source.

## Testing and limitations

The original private v6 was tested manually on one Windows 11 Home laptop with a 16-inch 2560×1600 internal display and a 27-inch 1920×1080 external monitor. Repeated physical connect/disconnect in Duplicate mode passed, including observed 150% laptop-only scaling and 100% mirrored scaling, with a silent running logon task. The independent resolution and scaling commands were also tested on the laptop. The user confirmed the refreshed Settings display matched the log. This is evidence for the original implementation, **not** a compatibility guarantee for this public preview.

The public build removes a machine-specific panel name, uses exact WMI connection-technology classification, and adds installer/uninstaller scripts. These changes have been statically reviewed, but have **not** been executed on Windows. Before recommending this to others, verify dry run, live connection/disconnection, installation/removal and reboot on a Windows test machine. The logon task configuration was tested by starting it manually, not by rebooting.

- Extend, external-only, three or more displays, battery transitions and sleep/resume have not been acceptance-tested. Mixed mirror/extended topologies, rotated displays and clone groups with more than two active displays are deliberately skipped/refused in the public preview.
- The DPI API used by DisplayConfig is undocumented by Microsoft; Windows updates may break it. Driver/EDID data, WMI matching and monitor topology can also be inaccurate or incomplete.
- Some mirror combinations cannot use the external monitor's preferred resolution. Failures are logged; operations are not transactional and there is no automatic rollback of previously applied settings. Disable the task if problems occur. Avoid using unattended on critical systems.
- Task registration/startup and removal are platform-dependent. No Windows runtime or PowerShell syntax parser was available during packaging; installer parses the main script before registering the task. This is an experimental source release, not a certified application.

## Privacy

Logs, rotated logs and XML cache stay on the local machine; there is no telemetry in this script. The cache contains monitor device paths and the log may contain hardware model names, timestamps and error messages. These are ignored by Git. Do not attach raw logs or cache files to public issues without reviewing/redacting them. Installation may contact PowerShell Gallery to download the dependency. This repository contains no personal machine logs or cache.

## Credit and license

Thanks to [MartinGC94](https://github.com/MartinGC94) for [DisplayConfig](https://github.com/MartinGC94/DisplayConfig), the MIT-licensed library that supplies Windows display management. See [upstream license](https://github.com/MartinGC94/DisplayConfig/blob/main/LICENSE). AutoDisplay's wrapper scripts are released under MIT (see `LICENSE`); the separately installed module retains its own license and attribution. No upstream binary or source files are bundled. The wrapper uses Windows APIs including [display output technology](https://learn.microsoft.com/en-us/windows/win32/api/wingdi/ne-wingdi-displayconfig_video_output_technology) and [WMI monitor connection parameters](https://learn.microsoft.com/en-us/windows/win32/wmicoreprov/wmimonitorconnectionparams).
