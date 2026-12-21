# Intune App Log Analyzer+AI

![Intune App Log Analyzer+AI window](docs/screenshot.png)

Shows live which apps Intune downloads and installs on this device. Pick an app, and the tool tells you why it failed or succeeded.
It also records everything an installation changes: files, DLLs, registry keys, services, tasks and more.

It only reads. It never changes Intune, logs or the app.

The folder, the files and the scheduled task keep the old short name `IntuneAppWatch`, so an update of an installed version works.

**Jump to:** [Quick start](#quick-start) | [Deploy with Intune](#deploy-with-intune) | [Window](#the-window) | [Console](#the-console-version) | [Changes](#everything-an-app-changes) | [Logs & solution](#logs--solution) | [Log map](#log-map) | [Package check](#package-check) | [Settings](#settings) | [AI settings](#ai-settings-optional) | [Options](#options)

## Quick start

At the top of the folder are only the start and setup files. The scripts are in `app`. Your data stays at the top: `Database`, `Reports`, `Changes` and `Logs`.

1. Copy this folder to a local drive of the test VM, for example `C:\Tools\IntuneAppWatch`.
   From GitHub: download `Intune-App-Log-Analyzer-AI-2.3.0.zip` from [Releases](../../releases). Right-click the ZIP, open **Properties**, select **Unblock**, then extract it.
2. Double-click `Setup-IntuneAppWatch.cmd`. You do not need administrator rights. See [Setup and execution policy](#setup-and-execution-policy).
3. Double-click one of the start files below.
4. Start an app in the Company Portal, or sync the device. The app appears in the list.

| File | What starts |
| --- | --- |
| `Start-IntuneAppWatch.cmd` | The window, with administrator rights, full analysis |
| `Start-IntuneAppWatch-NoAdmin.cmd` | The window, without administrator rights, no prompt |
| `Start-IntuneAppWatch-Console.cmd` | No window, everything as text |

Installed by Intune, the tool has a [background recorder](#background-recorder): start it without administrator rights and you still get everything. Without the recorder, start as administrator. See [Without administrator rights](#without-administrator-rights).

## Deploy with Intune

Open the folder [Intunewin package](Intunewin%20package), select `Install-IntuneAppWatch.intunewin` and click **Download raw file**. Or download `Intune-Package-2.3.0.zip` from [Releases](../../releases), it has the same files. Upload the `.intunewin` file in the Intune admin center: **Apps** > **Windows** > **Create** > **Windows app (Win32)**. Set the install behavior to **System**. `Intune-Settings.md` in the same folder explains every field.

**Install command**

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-IntuneAppWatch.ps1
```

With a group: only its members and administrators can read the records and pause the [recorder](#background-recorder). Without a group only administrators can read the records and pause. Up to version 2.2 every user of the device could read them; `-ReadGroup "BUILTIN\Users"` keeps that.

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-IntuneAppWatch.ps1 -ReadGroup "DOMAIN\Group name"
```

| Option | What it does |
| --- | --- |
| `-ReadGroup "DOMAIN\Group"` | Only this group and administrators can read the records. The group can also pause the recorder |
| `-PauseGroup "DOMAIN\Group"` | Only this group and administrators can pause the recorder |
| `-NoPause` | Nobody can pause the recorder |
| `-NoRecorder` | Installs the tool without the recorder |

**Uninstall command**

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Uninstall-IntuneAppWatch.ps1
```

The saved test results stay on the device. This command deletes them too:

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Uninstall-IntuneAppWatch.ps1 -RemoveData
```

**Detection script**

Choose **Use a custom detection script** and upload `Detect-IntuneAppWatch.ps1` from the folder `Intunewin package/Scripts`, or save this text as a `.ps1` file. Set **Run script as 32-bit process on 64-bit clients** to **No** and **Enforce script signature check** to **No**.

```powershell
# Detection script for Intune: is Intune App Log Analyzer+AI 2.3.0 or newer installed?
# Exit code 0 and a line of text = installed. Exit code 1 = not installed.
$want = [version]'2.3.0'
$base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
$key = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\IntuneAppWatch')
if (-not $key) { exit 1 }
$have = "$($key.GetValue('DisplayVersion'))" -as [version]
$root = "$($key.GetValue('InstallLocation'))"
if ($have -and $have -ge $want -and $root -and (Test-Path -LiteralPath (Join-Path $root 'app\Watch-IntuneApp.ps1'))) {
    Write-Output "Intune App Log Analyzer+AI $have is installed."
    exit 0
}
exit 1
```

## The window

The window uses WPF, which is part of Windows. Nothing is installed. It follows the light or dark mode of Windows.
When an app starts and no other app is open, the window opens it by itself.

| Part | What it shows or does |
| --- | --- |
| Left list | Every app that Intune or Configuration Manager installed, repaired or removed in the last days. Newest at the top. Running apps have a moving dot |
| Find an app | One word is enough. The list gets shorter while you type. Click the right app. See [Finding an app](#finding-an-app) |
| Result | Why the app failed or succeeded, what to do, the [suspected file](#suspected-file), the [package check](#package-check) and your own notes |
| Timeline | What Intune did, newest first |
| Changes | Files, DLLs, registry keys, services and tasks of this installation, and what to check before production. See [Everything an app changes](#everything-an-app-changes) |
| Commands | Install, uninstall and repair command, detection rules and cleanup, each with a score in small print. See [Commands](#commands) |
| Logs & solution | The cause, the steps with a source for each step, the logs read, the decisive log lines, the articles and the AI opinion. See [Logs & solution](#logs--solution) |
| Log map | A picture of every log that was read. Click a log to see its lines and copy them. The log with the error is red. See [Log map](#log-map) |
| Download logs | Saves all logs and information about this app in a new folder on the desktop and opens it. See [Download logs](#download-logs) |
| Ask AI | For a failed app. **Settings** > **AI settings** sets up the local AI or Copilot |

The tab **Changes** also has:

- **What was checked:** every log, event log, registry key and folder the tool looked at, with the number of hits. If nothing was installed, it says why.
- **Compare with the last version:** what changed between the two newest recorded installations of the app: files, DLL versions, services, tasks, uninstall entries, firewall rules, recommended detection rule. If the app ID changed, the tool matches by name.

**Settings** (button at the top): all tools and settings of the tool. See [Settings](#settings).
**Analyze logs of another machine** (button next to it): see [below](#analyze-logs-of-another-machine).
**About** (next to the name): version and developer.

Pages, lists and messages move softly, and the mouse wheel glides. If animations are turned off in Windows (**Settings > Accessibility > Visual effects**), everything changes at once.

| Key | Action |
| --- | --- |
| Ctrl+F | Search |
| Esc (in the search box) | Clear the search |
| F5 | Analyse again |

### Download logs

The button works for every app, also while it is still installing. The folder is called `<app name>_logs_<date>-<time>`.

| In the folder | Content |
| --- | --- |
| `Report.html` | Full report: result, reason, what to do, logs & solution, package check, timeline, events, registry status, app details |
| `Logs and solution.txt` | The tab Logs & solution and the package check, as text |
| `Tool errors.log` | Errors of the tool itself, if any. No passwords, names masked |
| `Information.txt` | App, result, computer, Windows and Intune agent version, and what could not be read |
| `Intune logs` | All Intune Management Extension logs of the last days (`-LookbackDays`, normally 7) |
| `Configuration Manager logs` | Only for Configuration Manager apps: the lines about this app from `AppEnforce.log`, `AppDiscovery.log` and `AppIntentEval.log`. Passwords in install commands are hidden |
| `Installer logs` | MSI, PSADT and other installer logs of this app |
| `Event logs` | Device Management, Application, System, AppLocker, App Control, Defender and AppX as `.evtx`, and the events around the installation for Excel |
| `Installed programs.csv` | All installed programs with version |
| `..._changes.html` and `.csv` | Everything the installation changed, if the tool recorded it |

- Start the tool as administrator to get everything. When the window runs as another administrator account than the signed-in user, the folder goes to `C:\Program Files\IntuneAppWatch\Downloaded logs` instead of that user's desktop, because only administrators can change it there.
- Another folder instead of the desktop: `-LogFolder D:\Logs`.
- The files contain names of computers, users and apps, and install commands. Read them before you give them to others.

### Notifications and feedback

**Notifications.** Windows tells you when an app was installed, removed or failed, also when the window is behind other windows. Click the notification to open the app.

- You only get results of installations that end while the tool runs, not of the regular Intune checks.
- Switch off: **Settings** > **Notifications**, or start with `-NoNotice`. "Do not disturb" in Windows hides them too.

**Feedback.** **Settings** > **Feedback**. Write what went wrong or what would help. Your mail app opens with a finished mail to the developer. You click Send there.
The tool sends nothing by itself. It adds only its version, the Windows build, the PowerShell version, and if it runs as administrator.

## The console version

`Start-IntuneAppWatch-Console.cmd` does the same without a window. For administrator rights, right-click it and select **Run as administrator**.

At the start the tool asks what you want to do:

| Answer | What happens |
| --- | --- |
| 1 | Live: a list of every app that Intune downloads, installs or removes on this device |
| 2 | One app: type its name, and the tool watches only this app |
| 3 or Enter | Both, in two windows |
| An app name | Same as 2. One word is enough. The tool shows what it found and you confirm |
| Q | Quit |

- No question at the start: add `-View Both`, `-View Live` or `-View App`.
- With two windows, type a number in the live window. The other window analyses this app, and the live list keeps running. If you closed the other window, it opens again.

### Live window

It keeps watching by itself. You do not need to type anything. Start the app in the Company Portal or sync the device, and it appears.
The clock at the top moves every second. "Latest activity" shows what happened last. While an installer runs, you see how many files it has written so far.

| Type in the list | What it does |
| --- | --- |
| A number | In-depth analysis of this app |
| One word of the app name | In-depth analysis, also for an app that is not in the list yet. See [Finding an app](#finding-an-app) |
| L and a number, for example L2 | Everything this app changed on the device, with a report |
| L | The same for the newest installation |
| T | Analyze app before packaging: record a setup that you start yourself, without Intune |
| C | AI settings: set up the local AI, or sign in to Copilot |
| ? | All known errors |
| Q | Quit |

### In-depth analysis

| Key | What it does |
| --- | --- |
| B or Esc | Back to the list, or another app |
| R | Analyse again |
| L | Everything this app changed, with a report |
| F | Write down how you fixed the error |
| T | Note on this test run (only after a tested result) |
| C | Ask an AI about this error. If none is set up, the tool offers it |
| Q | Quit |

- With one window, the tool keeps watching the other apps while you look at one. It tells you when one of them changes.
- "Seen in" shows the source: Log (Intune logs), SCCM (Configuration Manager log), Event (Event Viewer), Reg (registry).
- MSIX line-of-business apps and Microsoft 365 Apps are not in the list. Other parts of Windows install them.

## Without administrator rights

- Logs, installer logs, detection rules, articles, AI and database work the same.
- Only the Intune status in the registry cannot be read. The report tells you if an event log could not be read either.
- If the tool folder is write-protected, reports, database and lists of changes are saved in `%LOCALAPPDATA%\IntuneAppWatch`.
- With the background recorder the Intune status and the full list of changes are there too.

### Background recorder

The Intune package installs a scheduled task, "Intune App Watch recorder". It runs as SYSTEM from the start of Windows, so the engineers need no administrator password and the tool does not have to be open.

- It writes down what every Intune installation changes, keeps the package scripts and copies the Intune status from the registry. The window shows it about one to two minutes after an installation.
- It only reads the device. It runs no installation, no detection script, no web search and no AI, and it sends nothing.
- It writes only to the tool folder: `Changes\<computer name>`, `Recorder` and `Logs`. Only administrators can change these files.
- Passwords and keys are hidden by their name. Records older than 90 days are deleted, and only the newest 10 of every app are kept.
- A record can contain file names of other users of the device. Only administrators can read the records, unless the install option `-ReadGroup` names a group. Values in the registry of a user, and secrets in variables and autostart commands, are not written down: the record only says that they changed.
- If it stops, Windows starts it again within 15 minutes. Until then the window records by itself while it is open.
- **Settings > Self-check** shows if it works.
- The copy of the tool that you start from a folder has no recorder.

#### Pause the recorder

Closing Intune App Log Analyzer+AI does not stop the recorder. To stop it for some time, click **Pause recorder** at the bottom left, or **Settings > Pause recorder...**. Choose 1 hour, 2 hours, 8 hours or until the next restart.

- While it is paused, a yellow bar shows until when. Installations are not recorded in that time, also not by an open window.
- It starts again by itself, at the latest after 8 hours, and always after a restart. **Start recorder again** in the yellow bar starts it at once.
- In 24 hours it can be paused for at most 8 hours in total.
- A pause during an installation: the list of changes of that app is marked as not complete. An app that was installed during the pause says "Not recorded".
- Only the group that your IT chose in the Intune package can pause it. For others the button is grey. Without a group only administrators can, in a window that was started as administrator.
- The window can only say "pause" with one of these times, or "start again". It never gets rights on the task, the scripts or the records. Each pause is written to `Recorder\recorder.log`, without the name of the user.

## Apps of Configuration Manager

On co-managed devices the Company Portal also shows Configuration Manager (SCCM) apps. The app details say **Management Service: Configuration Manager**.
The Intune logs contain nothing about them. So the tool reads `C:\Windows\CCM\Logs\AppEnforce.log`: installation, repair, uninstallation, exit code and detection.

- **Repair** in the Company Portal only runs the repair command of the app. It does not install the app again. The result shows this command.
- The app appears when its installer starts. The download before that, the requirements and the rules of the detection method are not shown.
- Classic packages and task sequences are not in the list.

## Finding an app

You do not need the full name. Type one word, for example `launcher`:

- One app found: press Enter to confirm, or `N`.
- Several apps found: type the number, or one more word to make the list shorter.
- Nothing found: the tool shows similar names. It knows other spellings (`7zip`), first letters (`vsc`) and small typing errors.

Intune writes the name of an optional app to the logs only after you click Install in the Company Portal, sometimes minutes later.
Until then the tool waits and shows every app that Intune starts to work on. If the app has another name in Intune, press `Y` at the right one.

## What you get

| Result | Meaning |
| --- | --- |
| SUCCESS | Installed and detected. It also tells you when the installer did not run because the app was already there |
| FAILED | The reason, the lines from the installer log, what to do, and articles for this error |
| IN PROGRESS / WAITING | Download, installer, retry, or the 24 hour retry rule of Intune |
| NOT APPLICABLE | Requirement rule or assignment filter |
| NOT ASSIGNED / REPLACED | Only a dependency, or a newer app supersedes it |

For every app you open, a full HTML report is saved in `Reports`.

## Everything an app changes

With the [background recorder](#background-recorder) every installation is recorded. Without it, keep the live window open while Intune installs. About one to two minutes after the end, the list of changes is saved.
The analysis then shows it. `L` creates a report with a filter and an Excel list (CSV) in `Reports`.

| What | Details |
| --- | --- |
| Files | Every new, changed and removed file on all local drives, with folder, size and time. Programs and DLLs also with version, manufacturer, 32 or 64 bit, and if they are signed |
| Registry | New, changed and removed keys of the machine and the signed-in users, with their values |
| System | Installed programs, services, drivers, scheduled tasks, autostart, PATH and variables, firewall rules, certificates, printers, files that wait for a restart |
| For your package | Recommended detection rule, uninstall command, needed disk space, duration |
| Check before production | For example an updater of its own, DLLs written after the installer returned, files in one user profile only, replaced system files, open ports, a needed restart |
| After an uninstallation | What the app left behind. For this the tool must have recorded the installation before |

**Test a setup before you build the package:** type `T` (window: **Settings** > **Analyze app before packaging**). Enter a name, then choose how the setup starts:

| Choice | What happens |
| --- | --- |
| 1 (Enter) | You start the setup yourself. Wait for READY, start it, and press Enter when it has finished |
| 2 | The tool starts your command as SYSTEM, the way Intune does: in the package folder, without a window, in a 32-bit process on 64-bit Windows, with the time limit you give. Enter the package folder (the `-c` folder of IntuneWinAppUtil), the command exactly as for Intune, and if it is the install or the uninstall command. Needs administrator rights |

- The command runs through `cmd.exe /c`, so `%VARIABLES%` are expanded and `& | < >` outside quotes work as in cmd. Intune does not expand variables in the uninstall command: put such a command in a script of the package.
- With choice 2 the tool first checks the command like the package check does (quotes, Sysnative, variables in the uninstall command), then shows the exit code and what Intune does with it under the default return codes. Esc stops the run.
- Like Intune with IMECache, the tool first copies the package folder to `C:\Program Files\IntuneAppWatch\Run`, a folder only SYSTEM and administrators can change, and runs it there. A share or a mapped drive works too. A one-time scheduled task for SYSTEM runs the command, and the task and the copy are deleted afterwards. The background recorder never runs commands.
- After both choices the recommended detection rule is tested on this device at once, as Intune tests it after the installer: after an installation it must find the app, after an uninstallation the rule of the last recorded installation must not find it any more. The result is in **For your package** and in the report.

Do the same with the uninstallation and the same name. You then see what stays on the device.

Good to know:

- Windows does not say which program made a change. The list contains everything that happened during the installation. Known places of Windows, virus scanners and browsers are left out, or only marked in the Excel list. Do not work with other programs on the VM during a test.
- If nothing was recording during the installation, `L` searches the drive and the registry for that time. Removed files, removed keys and earlier values are then missing.
- Without the background recorder, start the tool as administrator. Otherwise some protected registry keys and other users are missing.
- Values that look like a password or license key are hidden by their name. Read a report before you give it to others.
- The lists are in `Changes\<computer name>`, the newest 10 of every app. They are not sent to the internet or to an AI.
- Switch off: `-NoChanges`.

## Suspected file

When an installer fails, the analysis names the suspected DLL or file in one line, for example:
`VCRUNTIME140.dll was not found when ContosoSetup.exe started.`

Below it you see where the name comes from and how certain it is. You also see what the file tracking knows: installed by the app, never written, or written and removed again. Version and 32 or 64 bit are shown too.

| Certainty | Meaning |
| --- | --- |
| High | Windows or the installer itself names this file, for a program of this app |
| Medium | The file is named, but the link to the failure is not proven. For example the file in which the installer crashed |
| Low | Named at the same time, perhaps by another program |

The name comes only from these sources:

- Event Viewer: Application Popup ("The code execution cannot proceed because ... was not found"), Application Error, .NET Runtime, SideBySide, MsiInstaller, AppLocker, App Control and Defender
- Installer logs: MSI errors such as 1722, 1723 and 1904, and lines that report a missing file

**If nothing names a file, the tool says so.** It does not guess. It shows how to find the file with Process Monitor.

- For well-known files, such as the Visual C++ runtimes, the tool says which package brings them.
- Copilot or the local AI gets these facts and explains them, also when articles for the error code exist. If the AI names a file that is in no log, the tool marks it.
- Windows writes the Application Popup event only when it shows the message. Some installers suppress it. Then only the exit code is left, for example `0xC0000135` for a missing DLL.

## Commands

The tab right of **Changes**. It shows what the package runs, from the Intune policy and the logs of this device. The tool does not open the package and does not guess files.

| Block | Content |
| --- | --- |
| Commands | Install, uninstall and repair command (secrets masked), run as, maximum run time, and a score from 0 to 100 |
| Detection | Every rule and its result on this device, and a score from the weak points the package check found |
| Hooks of PSAppDeployToolkit 3 or 4 | Only for PSADT apps: the phases of the version and its cleanup functions |
| Hooks used in this run | Phase, function, command and exit code from the toolkit log of this attempt. Cleanup functions are marked |
| Cleanup | What an uninstallation left behind, and what the package check says about the uninstall command |
| AI suggestions | After **AI suggestion**: an AI score per command and up to 5 improvements |

![Commands tab](docs/commands-tab.png)

**Download** saves a folder `<app>_commands_<date>-<time>` on the desktop (or in `-LogFolder`):

| File | Content |
| --- | --- |
| `Commands.txt` | The tab as text: commands with scores, detection, PSADT hooks, cleanup |
| `Intune settings.json` | Install and uninstall command, return codes, requirement and detection rules, as Intune sent them |
| `Detection script.ps1`, `Requirement script.ps1` | The scripts from the Intune policy, if the app uses them |
| `Package scripts` | `Invoke-AppDeployToolkit.ps1` or `Deploy-Application.ps1`, config, strings, own extensions and other script files of the package |
| `PSADT log of this run` | The toolkit log of the last attempt |
| `Read me.txt` | What is in the folder, and what is missing and why |

- Intune deletes the package (`C:\Windows\IMECache\<app id>_<revision>`) after the installation. The background recorder keeps the script files while Intune installs. Without it, start the tool **as administrator before** the installation. They are kept in `Changes\<computer>\Package scripts`. The toolkit module itself and binaries are not kept.
- Passwords and keys are masked in every file. Read the files before you give them to others.

- The score in small print uses the rules of the package check: silent switch, log switch, quotes, paths, secrets, uninstall by product code.
- PSADT 3 phases are in `Deploy-Application.ps1`, PSADT 4 phases in `Invoke-AppDeployToolkit.ps1`. Without a toolkit log the tab says so, and where it looked.
- **AI suggestion** asks Copilot (if signed in) or the local AI, never by itself. It gets masked facts (E) and article excerpts (A). Each idea names its source and is "not verified". Unsafe advice is removed.
- **What is sent to the AI** saves the exact text. `-Ai Off` hides the button.
- The score of the tool is the reference. The AI score is a second opinion.

## Logs & solution

The tab right of **Commands**. It works without internet and without AI. For a failed app it fills by itself: first the logs, then the articles, then the AI answer.

| Block | Content |
| --- | --- |
| Solution | The cause in one sentence. The steps, most likely fix first. Commands to copy. The certainty (high, medium, low) and why. Every step names its source: a log line, a Microsoft article, a blog, a fix from your database, or the AI |
| What is known, and the next test | What the logs prove, what is not the cause, and the next test with the real command of the app, ready for `psexec`. The tool never ends with "unknown" |
| Logs analysed | Closed at first: click the title to open it. One line per log: time range, lines read, lines about this app, errors |
| Decisive lines | The lines that decide the result, in time order, with file and line number. The first real error is marked |
| Not analysed | Logs that were missing or not readable, and why. "Not checked" is never shown as "nothing found" |
| Articles reviewed | Title, link, source, date, the sentence that fits, what it recommends, and if it fits this case and why. An article does not count only because the number appears in it |
| AI opinion | Which AI and model, its answer and certainty, always "not verified". See [How the AI is asked and checked](#how-the-ai-is-asked-and-checked). Logs win over Microsoft, Microsoft over blogs, blogs over AI |
| Did it help? | **It worked** and **Did not help** are saved in the database, with the app version. A fix that worked comes first next time |

- Every step keeps its origin: the kind of source and the exact log line, note or article.
- **What is sent to the AI** shows the exact text, with masked names. An AI answer is never run.
- For apps that worked or are still waiting, the tab invents no problem. It shows what was read, any warnings, and **Ask AI** for a second opinion.
- App types: Win32 apps, Store apps (WinGet), MSI line-of-business apps and Configuration Manager apps.
- Installer types: PSAppDeployToolkit 3 and 4, MSI, Inno Setup, NSIS, InstallShield, WiX Burn, MSIX/AppX, Store and WinGet.
- For PSADT it shows phase, command, exit code and the lines before the first error, also from logs in subfolders. For MSI it shows the failed action and custom action, with its message.
- The type comes from the installer log, else from the install command. Each type has its log places, exit codes and silent switches, with the source.
- Detection scripts are summed up in plain words. The result comes from what Intune logged. The script is never run.
- Without an error code, the article search uses the words of the error line and the installer type. Names of the device, the user and the company, paths and IDs are removed. The app name is sent only with `-IncludeAppName`.

### Log map

The last tab. The app is in the middle, and every log that was read is linked to it: Intune logs, installer logs and event logs.

| Colour | Meaning |
| --- | --- |
| Red | The first real error is in this log. It is open when you come to the tab |
| Yellow | The log has errors, but not the first one of this app |
| Green | The log has lines about this app and no errors |
| Grey | The log was read and has nothing about this app |

- **Click a log** to see its lines, with time and line number. The error line is marked.
- **Copy lines** copies all lines shown. To copy a part, select it and press Ctrl+C. Passwords are masked.
- **Open the log file** opens the full log in Notepad.
- **Share the map** saves one HTML file in the folder `Reports` and opens it. Send it to any packager: a click on a log works there too, without this tool. Add `#log1` to its address to open one log directly. The file has names of computers and users, so read it before you send it.
- The same map is in the report and in **Download logs**.
- A log shows at most 300 lines: the ones around the error, all errors that fit, then the newest. The tab says how many were left out. Up to 14 logs are in the picture. The others are listed below it, and so are the logs that could not be read.

### Certainty rules

The certainty comes from fixed rules, never from how sure an AI sounds. The first rule that is met decides. The tool shows the number of the rule and the other rules that were also met. **Settings > Certainty rules** shows the same table.

| # | Certainty | Rule |
| --- | --- | --- |
| 1 | high | You confirmed a fix with "It worked" for the same specific error, the same app and the same version |
| 2 | high | AppLocker or App Control logged a block of a file of this app in the attempt time. A file of this app is: its package folder, its setup file, its product code, or a file that this attempt wrote. Blocks of other programs are shown, but never as the cause |
| 3 | medium | The MSI log names error 1720 or 1722: a custom action of the vendor failed |
| 4 | high | The MSI log of this attempt names a Windows Installer error |
| 5 | high | Detection stage: the detection rule was compared with this device and does not match |
| 6 | high | A log names the file that is missing, locked or blocked |
| 7 | high | The Store search found no package with this ID |
| 8 | medium | You confirmed a fix before, but for an error that is not specific (for example a plain 1603) or for another version |
| 9 | medium | No exit code within the time limit |
| 10 | medium | The PSAppDeployToolkit log shows the failed command, but not why |
| 11 | medium | A log names a file, with lower certainty |
| 12 | medium | Your note for the same error, not confirmed with "It worked" |
| 13 | medium | The meaning of the exit code is documented, but no installer log shows the reason |
| 14 | medium | An article describes the same error, but no log of this attempt confirms it |
| 15 | low | No log names the reason |

### How the AI is asked and checked

The AI gets numbered facts: **E** from this device, **A** from articles. The result that the tool itself found has no number, and what the tool ruled out is no proof for a cause. Its rules:

1. E facts win. An article only explains, it never proves.
2. Exit code 0 is not "installed". Only the detection rule says that.
3. Name the failure and the cause separately. If the cause is not in the facts, say so.
4. Every step must fix or test the cause. No general advice.
5. High certainty only when a log line names the cause.
6. No invented codes, files or links. Never turn off security software.

The tool then checks the answer. It warns about a cause taken only from an article, lowers the certainty by the rules above (never raises it), marks steps without a log line as a guess, and removes invented links, codes and file names.

## Package check

Shown below the result of an Intune app. Every finding has a severity, the evidence and the fix. The answer is **Ready for production**, **Ready with remarks** or **Not ready**.

It checks:

- Detection rule: exact version, older versions, script without output
- Install command: silent, password or key in readable form, wrong file name, no log
- Uninstall command, return codes and restart behaviour, SYSTEM or user
- Requirements, dependencies and supersedence
- Upgrade: the replaced app still detected, two versions installed
- Signatures and runtimes of what was installed, and the install time

A check that could not run is listed as **not checked**, never as passed. A password is reported, but never shown.

### When is a package "Ready for production"?

One test is not enough. The tool must have seen these three runs on a test device, in this order:

1. **Install** the app while the tool runs.
2. **Uninstall** it while the tool runs. The tool then knows what is left behind.
3. **Install it again**, and start the app once.

- Only runs of the **same app ID and the same revision** count. After a change of the app in Intune, test it again.
- If the newest uninstall or install failed, an older good run does not count.
- An install run cannot know what is left behind, and an uninstall run cannot check signatures. The tool takes these results from the newest saved run of the other kind and shows its date.
- Without these three runs the best answer is **Ready with remarks**. The line **Lifecycle** names what is missing.

## Settings

The **Settings** button at the top of the window opens these tools:

| Settings | What it does |
| --- | --- |
| Known errors on this machine | Errors of the apps tested on this computer, how often they happened, and the fixes that worked |
| Device overview | How many apps work, failed, wait, are unclear or are not for this device, grouped by reason, and the apps to look at first. **Save as HTML and CSV** writes both to the reports folder |
| Self-check | What the tool can read and use on this device. See [Self-check](#self-check) |
| Certainty rules | The 15 fixed rules for high, medium and low. See [Certainty rules](#certainty-rules) |
| Analyze app before packaging | Records what a setup that you start yourself changes, without Intune. See [Everything an app changes](#everything-an-app-changes) |
| AI settings | Sets up the free local AI or Copilot. See [AI settings](#ai-settings-optional) |
| Reports folder | Opens the folder with the saved reports |
| Feedback | A finished mail to the developer. See [Notifications and feedback](#notifications-and-feedback) |
| About | Version and developer |
| Notifications | Windows notifications on or off |

Every tested run is still saved on this computer, with the facts for an approval (tested as, run as, Windows build, Intune agent version, SHA-256 of the report). With `-EvidencePath \\server\share\Evidence` every run is also written there as a JSON file. Never share one SQLite database between VMs.

### Analyze logs of another machine

The button **Analyze logs of another machine**, next to **Settings**, opens logs of another device in a second window: a diagnostics ZIP from Intune ("Collect diagnostics"), a Download logs folder, or copied Intune logs. Choose the ZIP, or AppWorkload.log or Information.txt of the copied logs.

- The name of the other device is always at the top of the window, in the window title and in the report, with the day the logs were collected. It comes from `Information.txt`, the name of the ZIP, or the event logs.
- The second window opens at once and shows each step: unpacking, reading the logs, then the app list.
- Only the files the tool reads are unpacked: Intune logs, event logs, registry exports and the app logs of Configuration Manager. For a 1 GB diagnostics package that is about 200 MB. The list is ready after about 15 seconds.
- The ZIP is unpacked to `%TEMP%\IntuneAppWatch\Collected`. The ZIP itself is not changed. Opening the same ZIP again skips the unpacking.
- Event logs (.evtx), registry exports (.reg) and "Installed programs.csv" are labelled "from the collected package".
- Copied logs never go into the database of this computer. They never mark an error as solved. Times are shown as written in the logs. The tool names the time zone of the other device when `Information.txt` has it. "Now" is the last line of all copied logs.
- If the second window cannot start, the first window says so.
- In the console: `-LogPath`. See [Options](#options).

## Self-check

**Settings > Self-check**, or `.\app\Watch-IntuneApp.ps1 -SelfCheck` in the console. It checks:

- Are the Intune logs readable? Does the tool run as administrator? Does the background recorder work?
- Which event logs are readable? Does the internet work? Which AI is ready?
- Is the database open? Does Windows block a script? Are there errors of the tool?

Errors of the tool are written to `Logs\IntuneAppWatch-errors.log` in the tool folder: at most 512 KB, without passwords, with masked names.

## What is checked

- All Intune Management Extension logs, including rotated ones
- Configuration Manager: `AppEnforce.log`, including rotated ones
- Download progress from Delivery Optimization
- Installer logs (MSI, PSAppDeployToolkit, Inno Setup, WiX Burn, InstallShield, others) in the Intune log folder, in `C:\Windows\Logs\Software` with subfolders, and new files in `C:\Windows\Temp` from the time of the installation
- Event Viewer: Device Management, MsiInstaller, application crashes, messages about missing DLLs, AppLocker, App Control, Defender, AppX
- Registry: Intune app status, MSI line-of-business apps, installed programs
- Detection rules: file, registry and MSI rules are tested live. Detection scripts are shown, not run.

**Articles.** The tool searches Microsoft Learn, Microsoft Q&A, MVP blogs, community blogs and the PSADT forum.

- Only the error code and general words are sent.
- An article counts only when it names the error in connection with installing an app. It does not count when the number only appears in a list or in another product.
- Sources that did not answer are listed.

## AI settings (optional)

You have two choices: [Copilot](#copilot-sign-in-once) (license and sign-in) or the [local AI](#local-ai-free-no-sign-in) (free, no sign-in).
Set it up in the window with **Settings** > **AI settings**, or in the console with `C` in the list.

- If you signed in to Copilot, Copilot is asked first.
- `-Ai Local` uses only the local AI and never Copilot. `-Ai Off` uses no AI at all.
- An AI answer is a suggestion and can be wrong. It is marked "not verified" and is never run.

### Copilot (sign in once)

1. Type `C` in the list, then `2`. If the GitHub Copilot CLI is missing, the tool offers to install it.
2. Choose your account and sign in yourself, in the browser.
3. The tool tests the connection. From now on you stay signed in on this computer.

If you signed in, Copilot is asked for every failed app, also when articles exist. It is also asked when you press `C` in the in-depth analysis. The answer is added to the report.

**What your company must provide**

- A GitHub Copilot license for your account, and a policy that allows the Copilot CLI.
- A Microsoft work account (choice 2) works only if your company connected Entra ID with GitHub Enterprise Managed Users. GitHub calls this a preview.
- A Microsoft 365 Copilot license alone is not enough for the sign-in in the tool. Use the browser instead: press `C` in the analysis of the app, then `3`. The tool copies the prompt and opens Copilot Chat. This needs only a work account.

**Your data**

- The tool never sees your password or the token. The Copilot CLI keeps the token in the Windows Credential Manager. If it asks to save the token as plain text instead, say no.
- Copilot gets the error, the install command, the detection rule, the suspected file with its folder and version, and log lines. Names, IDs, passwords and addresses are masked. Mask more words with `-RedactWord "CompanyA","CompanyB"`.
- The text goes to the company of the account you use. If the device belongs to another company, check that this is allowed.
- Copilot can only answer. Files, commands and web access are switched off.
- The sign-in belongs to one Windows user. If you start the tool with another administrator account, sign in there too.
- Sign out: type `C` in the list, then `2`, then `S`.

### Local AI (free, no sign-in)

An AI model runs on the VM itself. No license, no sign-in, and your logs do not leave the device.

1. Type `C` in the list, then `1`. In the window: **Settings** > **AI settings**.
2. The tool asks before it installs Microsoft Foundry Local with winget. This is a preview version from Microsoft.
3. Choose a model. The tool shows the size and the license of each model and marks the one that fits the memory of this computer.
4. The tool downloads the model and tests it with a short question. After that it is used automatically.

With Foundry Local 0.14 or newer the tool downloads only the version for the processor (CPU), because on some graphics chips a model writes unreadable text or the AI program crashes. A version for the graphics chip that is already on the computer is not used.

| Model | Download (CPU) | Good for |
| --- | --- | --- |
| `phi-4-mini` | 4.8 GB | Best explanations. Advised from about 10 GB memory |
| `qwen2.5-1.5b` | 1.8 GB | Faster, for computers with less memory |
| `qwen2.5-0.5b` | 0.8 GB | Smallest and fastest, makes the most mistakes |

#### Change the AI model

- Another model of the list: **Settings** > **AI settings** (console: `C`), then `1` and the number.
- Any other Foundry Local model: `foundry model list --variants --device cpu`, download it, then start with `-AiModel <name>` (this start only).
- The choice is saved in `%LOCALAPPDATA%\IntuneAppWatch\localai.json`. Delete it to choose again.
- Delete a model: `foundry cache list --variants`, then `foundry cache remove <name>`.

**Good to know**

- The download needs the internet and, depending on the model, up to several GB of free space. The questions work without the internet.
- An answer takes a few minutes, on a slow VM up to 15. Then the tool stops and shows what is there. Small models make more mistakes, so check the answer.
- The size of the app does not matter: the tool picks the facts that count (first error, command, rules that do not match), so the question stays short also for a big suite with huge logs.
- The first question after a restart of the computer takes longer, because Foundry Local starts first.
- If your company blocks winget, deploy "Microsoft Foundry Local" in another way. The tool finds it.
- Ollama works too: start it with any small local model, and the tool finds it.
- If you reset the VM to a snapshot, do this setup once before you take the snapshot.
- Remove it: `foundry cache remove`, then `winget uninstall Microsoft.FoundryLocal`.

## Database of known errors

The first start creates `Database\<computer name>.db` (SQLite, part of Windows, nothing to install).
Every computer gets its own file, also when the folder is copied or shared.

| | Rule |
| --- | --- |
| Saved | Results of real tests, when you open the app in the in-depth analysis. The same error with the same cause is one entry with a counter |
| Also saved | **It worked** and **Did not help** from the tab Logs & solution, and one line per test run |
| Not saved | Running or waiting apps, apps that were already installed, requirements not met, the same attempt twice, AI answers |
| Known error | After 2 tests with the same behaviour, or 3 for errors that are often temporary (1618, network) |
| Deleted | An error seen only once, without a fix or a note, after 90 days. Test runs stay |

- When the app works again, the tool saves what changed, for example the install command. Passwords and license keys are masked.
- A new version of the app still finds the old entries.
- A database of an older version is upgraded by itself (now version 3). Nothing is lost.
- If you reset the VM to a snapshot, the database, the lists of changes, the setup and the Copilot sign-in are reset too.
- To keep the database somewhere else, use `-DatabasePath`, one file per computer.

## Setup and execution policy

The scripts are not signed. The setup does two things, only for your user:

- It unblocks the files of the tool. Windows blocks files that were downloaded from the internet.
- It sets the execution policy to `RemoteSigned`. The start files also start PowerShell with `RemoteSigned`.

A Group Policy of your company has priority. With `AllSigned` or `Restricted` only your IT can allow the tool.

Undo: `Setup-IntuneAppWatch.cmd -Remove`. It also removes the certificate "Intune App Watch" that the setup of an older, signed version trusted.

## Options

```powershell
.\app\Watch-IntuneApp.ps1                                          # asks what you want to do
.\app\Watch-IntuneApp.ps1 -View Window                             # the graphical window
.\app\Watch-IntuneApp.ps1 -View Both                               # two console windows, no question
.\app\Watch-IntuneApp.ps1 "7-Zip"                                  # straight to one app
.\app\Watch-IntuneApp.ps1 "7-Zip" -Once                            # analyse once and stop
.\app\Watch-IntuneApp.ps1 "7-Zip" -LogPath D:\Logs -Once           # logs copied from another device
.\app\Watch-IntuneApp.ps1 "7-Zip" -LogPath D:\DiagLogs.zip -Once   # diagnostics ZIP of Intune
.\app\Watch-IntuneApp.ps1 -ShowDatabase                            # known errors of all apps
.\app\Watch-IntuneApp.ps1 -SelfCheck                               # what works on this device
.\app\Watch-IntuneApp.ps1 "7-Zip" -DatabasePath \\server\share\my.db
.\app\Watch-IntuneApp.ps1 -View Window -EvidencePath \\server\share\Evidence   # one JSON file per test run
```

| Option | What it does |
| --- | --- |
| `-View Live`, `-View App` | Start the live list or one app, no question |
| `-LogFolder D:\Logs` | Folder for **Download logs** instead of the desktop |
| `-LookbackDays 14` | Days of Intune logs to read (normally 7) |
| `-IncludeAppName` | Also send the app name to the article search |
| `-NoChanges` | Do not record what an installation changes |
| `-NoNotice` | No Windows notifications |
| `-Ai Auto\|Always\|Copilot\|Local\|Off` | Which AI to use. `-Ai Local` never uses Copilot. `-Ai Off` uses no AI at all |
| `-AiModel qwen2.5-7b` | Local AI model for this start only |
| `-RedactWord "MyCompany"` | Mask more words |
| `-NoWeb`, `-NoDatabase` | See `Get-Help` |

All options: `Get-Help .\app\Watch-IntuneApp.ps1 -Full`

## Tests

`Invoke-Pester .\tests` (Pester 5), in Windows PowerShell 5.1 and PowerShell 7. The tests use made-up apps only. They include test logs for each kind of failure, and AI answers with an invented link, an invented code, an injected instruction, an empty answer and a timeout.

## Note

This is a community tool. It is not a product of Microsoft and comes without support or warranty. Test it on a test device first.
Reports, lists of changes and the database can contain device names, user names and app names. Do not publish them. `.gitignore` keeps these folders out of the repository.

## License

MIT, see [LICENSE](LICENSE).
