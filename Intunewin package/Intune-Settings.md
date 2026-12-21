# Intune App Log Analyzer+AI 2.3.0 - settings for Intune

Upload `Install-IntuneAppWatch.intunewin`: Intune admin center > **Apps** > **Windows** > **Create** > **Windows app (Win32)**.

## App information

| Field | Value |
|---|---|
| Name | Intune App Log Analyzer+AI |
| Description | Shows live which apps Intune installs on this device, and why an installation failed. It only reads, it changes nothing. |
| Publisher | The name of your IT team. The Company Portal shows it |
| App version | 2.3.0 |

## Program

| Field | Value |
|---|---|
| Install command | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-IntuneAppWatch.ps1` |
| Uninstall command | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File Uninstall-IntuneAppWatch.ps1` |
| Installation time required | 15 minutes |
| Install behavior | **System** |
| Device restart behavior | No specific action |
| Return codes | Keep the default. The scripts return 0 (success) or 1 (failed) |

### Who can read the records

The background recorder notes file names and registry keys that an installation changed, also of other users of the VM. Without an option, **only administrators** can read these records. To let the engineers read them without administrator rights, add the name or the SID of their group to the install command (`BUILTIN\Users` for every user who can sign in):

`powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-IntuneAppWatch.ps1 -ReadGroup "DOMAIN\Group name"`

For a group that is only in Entra ID, use its SID (S-1-12-1-...) and check on one VM that an engineer can read the records. If the group is not found, the installation stops with code 1 and changes nothing. `-NoRecorder` installs the tool without the recorder.

### Who can pause the recorder

Engineers can pause the recorder in the tool for 1, 2 or 8 hours, or until the next restart. It always starts again by itself, and it can be paused for at most 8 hours in 24 hours. They need no administrator rights for it, only the right group:

| Install command | Who can pause |
|---|---|
| nothing added | Only administrators, in a window started as administrator |
| `-ReadGroup "DOMAIN\Group"` | The members of this group, and administrators |
| `-PauseGroup "DOMAIN\Group"` | The members of this group, and administrators. Use it when other people may read than pause |
| `-NoPause` | Nobody, and the tool shows no button |

A user who was added to the group must sign in again first. Each pause is written to `C:\Program Files\IntuneAppWatch\Recorder\recorder.log`.

## Requirements

| Field | Value |
|---|---|
| Operating system architecture | x64 |
| Minimum operating system | The oldest Windows version of your VMs |

## Detection rules

Use one of these two ways.

**With a script:** select **Use a custom detection script** and upload `Scripts\Detect-IntuneAppWatch.ps1`. Set **Run script as 32-bit process on 64-bit clients** to **No** and **Enforce script signature check** to **No**.

**Without a script:** select **Manually configure detection rules** and add both rules. Both must match.

| Field | Rule 1 | Rule 2 |
|---|---|---|
| Rule type | Registry | File |
| Path | `HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\IntuneAppWatch` | `%ProgramFiles%\IntuneAppWatch\app` |
| Value name / File | `DisplayVersion` | `Watch-IntuneApp.ps1` |
| Detection method | Version comparison | File or folder exists |
| Operator | Greater than or equal to | - |
| Value | `2.3.0` | - |
| Associated with a 32-bit app on 64-bit clients | **No** | **No** |

## Assignment

Assign it as **Required** to a device group with one VM first. Add the other VMs when that one works.

## What the package does

- Tool folder: `C:\Program Files\IntuneAppWatch`. Only administrators can change it.
- Background recorder: scheduled task **Intune App Watch recorder**, runs as SYSTEM with low priority, starts with Windows and again within 15 minutes if it stops. It only reads the device and sends nothing.
- Records: `C:\Program Files\IntuneAppWatch\Changes`. Older than 90 days are deleted.
- Start menu: **Intune App Log Analyzer+AI** (needs no administrator rights) and **Intune App Log Analyzer+AI (administrator)** (asks for them, normally not needed).
- Log: `C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\IntuneAppWatch-Install.log`
- An update replaces the tool and keeps the test results of the engineers.
- An uninstall removes the tool and the recorder, but keeps the test results (`Database`, `Reports`, `Changes`, `Logs`). To delete them too, add ` -RemoveData` to the uninstall command. This cannot be undone.
- Engineers do not need `Setup-IntuneAppWatch.cmd` after an installation by Intune.

## Good to know

- Up to version 2.1 the tool was called Intune App Watch. The folder, the registry key and the scheduled task keep the short name `IntuneAppWatch`, so an update replaces the old version and its start menu entries.
- The name in **Apps** and in the start menu is now Intune App Log Analyzer+AI.
- Tell your security team before the rollout: a hidden PowerShell task that runs as SYSTEM can cause an alert in Defender or another EDR.
- Test on one VM: install an app from the Company Portal while the tool is closed, wait two minutes, open the tool without administrator rights and look at the tab **Changes**. **Settings > Self-check** must show the recorder as OK.
- Test the pause on the same VM: as an engineer of the group click **Pause recorder**, check the yellow bar, then **Start recorder again**. As a user outside the group the button must be grey. Pause again and restart the VM: the recorder must record again.
- The tool is not signed. It does not start on a VM where a policy allows only signed scripts (AllSigned), and App Control can limit it.
- The local AI is not part of the package. Each engineer can set it up in the tool. It needs about 5 GB of free memory and 5 GB on the disk for `phi-4-mini`. On a smaller VM choose `qwen2.5-1.5b`.
- New version: change `$version` in `Install-IntuneAppWatch.ps1`, build the package again, and change the version in the detection script or in detection rule 1.
