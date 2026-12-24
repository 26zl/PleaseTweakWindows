# Changelog

All notable changes to PleaseTweakWindows are documented in this file. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Release packages, `SHA256SUMS.txt` and
the CycloneDX SBOM of each version are published on the
[GitHub Releases](https://github.com/26zl/PleaseTweakWindows/releases) page.

## [Unreleased]

### Added

- This changelog.
- A CI job (`roundtrip`, `tools/Test-RoundTrip.ps1`) that runs every Apply and Restore Default pair on a
  Windows runner, started like the app starts the scripts (Windows PowerShell 5.1, same arguments and
  environment), and compares the machine with a snapshot of the registry, Defender preferences, process
  mitigations, audit policy, lockout policy, DNS, power plan, scheduled tasks, adapter bindings, SMB
  settings, boot settings and optional features. It checks Apply, Apply twice, Restore, a value the
  user had set, and a tweak applied by the released version. A setting the runner cannot do is reported
  as skipped, never as passed. One more shard tests values that two tweaks from different categories
  write, in both restore orders.
- `tools/Test-ParameterShadowing.ps1` (a variable that differs only in case from a parameter overwrites
  it) and `tools/Test-LocaleParsers.ps1` (the powercfg and auditpol parsers on English and Norwegian
  output) run in the script validation job.
- `PTW_ACTION_PAIR`: the app tells a script which toggle it belongs to. A recorded value lists the
  toggles that use it, so Restore Default of one toggle leaves a value another applied toggle still
  needs (and says so in the output); the original returns when the last one is restored. Customize
  toggles always restore their own value, since their text promises a concrete result.

### Changed

- Microsoft.Extensions.DependencyInjection, Microsoft.Extensions.Logging and
  Microsoft.Extensions.Logging.Abstractions 10.0.10 → 11.0.0 (app and test project).
- Serilog 4.4.0 → 4.4.1 and Serilog.Extensions.Logging 10.0.0 → 11.0.0.
- Serilog 4.4.1 → 4.4.2, Serilog.Sinks.File 7.0.0 → 8.0.0, Serilog.Sinks.Console 6.1.1 → 6.1.2,
  Serilog.Extensions.Logging 11.0.0 → 11.0.1, Microsoft.Extensions.* 11.0.0 → 11.0.1 and
  Microsoft.NET.Test.Sdk 18.12.0 → 18.13.0, with both `packages.lock.json` files regenerated together.
  Dependabot now groups the Serilog packages and the test tooling.
- Test tooling: xunit.v3 3.2.2 → 4.0.3, xunit.runner.visualstudio 3.1.5 → 4.0.1,
  Microsoft.NET.Test.Sdk 18.8.1 → 18.12.0, Moq 4.20.72 → 4.21.0; coverage is collected with
  coverlet.MTP 10.1.0 (was coverlet.collector 10.0.1) for the Microsoft.Testing.Platform runner.
- CI actions: actions/checkout 7.0.0 → 7.0.1, actions/upload-artifact 7.0.1 → 7.0.2,
  actions/download-artifact 8.0.1 → 8.0.2, step-security/harden-runner 2.20.0 → 2.22.4,
  softprops/action-gh-release 3.0.2 → 3.0.4.
- Both `packages.lock.json` files are regenerated with `dotnet restore --force-evaluate` after the
  package bumps so the locked-mode restore in CI passes. A package that only the app references
  needs this by hand: Dependabot updates the app's lock file but not the test project's.
- UAC "Never notify" is excluded from Run All, and the Debloat/Performance registry batches no
  longer disable Windows Update, security, VPN, camera frame-server, Windows Hello enrollment or
  Web Threat Defense services (#48).

### Fixed

- The DNS choices, DoH and their Restore Default pass over a network adapter that is up but does not use
  IPv4 (a member of a network bridge, or the port behind a Hyper-V switch). They used to set DNS on the
  other adapters and then report that the tweak had failed. It is still an error if no active adapter
  uses IPv4.
- `Restore-PTWMitigationState` overwrote its `[string]$Target` parameter with `$target`, so a Restore
  of exploit protection never used the program it was given.
- Registry batches (`reg import`) in Debloat, Performance and Gaming record the values they replace and
  Restore Default puts them back; service start types come from the service key, so Restore of
  "Disable Unnecessary Services" and the Windows Update modes no longer write fixed values.
- USB selective suspend and PCI Express Link State Power Management (AC only, as before) are recorded per
  power plan, with AC and DC separately. The PCIe call used names powercfg does not know, so it never took
  effect.
- Process Creation auditing records the subcategory it had (read by number from `auditpol /backup`, so
  the Windows language does not matter) and Restore puts that back instead of writing `success:disable`.
- Windows Update "Default" removes `NoAutoUpdate`, `AUOptions` and every `Pause*` value, drops the app's
  own deferral values, and never sets an update service back to Disabled, even when an older version
  (which kept no record) wrote them and a newer mode recorded them as "previous". Pause Updates writes
  the documented `yyyy-MM-dd` start dates only. Whether Windows honours the pause was not verified on a
  runner.
- A write that fails after its previous value was recorded drops the record, so Restore Default does not
  try the same write again and report an error.
- Optimize Registry's Restore Default no longer overwrites values that another applied tweak uses
  (Registry-Defaults.reg is imported, then the values other tweaks need are written back).
- Restore Default puts back what was there before Apply. The first Apply records, in the
  administrator-only state folder, whether each registry value existed and its type and data; Restore
  Default writes exactly that back (or deletes a value or key that Apply created), a second Apply never
  replaces the record, and without a record the old documented defaults are used as before. The
  same is done for optional Windows features, Windows capabilities, telemetry scheduled tasks,
  hibernation, the active power plan, Reserved Storage, network adapter bindings and the
  SMB signing/encryption settings. The app tells the script which direction it runs in with
  `PTW_ACTION_KIND`.
- A previous value is recorded only when Apply really changes something. A tweak applied by an older
  version (no journal) and applied again used to store the tweaked value as "previous", so Restore Default
  wrote it back and reported success. Values, features, tasks, hibernation, Reserved Storage, adapter
  bindings, network categories, the lockout policy, the audit snapshot, Device Guard snapshots and the
  service snapshot are now skipped when they already match the tweak; Restore Default then uses the
  documented default.
- Restore Default for exploit protection puts back the registry values `Set-ProcessMitigation` wrote
  (system: `Session Manager\kernel`, per program: Image File Execution Options) as they were. The
  cmdlet cannot return a mitigation to "not set" (`-Remove -Disable` only prints `C000000D`), so the old
  Restore reported success and changed nothing. Without a record (applied by an older version) the
  script says when a mitigation stays on or off.
- Defender preferences changed by Apply are recorded and put back; the documented defaults are used only
  without a record. DNS servers are recorded per adapter (static or DHCP) and put back by "Restore previous
  DNS", which also keeps IPv6 servers the user set (the app only sets IPv4 servers, but the reset cleared both).
- Restore Default for Credential Guard and Secure Launch removes the values when nothing was recorded,
  instead of writing 0, which would switch them off where Windows enables them by default. The
  PowerShell 2.0 feature is not re-enabled without a record.
- System cleanup no longer follows junctions or symbolic links in the temp folders when deleting.
- Persistent bloatware removal locks the PowerShell transcript folder again after resetting the ACLs.
- A banner tells the user when the app runs as a different account than the signed-in user, since
  per-user (HKCU) tweaks then change the other account's profile.
- Smart network optimization keeps one merged restore record, so a second Apply can no longer replace
  the original adapter settings with its own result.
- NetBIOS over TCP/IP is set through the registry helpers, so it is journaled and reverted.
- Restore Default for Defender also resets `CheckForSignaturesBeforeRunningScan` and
  `EnableConvertWarnToBlock`, which Apply changed but Restore never did.
- Restore steps that failed in the network, privacy and hibernation reverts were logged only at
  verbose level, so the UI reported success; they now count as errors.
- Accessibility: the search box, the update banner buttons and each tweak's progress spinner have
  screen reader names, the update notice is a polite live region, the log can be scrolled with
  the keyboard, and the help text of a disabled Apply button says which setting it needs first.
- Restore Default for the account lockout policy puts back the threshold, duration and window that
  were set before Apply (read with `secedit`, so the Windows display language does not matter) instead
  of always writing 10/10/10. Without a saved record it still falls back to those defaults.
- Restore Default for firewall logging puts back the logging settings each profile had before Apply
  (including "not configured") instead of always clearing them.
- LSA protection and Credential Guard are enabled without the UEFI lock, so Restore Default can
  actually undo them (#47).
- Restoring network security rebuilds the Workstation service dependency list from the drivers
  that are present instead of re-adding the SMB1 driver Windows 11 no longer ships, which made the
  service fail to start (#47).
- Blocking Microsoft accounts refuses to run while a Microsoft-account user exists, so the tweak
  cannot lock out the only administrator; it is also excluded from Run All (#47).
- Script checksum manifest regenerated after the security fixes so the CI checksum gate and the
  runtime checksum verification pass again (#49).
- The Memory Integrity UEFI lock and System Guard Secure Launch stop when the running Memory
  Integrity state cannot be read; the error text used to turn the failed check into a pass.
- STIG and CIS baselines judge each route by its exit code: a failed route no longer counts as
  applied, a failed restore step stays recorded for a retry, and the route output is shown.
- TLS hardening writes the RC2, RC4 and DES overrides to the cipher keys SCHANNEL reads, such as
  `Ciphers\RC4 128/128`; the PowerShell registry provider had split those names into nested keys
  like `RC4 128\128`. Restore Default removes the values from both.
- Registry backup pruning deletes only backup files, and skips a backup folder that is a junction
  or symbolic link, so the elevated scripts cannot be steered into deleting other files.
- The app keeps its logs in `%PROGRAMDATA%\PleaseTweakWindows\logs`, which only administrators and
  SYSTEM can change and the signed-in user can read, instead of `%LOCALAPPDATA%` or `%TEMP%`, where
  a process without elevation could put a file or a junction in place first and steer the elevated
  writes. The scripts' detail logs, transcripts and registry snapshots move with it. The update-check
  preferences move too, so a dismissed update is offered once more. The old
  `%LOCALAPPDATA%\PleaseTweakWindows\logs` folder is left alone and can be deleted.
- A link, a file or a folder that a standard user put at `%PROGRAMDATA%\PleaseTweakWindows`, its
  `logs` or its `state` folder before the first elevated run is moved aside with a
  `.<date-time>-<id>` suffix and replaced by an admin-only folder; `logs` and `state` go next to the
  product folder, as `PleaseTweakWindows.logs.<date-time>-<id>` and so on, where Debloat's recursive
  ACL reset does not reach a link among them. A junction there used to stop every tweak, and a
  folder the user created was locked down in place with the files they had put in it, which the
  elevated scripts read back as rollback state. A `logs` or `state` folder that holds a link or
  anything another account owns or could change is moved the same way, since Restore Default
  writes the registry values recorded in `state` as administrator. So is a
  `%PROGRAMDATA%\PleaseTweakWindows` folder that a script run on its own left open to other
  accounts, if one of them put a link in it or anything outside `logs` and `state`: Debloat runs a
  SYSTEM task from that folder and resets every ACL below it. A link that an earlier version locked
  in with the folder sets it aside as well.
- The scripts are extracted to `%PROGRAMDATA%\PleaseTweakWindows.scripts-<id>`, which only administrators
  and SYSTEM can change, instead of `%TEMP%`. A process without elevation can rename any folder in the
  user's temp folder and put another one in its place; the app checks the script it starts, but not the
  files that script loads (`CommonFunctions.ps1`, `.reg` files), and all of them run as administrator. A
  folder left by a crash is removed at the next start, and System Cleanup now also removes the
  `pleasetweakwindows-scripts-*` folders that older versions left in `%TEMP%`.
- App log timestamps show milliseconds instead of a literal `SSS`.

## [2.2.0] - 2026-07-17

### Added

- STIG / CIS Baselines category: Windows 11 STIG V2R9 and CIS Level 1 aligned Apply/Restore
  bundles composed from existing security actions, with protected progress state so Apply can
  roll back after a partial failure and Restore can resume after an interruption.

### Changed

- Security policy hardening across the existing scripts.
- Serilog 4.3.1 → 4.4.0, Microsoft.Extensions.DependencyInjection and Microsoft.Extensions.Logging
  10.0.9 → 10.0.10, Microsoft.NET.Test.Sdk 18.7.0 → 18.8.1.
- CI actions: actions/cache 4.3.0 → 6.1.0, actions/upload-artifact 4.6.2 → 7.0.1,
  step-security/harden-runner 2.19.4 → 2.20.0, softprops/action-gh-release 3.0.1 → 3.0.2.

## [2.1.3] - 2026-07-03

### Changed

- Migrated to .NET 10, with production hardening across the app, scripts, CI and documentation,
  new tweaks and bug fixes.
- Releases are no longer code-signed. Every release now ships `SHA256SUMS.txt` and a CycloneDX
  SBOM (`SBOM.json`) for verification.
- CI actions: actions/checkout 4.3.1 → 7.0.0, actions/setup-dotnet 4.3.1 → 5.4.0,
  actions/download-artifact 4.3.0 → 8.0.1, step-security/harden-runner 2.16.0 → 2.19.4,
  softprops/action-gh-release 2.6.1 → 3.0.1.

## [2.1.2] - 2026-04-18

### Changed

- Application rewritten in C# (WPF), with fixes and new tweaks focused on security and privacy.

[Unreleased]: https://github.com/26zl/PleaseTweakWindows/compare/v2.2.0...HEAD
[2.2.0]: https://github.com/26zl/PleaseTweakWindows/compare/v2.1.3...v2.2.0
[2.1.3]: https://github.com/26zl/PleaseTweakWindows/compare/v2.1.2...v2.1.3
[2.1.2]: https://github.com/26zl/PleaseTweakWindows/releases/tag/v2.1.2
