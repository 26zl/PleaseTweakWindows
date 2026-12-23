# PleaseTweakWindows

![Build](https://github.com/26zl/PleaseTweakWindows/actions/workflows/build.yml/badge.svg)

> **Under active development** — sub-tweaks, UI, and behavior may change between releases. Pin to a specific tag if you need stability.

Windows optimization tool focused on **security hardening, privacy, latency/FPS, and debloating** — with Apply/Restore Default controls, explicit one-shot actions, dependency-aware controls, and shareable config profiles.

<p align="center">
  <img src=".github/logo.png" alt="PleaseTweakWindows Logo" width="200" />
</p>

## Warning

This tool modifies Windows registry settings, services, and system configuration. Some changes may affect system stability. The app prompts you to create a system restore point on first use; let it.

## Verifying your download

Releases are not code-signed, so Windows SmartScreen may warn the first time you run the EXE — that
is expected. Verify the archive against the checksum published with the same release:

```powershell
# Compare against SHA256SUMS.txt from the same release
(Get-FileHash -Algorithm SHA256 .\PleaseTweakWindows.zip).Hash
```

Starting with v2.1.3, releases also ship `SHA256SUMS.txt` and a CycloneDX **SBOM** (`SBOM.json`).
Starting with v2.2.1, the release workflow also publishes a signed build provenance attestation for the
ZIP and the EXE. Check that a download was built by this repository's workflow with the GitHub CLI:

```powershell
gh attestation verify .\PleaseTweakWindows.zip --repo 26zl/PleaseTweakWindows
```

## Quick Start

**Requires Administrator privileges.**

1. Download from [Releases](https://github.com/26zl/PleaseTweakWindows/releases)
2. Run `PleaseTweakWindows.exe` as Administrator
3. Accept the restore-point prompt on first tweak

## Categories

15 categories, 151 sub-tweaks.

| Category | Sub-tweaks | Description |
| --- | --- | --- |
| **Gaming Optimizations** | 12 | GPU drivers, Game Bar, MSI mode, DirectX, polling rate, MPO, HAGS, Game Mode |
| **Performance & Power** | 5 | Ultimate power plan, performance registry batch, HDCP, DPI scaling fix, USB selective suspend |
| **Network Optimizations** | 4 | IPv4-only adapter bindings, Smart Network Optimization (standard / aggressive), snapshot-based restore |
| **Debloat** | 10 | Remove bloatware (+ persistent), reinstall Store, disable widgets / background apps / unnecessary services |
| **Privacy** | 26 | Telemetry, Copilot, DNS (Cloudflare / Google / Quad9 / DoH), Explorer privacy, MS-account & OneDrive policy, O&O ShutUp profile |
| **Microsoft Defender** | 8 | Controlled Folder Access, network / PUA protection, cloud + max protection, ASR rules, sandbox, gaming-scan tuning |
| **Exploit Protection** | 8 | System & per-app mitigations, ASLR, DEP, SEHOP, Spectre/Meltdown |
| **Device Guard** | 8 | HVCI / Memory Integrity, Credential Guard, LSA protection, vulnerable-driver blocklist, WDigest |
| **Network Security** | 24 | Firewall hardening + logging, TLS / SMB / NTLM / LLMNR / mDNS, country-IP blocking, LOLBin block, RDP NLA, WinRM, PrintNightmare |
| **System Security** | 19 | UAC level, SmartScreen, binary integrity, lock screen, account lockout, audit policy, PowerShell logging, WSH |
| **STIG / CIS Baselines** | 2 | Curated Windows 11 STIG V2R9- and CIS Level 1-aligned Apply/Restore bundles with protected progress state |
| **Customize** | 13 | Dark mode, taskbar, Explorer, context menu, lock screen, Start menu, keyboard shortcuts |
| **Maintenance & Tools** | 5 | Temp-file cleanup, Recycle Bin, DDU installer, Autoruns, C++ redistributables |
| **Windows Update** | 5 | Default / feature deferral / pause / off / secure modes |
| **Edge** | 2 | Security baseline + HardCore hardening |

Each toggle sub-tweak exposes **Apply** and **Restore Default** buttons individually. Apply records the value it replaces (in the administrator-only state folder); Restore Default puts that value back. Without a record (a tweak applied by an older version, or a value that already equalled the tweak) it returns the setting to the documented Windows default. When two applied tweaks write the same value, Restore Default of one leaves it to the other and says so; Customize toggles always restore their own value. Not undone: `startmenu-clean` (the pin list; a registry export is kept under the logs folder), software installs and removals, cleanup, and the actions listed as excluded in `tools/Test-RoundTrip.ps1`. Snapshot-backed actions restore the state captured at Apply: Smart Network Optimization (adapter settings), LSA protection, Memory Integrity and Credential Guard (their registry values), Set all networks to Public (each network's category) and Disable Unnecessary Services (each service's start type). A toggle that depends on another tweak greys out until its prerequisite is applied (live registry check). "Run All" applies toggles sequentially and stops on cancellation or failure. It deliberately excludes one-shot actions such as installers, cleanup, and mutually exclusive Windows Update modes.

The STIG/CIS category composes existing security actions into versioned profiles. Only one compliance profile can be active at a time, and both are excluded from Run All so the choice is explicit. Completed routes are recorded under the protected state directory so Apply can roll back after a partial failure and Restore can resume after interruption. These profiles automate a documented subset; they are not a compliance certification. See [`STIG/`](STIG/) and [`CIS/`](CIS/) for scope and source guidance.

## How It Works

```text
WPF UI (.NET 10 LTS)
    |
powershell -File <script>.ps1 -Action "<action-id>"
    |
Category Scripts  (Non-interactive dispatchers)
Restore Scripts   (Restore defaults + repair components)
```

- Individual sub-tweaks are executed via `-Action` parameter
- Restore scripts return settings to documented Windows defaults and can optionally repair affected components

## Requirements

**End users:**

- Windows 11 (build 22000+) — Windows 10 is not supported
- Administrator privileges
- Windows PowerShell 5.1 (built-in)

**Developers / building from source:**

- [.NET 10 SDK](https://dotnet.microsoft.com/download)
- Windows (WPF targets `net10.0-windows`)

## Run from Source (development)

```cmd
git clone https://github.com/26zl/PleaseTweakWindows.git
cd PleaseTweakWindows

REM Launch the app — a UAC prompt appears because app.manifest requires Administrator.
dotnet run --project src/PleaseTweakWindows

REM Run the full test suite
dotnet test PleaseTweakWindows.sln

REM Run a single test class / single method
dotnet test PleaseTweakWindows.sln -- --filter-class PleaseTweakWindows.Tests.ScriptExecutorTests
dotnet test PleaseTweakWindows.sln -- --filter-method PleaseTweakWindows.Tests.ScriptExecutorTests.IsValidAction_ValidatesCorrectly

REM Debug build (no publish, no UAC)
dotnet build PleaseTweakWindows.sln
```

Hot-edit PowerShell scripts under `scripts/` — they are re-embedded into the DLL on every build, and `ResourceExtractor` extracts them to a permission-restricted temp directory at app startup. No need to touch `Build.bat` during iteration.

## Build a Local Release-Style EXE

```cmd
REM Produces dist\PleaseTweakWindows.zip with the single-file self-contained EXE.
Build.bat
```

`Build.bat` runs `dotnet test` → `dotnet publish -c Release -r win-x64 --self-contained -p:PublishSingleFile=true` → packages the EXE, project notices, and dependency licenses under `dist\PleaseTweakWindows\` → zips it. Scripts are embedded inside the EXE; no loose `scripts\` folder ships with the release.

This local package is unsigned. Production releases are created by the tagged GitHub Actions
workflow and are also unsigned; verify them against the published `SHA256SUMS.txt`.

## Logging & Privacy

PleaseTweakWindows sends **no telemetry** off-device. It writes local logs under `%PROGRAMDATA%\PleaseTweakWindows\logs` so failed tweaks are diagnosable. Only administrators and SYSTEM can change that folder; the signed-in user can read it. Use **Open Logs Folder** in the output panel to review the logs; deleting them needs administrator rights. If another account owns or could change `%PROGRAMDATA%\PleaseTweakWindows`, its `logs` or its `state` folder, or put a link or a file in their place, the app moves that entry aside with a `.<date-time>-<id>` suffix, a `logs` or `state` entry to `%PROGRAMDATA%\PleaseTweakWindows.logs.<date-time>-<id>` or `PleaseTweakWindows.state.<date-time>-<id>`, and creates an admin-only folder in its place. It does the same with a `logs` or `state` folder that holds a link or anything another account owns or could change; the rollback state then starts empty. A `%PROGRAMDATA%\PleaseTweakWindows` folder that a script run on its own left open to other accounts is renamed too if one of them put a link in it, or anything outside `logs` and `state`. Started without administrator rights, the app only reports that it needs them, and logs that under `%LOCALAPPDATA%\PleaseTweakWindows\logs`.

- App logs roll daily and are pruned automatically (≈14 days; error logs ≈30).
- A local activity log records script name, action ID, exit code, and duration.
- Convenience registry snapshots are stored below the logs directory and pruned after 30 days.
- Persistent rollback state is stored in ACL-protected `%PROGRAMDATA%\PleaseTweakWindows\state`,
  including the values saved at Apply for the snapshot-backed Restore Default actions listed above.
  Smart Network Optimization keeps at most five adapter snapshots and deletes the snapshot after
  a fully successful restore; incomplete restores retain it for manual recovery.
- The full PowerShell **transcript** (which captures every cmdlet's output — adapter names, paths, installed-app info) is **off by default**. It is only written when `PTW_TRANSCRIPT=1` (debug builds), and those files are pruned after 14 days.
- **Update check:** on startup the app makes a single anonymous HTTPS request to the GitHub Releases API (`api.github.com/repos/26zl/PleaseTweakWindows/releases/latest`) to see if a newer version exists. It sends only an `Accept` and a `User-Agent` header — no machine/user identifiers, no body. Set the environment variable `PTW_NO_UPDATE_CHECK=1` to disable it entirely (no outbound connection).
- Actions that install vendor tools contact the vendor URL shown in the script only when you run
  them. Country-IP blocking fetches its two CIDR lists from a pinned commit of
  `raw.githubusercontent.com/HotCakeX/Official-IANA-IP-blocks` only when that action is run; each list
  must match the SHA256 in `scripts/file-checksums.json`, so the lists are as current as that commit.
- **7-Zip:** the NVIDIA driver, DirectX runtime and DDU actions unpack their packages with 7-Zip. If
  7-Zip is not installed, they download the pinned, SHA256-verified 7-Zip installer and install 7-Zip to
  `Program Files` first. 7-Zip stays installed afterwards; remove it under Settings > Apps if you do not
  want it.

## Security

Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## Disclaimer

**USE AT YOUR OWN RISK.** Some changes may require manual restoration. This project is provided as-is with no warranty.

## License

MIT License. See [LICENSE](LICENSE).
