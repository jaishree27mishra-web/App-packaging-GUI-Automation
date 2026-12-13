# Intune App Watch

by Jaishree

Shows live which apps Intune downloads and installs on this device. Pick one, and the tool tells you why it failed or succeeded.
It also notes everything an installation changes: files, DLLs, registry keys, services, tasks and more.
It only reads. It never changes Intune, logs or the app.

## First time on a computer

1. Copy this folder to a local drive of the test VM, for example `C:\Tools\IntuneAppWatch`.
   From GitHub: **Code > Download ZIP**. Right-click the ZIP file, open Properties, select **Unblock**, then extract it there.
2. Double-click `Setup-IntuneAppWatch.cmd`. No administrator rights needed.
3. Windows asks if you trust the certificate "Intune App Watch (self-signed)". Click Yes.

The scripts are signed with a self-signed certificate. If you prefer not to trust it, read the scripts and sign them yourself, see [Signature and execution policy](#signature-and-execution-policy).

## Start

Double-click one of these files:

- `Start-IntuneAppWatch.cmd`: the window, with administrator rights, full analysis
- `Start-IntuneAppWatch-NoAdmin.cmd`: the window, without administrator rights, no prompt
- `Start-IntuneAppWatch-Console.cmd`: the version without a window, everything as text

## The window

The window is made with WPF, which is part of Windows. Nothing is installed. It follows the light or dark mode of Windows.

- **Left:** every app that Intune or Configuration Manager installed, repaired or removed in the last days. The newest is at the top, running apps have a moving dot.
- **Find an app:** one word is enough, the list gets shorter while you type. Click the right app. See [Finding an app](#finding-an-app)
- **Result:** why the app failed or succeeded, what to do, the suspected file, the package check and your own notes
- **Timeline:** what Intune did, newest first
- **Changes:** files, DLLs, registry keys, services and tasks of this installation, and what to check before production. Below it **What was checked**: every log, event log, registry key and folder the tool looked at, with the number of hits. If nothing was installed, it says why
- **Logs & solution:** the cause, the steps with a source for every step, the logs that were read, the decisive log lines, the articles and the AI opinion. See [Logs & solution](#logs--solution)
- **Download logs:** saves all logs and information about this app in a new folder on the desktop and opens it. See [Download logs](#download-logs)
- **Ask AI:** for a failed app. The menu **...** > **AI help** sets up the local AI or Copilot
- **Menu ...:** known errors, device overview, test record, open copied logs, self-check, track own setup, AI help, reports folder, feedback, notifications on or off

When an app starts and no other app is open, the window opens it by itself. Keys: Ctrl+F = search, Esc = clear the search, F5 = analyse again.

### Download logs

The button works for every app, also while it is still installing. The folder is called `<app name>_logs_<date>-<time>`.

| In the folder | Content |
| --- | --- |
| `Report.html` | The full report: result, reason, what to do, logs & solution, package check, timeline, events, registry status, app details |
| `Logs and solution.txt` | The content of the tab Logs & solution and the package check as text |
| `Tool errors.log` | Errors of the tool itself, if there were any. Without passwords and with masked names |
| `Information.txt` | App, result, computer, Windows and Intune agent version, and what could not be read |
| `Intune logs` | All logs of the Intune Management Extension of the last days (`-LookbackDays`, normally 7) |
| `Configuration Manager logs` | Only for apps of Configuration Manager: the lines about this app from `AppEnforce.log`, `AppDiscovery.log` and `AppIntentEval.log`. Passwords in install commands are hidden |
| `Installer logs` | MSI, PSADT and other installer logs of this app |
| `Event logs` | Device Management, Application, System, AppLocker, App Control, Defender and AppX as `.evtx`, and the events around the installation for Excel |
| `Installed programs.csv` | All installed programs with version |
| `..._changes.html` and `.csv` | Everything the installation changed, if the tool recorded it |

Start the tool as administrator to get everything. Another folder instead of the desktop: `-LogFolder D:\Logs`.
The files contain names of computers, users and apps, and install commands. Read them before you give them to others.

### Apps of Configuration Manager

On co-managed devices the Company Portal also shows apps of Configuration Manager (SCCM). In the app details it says **Management Service: Configuration Manager**.
The Intune logs contain nothing about them, so the tool reads `C:\Windows\CCM\Logs\AppEnforce.log` for these apps: installation, repair and uninstallation, exit code and detection.

- **Repair** in the Company Portal only runs the repair command of the app. It does not install the app again. The result shows this command.
- An app of Configuration Manager appears when its installer starts. The download before that, requirements, and the rules of the detection method are not shown.
- Classic packages and task sequences are not in the list.

### Windows notifications

Windows tells you when an app was installed, removed or failed, also when the window is behind other windows. Click the notification to open the app.
You only get results of installations that end while the tool runs, not of the regular checks of Intune.
Switch off: menu **...** > **Notifications**, or start with `-NoNotice`. "Do not disturb" in Windows hides them too.

### Feedback

Menu **...** > **Feedback**: write what went wrong or what would help. Your mail app opens with a finished mail to Jaishree (`jaishree-singh@hcl.com`), and you click Send there.
The tool sends nothing by itself. It adds only its version, the Windows build, the PowerShell version and if it runs as administrator.

## The console version

`Start-IntuneAppWatch-Console.cmd` does the same without a window. For administrator rights, right-click it and select **Run as administrator**.

The tool asks what you want to do:

| Answer | What happens |
| --- | --- |
| 1 | Live: a list of every app that Intune downloads, installs or removes on this device |
| 2 | One app: type its name, and the tool watches only this app |
| 3 or Enter | Both, in two windows |
| An app name | Same as 2. One word is enough, the tool shows what it found and you confirm |

With two windows, type a number in the live window. The other window analyses this app, and the live list keeps running.
If you closed the other window, it opens again. No question at the start: add `-View Both`, `-View Live` or `-View App`.

### Live window

The window keeps watching by itself. The clock at the top moves every second, and "Latest activity" shows what happened last.
You do not need to type anything. Start the app in the Company Portal or sync the device, and it appears.
While an installer runs, you see how many files it has written so far.

| Type in the list | What it does |
| --- | --- |
| Number | In-depth analysis of this app |
| One word of the app name | In-depth analysis, also for an app that is not in the list yet. See [Finding an app](#finding-an-app) |
| L and a number, for example L2 | Everything this app changed on the device, with a report |
| L | The same for the newest installation |
| T | Track a setup that you start yourself, without Intune |
| C | AI help: set up the local AI, or sign in to Copilot |
| ? | All known errors |
| Q | Quit |

### In-depth analysis

| Key | What it does |
| --- | --- |
| B | Back to the list, or another app |
| R | Analyse again |
| L | Everything this app changed, with a report |
| F | Write down how you fixed the error |
| C | Ask an AI about this error. If none is set up, the tool offers it |
| Q | Quit |

With one window, the tool keeps watching the other apps while you look at one, and tells you when one of them changes.

"Seen in" shows where the information comes from: Log (Intune logs), SCCM (Configuration Manager log), Event (Event Viewer), Reg (registry).
MSIX line-of-business apps and Microsoft 365 Apps are not in the list, because other parts of Windows install them.

### Without administrator rights

Logs, installer logs, detection rules, articles, AI and database work the same.
Only the Intune status in the registry cannot be read. The report tells you if an event log could not be read either.
If the tool folder is write-protected, reports, database and lists of changes are saved in `%LOCALAPPDATA%\IntuneAppWatch`.

## Finding an app

You do not need the full name. Type one word, for example `launcher`:

- One app found: press Enter to confirm, or `N`.
- Several apps found: type the number, or one more word to make the list shorter.
- Nothing found: the tool shows similar names. It knows other spellings (`7zip`), first letters (`vsc`) and small typing errors.

Intune writes the name of an optional app to the logs only after you click Install in the Company Portal, sometimes minutes later.
Until then the tool waits, and shows every app that Intune starts to work on. If the app has another name in Intune, press `Y` at the right one.

## What you get

| Result | Meaning |
| --- | --- |
| SUCCESS | Installed and detected. It also tells you when the installer did not run because the app was already there. |
| FAILED | The reason, the lines from the installer log, what to do, and articles for this error |
| IN PROGRESS / WAITING | Download, installer, retry, or the 24 hour retry rule of Intune |
| NOT APPLICABLE | Requirement rule or assignment filter |
| NOT ASSIGNED / REPLACED | Only a dependency, or a newer app supersedes it |

A full HTML report is saved in `Reports` for every app you open.

## Everything an app changes

Keep the live window open while Intune installs. About one minute after the end, the list of changes is saved.
The analysis then shows it, and `L` creates a report with a filter and an Excel list (CSV) in `Reports`.

| What | Details |
| --- | --- |
| Files | Every new, changed and removed file on all local drives, with folder, size and time. Programs and DLLs also with version, manufacturer, 32 or 64 bit, and if they are signed |
| Registry | New, changed and removed keys of the machine and the signed-in users, with their values |
| System | Installed programs, services, drivers, scheduled tasks, autostart, PATH and variables, firewall rules, certificates, printers, files that wait for a restart |
| For your package | Recommended detection rule, uninstall command, needed disk space, duration |
| Check before production | For example an updater of its own, DLLs written after the installer returned, files in one user profile only, replaced system files, open ports, a needed restart |
| After an uninstallation | What the app left behind. For this the tool must have recorded the installation before |

**Test a setup before you build the package:** type `T`, enter a name, wait for READY, start your setup, press Enter when it has finished.
Do the same with the uninstallation and the same name, and you see what stays on the device.

Good to know:

- Windows does not say which program made a change. The list contains everything that happened during the installation. Known places of Windows, virus scanners and browsers are left out, or only marked in the Excel list. Do not work with other programs on the VM during a test.
- If the tool was not open during the installation, `L` searches the drive and the registry for that time. Removed files, removed keys and earlier values are then missing.
- Start the tool as administrator. Without these rights, some protected registry keys and other users are missing.
- Values that look like a password or license key are hidden by their name. Read a report before you give it to others.
- The lists are in `Changes\<computer name>`, the newest 10 of every app. They are not sent to the internet or to an AI. Switch off: `-NoChanges`

## Suspected file

When an installer fails, the analysis says in one line which DLL or file is suspected, for example:
`VCRUNTIME140.dll was not found when ContosoSetup.exe started.`

Below this line you see where the name comes from, how certain it is, and what the file tracking knows: installed by the app, never written, or written and removed again, with version and 32 or 64 bit.

| Certainty | Meaning |
| --- | --- |
| High | Windows or the installer itself names this file, for a program of this app |
| Medium | The file is named, but the link to the failure is not proven. For example the file in which the installer crashed |
| Low | Named at the same time, perhaps by another program |

The name comes only from these sources:

- Event Viewer: Application Popup ("The code execution cannot proceed because ... was not found"), Application Error, .NET Runtime, SideBySide, MsiInstaller, AppLocker, App Control and Defender
- Installer logs: MSI errors such as 1722, 1723 and 1904, and lines that report a missing file

**If nothing names a file, the tool says so.** It does not guess. It then shows how to find the file with Process Monitor.

For well-known files, such as the Visual C++ runtimes, the tool also says which package brings them.
Copilot or the local AI gets these facts and explains them, also when articles for the error code exist. If the AI names a file that is in no log, the tool marks it.

Good to know: Windows writes the Application Popup event only when it shows the message. Some installers suppress it. Then only the exit code is left, for example `0xC0000135` for a missing DLL.

## Logs & solution

The tab right of **Changes**. It works without internet and without AI. For a failed app it fills by itself: first the logs, then the articles, then the AI answer.

| Block | Content |
| --- | --- |
| Solution | The cause in one sentence, the steps with the most likely fix first, commands to copy, the certainty (high, medium, low) and why. Every step names its source: a log line, a Microsoft article, a blog, a fix from your database, or the AI |
| What is known, and the next test | What the logs prove, what is not the cause, and the next test with a command. The tool never ends with "unknown" |
| Logs analysed | One line per log: time range, lines read, lines about this app, errors |
| Decisive lines | The lines that decide the result, in the order they happened, with file and line number. The first real error is marked |
| Not analysed | Logs that were missing or not readable, and why. "Not checked" is never shown as "nothing found" |
| Articles reviewed | Title, link, source, date, the sentence that fits, what it recommends, and if it fits this case and why. An article does not count only because the number appears in it |
| AI opinion | Which AI and model, its answer and certainty, always "not verified". See [How the AI is asked and checked](#how-the-ai-is-asked-and-checked). Logs win over Microsoft, Microsoft over blogs, blogs over AI |
| Did it help? | **It worked** and **Did not help** are saved in the database. A fix that worked comes first next time |

- **What is sent to the AI** shows the exact text with masked names. An AI answer is never run.
- For apps that worked or are still waiting, the tab invents no problem. It shows what was read, any warnings, and **Ask AI** for a second opinion.
- It works for Win32 apps, Store apps (WinGet), MSI line-of-business apps and Configuration Manager apps.
- Installer types: PSAppDeployToolkit 3 and 4 (phase, command, exit code, the lines before the first error, logs in subfolders), MSI (the action that failed, the custom action and its message), Inno Setup, NSIS, InstallShield, WiX Burn, MSIX/AppX, Store and WinGet. The type comes from the installer log, else from the install command. Each type has its log places, exit codes and silent switches, with the source.
- Detection scripts are summed up in plain words. The result comes from what Intune logged. The script is never run.
- Without an error code the article search uses the words of the error line and the installer type. Names of the device, the user and the company, paths and IDs are removed. The app name is only sent with `-IncludeAppName`.

### How the AI is asked and checked

The AI gets numbered facts. **E** facts come from this device, **A** facts from articles about other devices. Then it gets six rules:

1. E facts win. An article only explains an E fact, it is never the proof.
2. The exit code of the installer and the detection result of Intune are two different things. Exit code 0 only means that the installer ended. The app is installed only when the detection rule finds it. The facts show the whole chain: exit code, what the return codes make of it, and the detection after it.
3. **FAILURE** (what the logs prove) and **CAUSE** (why it happened) are two answers. If the facts do not show why, the AI must say so.
4. Every step must fix or test the cause. No general advice such as restart or reinstall, unless a fact asks for it.
5. Fixed rules for the certainty: high only when a log line names the cause, medium when a log shows the failure and an article or the known error meaning supports the cause, low otherwise.
6. No invented codes, file names or links, and never turning off security software.

The AI also answers what is **not the cause**, one **test** that proves or disproves the cause, and for each article whether it **fits** this case. For an app that worked it is asked for risks for production, not for a fix.

The tool then checks the answer itself:

- A cause that only repeats the failure, a cause taken only from an article, and exit code 0 read as "installed" get a warning.
- The certainty of the AI is only the upper limit. The tool lowers it by the rules above and says why. It never raises it.
- Steps without a log line of this device are marked as a guess, as general advice or as "only an article supports this". Only steps with a log line can move into the solution.
- Invented links, codes and file names are removed. An invented link is named by its host only.
- What the AI says about an article is shown next to that article.

## Package check

Below the result of an Intune app. Every finding has a severity, the evidence and the fix. The answer is **Ready for production**, **Ready with remarks** or **Not ready**.

Checked: detection rule (exact version, older versions, script without output), install command (silent, password or key in readable form, wrong file name, no log), uninstall command, return codes and restart behaviour, SYSTEM or user, requirements, dependencies and supersedence, signatures and runtimes of what was installed, and the install time. A check that could not run is listed as **not checked**, never as passed. A password is reported, but never shown.

## Device overview and test record

- **Menu ... > Device overview:** how many apps work, failed, wait or are unclear, grouped by reason, and the apps to look at first. **Save as HTML and CSV** writes both to the reports folder.
- **Menu ... > Test record:** every tested result: app, version, date, computer, result, exit code, time, package check and your note. **Save for approval (HTML)** makes a page with lines for the names and signatures.
- **Menu ... > Open copied logs:** opens a Download logs folder or copied Intune logs in a second window.

## Self-check

**Menu ... > Self-check**, or `.\Watch-IntuneApp.ps1 -SelfCheck` in the console: are the Intune logs readable, does the tool run as administrator, which event logs are readable, does the internet work, which AI is ready, is the database open, are all scripts signed and unchanged, and are there errors of the tool.
Errors of the tool are written to `Logs\IntuneAppWatch-errors.log` in the tool folder: at most 512 KB, without passwords, with masked names.

## What is checked

- All Intune Management Extension logs, including rotated ones
- Configuration Manager: `AppEnforce.log`, including rotated ones
- Download progress from Delivery Optimization
- Installer logs (MSI, PSAppDeployToolkit, Inno Setup, WiX Burn, InstallShield, others) in the Intune log folder, `C:\Windows\Logs\Software` with subfolders, and new files in `C:\Windows\Temp` from the time of the installation
- Event Viewer: Device Management, MsiInstaller, application crashes, messages about missing DLLs, AppLocker, App Control, Defender, AppX
- Registry: Intune app status, MSI line-of-business apps, installed programs
- Detection rules: file, registry and MSI rules are tested live. Detection scripts are shown, not executed.

## Articles

The tool searches Microsoft Learn, Microsoft Q&A, MVP blogs, community blogs and the PSADT forum.
Only the error code and general words are sent. An article counts only when it names the error in connection with installing an app, not when the number only appears in a list or in another product. Sources that did not answer are listed.

## Copilot (optional, sign in once)

1. Type `C` in the list, then `2`. If the GitHub Copilot CLI is missing, the tool offers to install it.
2. Choose your account and sign in yourself, in the browser.
3. The tool tests the connection. From now on you stay signed in on this computer.

Copilot is asked when no article and no earlier fix explains an error, when an installer failed and the question is which file is the reason, and when you press `C` in the in-depth analysis.
The answer is added to the report. It is a suggestion and can be wrong.

**What your company must provide**

- A GitHub Copilot license for your account, and a policy that allows the Copilot CLI.
- A Microsoft work account (choice 2) works only if your company connected Entra ID with GitHub Enterprise Managed Users. GitHub calls this a preview.
- A Microsoft 365 Copilot license alone is not enough for the sign-in in the tool. Use the browser instead: press `C` in the analysis of the app, then `3`. The tool copies the prompt and opens Copilot Chat. This needs only a work account.

**Your data**

- The tool never sees your password or the token. The Copilot CLI keeps the token in the Windows Credential Manager. If it asks to save the token as plain text instead, say no.
- Copilot gets the error, the install command, the detection rule, the suspected file with its folder and version, and log lines. Names, IDs, passwords and addresses are masked. Add more words with `-RedactWord "CompanyA","CompanyB"`.
- The text goes to the company of the account you use. If the device belongs to another company, check that this is allowed.
- Copilot can only answer. Files, commands and web access are switched off.
- The sign-in belongs to one Windows user. If you start the tool with a different administrator account, sign in there too.
- Sign out: type `C` in the list, then `2`, then `S`.

## Local AI (optional, free, no sign-in)

An AI model that runs on the VM itself. No license, no sign-in, and your logs do not leave the device.

1. Type `C` in the list, then `1`.
2. The tool asks before it installs Microsoft Foundry Local with winget. This is a preview version from Microsoft.
3. Choose a model. The tool shows the size and the license of each model and marks the one that fits the memory of this computer.
4. The tool downloads the model and tests it with a short question. After that it is used automatically.

In the window, the same setup is in menu **...** > **AI help**. With Foundry Local 0.14 or newer the tool downloads only the version for the processor (CPU), because on some graphics chips a model writes unreadable text.

### Change the AI model

**To another model of the list:** open menu **...** > **AI help** (console: `C`), then type `1` and the number of the new model. The tool downloads it, tests it and uses it from then on. The old model stays on the disk.

| Model | Download (CPU) | Good for |
| --- | --- | --- |
| `phi-4-mini` | 4.8 GB | Best explanations. Advised from about 10 GB memory |
| `qwen2.5-1.5b` | 1.8 GB | Faster, for computers with less memory |
| `qwen2.5-0.5b` | 0.8 GB | Smallest and fastest, makes the most mistakes |

**To any other model of Foundry Local:**

1. Show the models for the processor: `foundry model list --variants --device cpu`
2. Download one with its full name, for example: `foundry model download qwen2.5-7b-instruct-generic-cpu:4`
3. Start the tool with it: `Start-IntuneAppWatch.cmd -AiModel qwen2.5-7b`

`-AiModel` counts only for this start. It does not change the saved choice.

**Which model is used now?** The line above the answer under **AI opinion** names it. The choice is saved per Windows user in `%LOCALAPPDATA%\IntuneAppWatch\localai.json`. Delete this file to start again without a choice.

**Delete a model you do not need any more:** `foundry cache list --variants` shows the names, `foundry cache remove <name>` deletes one.

Good to know:

- The download needs the internet and, depending on the model, up to several GB of free space. The questions work without the internet.
- On a VM without a graphics card an answer can take a few minutes. Small models make more mistakes, so check the answer.
- If your company blocks winget, deploy "Microsoft Foundry Local" in another way. The tool finds it.
- If you signed in to Copilot, Copilot is asked first. `-Ai Local` uses only the local AI.
- Ollama works too: start it with any small local model and the tool finds it.
- If you reset the VM to a snapshot, do this setup once before you take the snapshot.
- Remove it: `foundry cache remove`, then `winget uninstall Microsoft.FoundryLocal`.

## Database of known errors

The first start creates `Database\<computer name>.db` (SQLite, part of Windows, nothing to install).
Every computer gets its own file, also when the folder is copied or shared.

- Saved: results of real tests, when you open the app in the in-depth analysis. The same error with the same cause is one entry with a counter.
- It becomes a **known error** after 2 tests with the same behaviour, or 3 for errors that are often temporary (1618, network).
- Not saved: running or waiting apps, apps that were already installed, requirements not met, the same attempt twice, AI answers.
- Also saved: **It worked** and **Did not help** of the tab Logs & solution, and one line per test for the test record. A database of an older version is upgraded by itself, nothing is lost.
- An error that was seen only once is deleted after 90 days.
- When the app works again, the tool saves what changed, for example the install command. Passwords and license keys are masked.
- A new version of the app still finds the old entries.

If you reset the VM to a snapshot, the database, the lists of changes, the setup and the Copilot sign-in are reset too.
Keep the database somewhere else with `-DatabasePath`, one file per computer.

## Signature and execution policy

- All scripts are signed. The setup checks this first and stops if a file was changed.
- The setup trusts the certificate and sets the execution policy to `RemoteSigned`, both only for your user.
- The certificate can only sign scripts. Its private key was deleted after signing, so nobody can sign anything else with it.
- A Group Policy of your company has priority. With `AllSigned` the tool works after the setup. With `Restricted` only your IT can allow scripts.
- Undo: `Setup-IntuneAppWatch.cmd -Remove`

If you change a script, sign again with `build\Sign-Tool.ps1` and run the setup again. With a certificate of your company: `build\Sign-Tool.ps1 -Thumbprint <thumbprint>`.

Do not let Git or an editor change the line ends of the scripts, this breaks the signatures. The file `.gitattributes` in the repository takes care of it.

## Options

```powershell
.\Watch-IntuneApp.ps1                                          # asks what you want to do
.\Watch-IntuneApp.ps1 -View Window                             # the graphical window
.\Watch-IntuneApp.ps1 -View Both                               # two console windows, no question
.\Watch-IntuneApp.ps1 "7-Zip"                                  # straight to one app
.\Watch-IntuneApp.ps1 "7-Zip" -Once                            # analyse once and stop
.\Watch-IntuneApp.ps1 "7-Zip" -LogPath D:\Logs -Once           # logs copied from another device
.\Watch-IntuneApp.ps1 -ShowDatabase                            # known errors of all apps
.\Watch-IntuneApp.ps1 -SelfCheck                               # what works on this device
.\Watch-IntuneApp.ps1 "7-Zip" -DatabasePath \\server\share\my.db
```

`-NoWeb`, `-IncludeAppName` (also sends the app name to the article search), `-NoChanges`, `-NoNotice`, `-Ai Auto|Always|Copilot|Local|Off`, `-RedactWord "MyCompany"`, `-NoDatabase`, `-LookbackDays 14`. All options: `Get-Help .\Watch-IntuneApp.ps1 -Full`

`-Ai Local` never uses Copilot. `-Ai Off` uses no AI at all.

## Tests

`Invoke-Pester .\tests` (Pester 5), in Windows PowerShell 5.1 and PowerShell 7. The tests use made-up apps only. They include test logs for each kind of failure and AI answers with an invented link, an invented code, an injected instruction, an empty answer and a timeout.

## Note

This is a community tool. It is not a product of Microsoft and comes without support or warranty. Test it on a test device first.
Reports, lists of changes and the database can contain device names, user names and app names. Do not publish them. `.gitignore` keeps these folders out of the repository.

## License

MIT, see [LICENSE](LICENSE).
