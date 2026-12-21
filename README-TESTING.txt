Intune App Log Analyzer+AI - updated version for testing (branch system-run-and-fixes)
=====================================================================================

This folder is the original project plus 6 commits: run-as-SYSTEM in
"Analyze app before packaging", a live detection test, and the audit fixes.
The Pester tests pass on Windows 11 in PowerShell 5.1 and 7. The two tests that
run a setup as SYSTEM need administrator rights and were not run yet: use a test
VM with a checkpoint for them.

1. Prepare
   - Right-click the ZIP > Properties > Unblock, then extract it, for example to
     C:\Tools\IntuneAppWatch.
   - Double-click Setup-IntuneAppWatch.cmd (no administrator rights needed).

2. Run the Pester tests (PowerShell as administrator, so the SYSTEM tests run too)
     Install-Module Pester -MinimumVersion 5.0 -Force -SkipPublisherCheck -Scope CurrentUser
     cd C:\Tools\IntuneAppWatch
     Invoke-Pester .\tests -Output Detailed
   Run once in Windows PowerShell 5.1 and once in PowerShell 7 (pwsh) if installed.
   New tests: tests\SystemRun.Tests.ps1, and the blocks "Audit of 21 December 2026"
   and "Open audit findings of 21 December 2026" at the end of tests\Packager.Tests.ps1.

3. Try the new pre-package test as SYSTEM
   - Start-IntuneAppWatch-Console.cmd as administrator, type T
     (window: Settings > Analyze app before packaging).
   - Name of the app, then 2. Give the package folder (the -c folder of
     IntuneWinAppUtil), the install command exactly as for Intune, and minutes.
   - Check: exit code text, "For your package" > "Detection rule tested",
     and the HTML report. Then do the same with the uninstall command and the
     same name: the rule must no longer find the app.
   - Try Esc during a long setup: the setup and its child processes must end.

4. Things to look at on the VM
   - Task Scheduler: no task "IntuneAppWatch-Run-*" left after a run.
   - C:\Program Files\IntuneAppWatch\Run is removed after a run.
   - An app clicked, then quickly another app, then back: the first one fills in.
   - Download logs from a window started as another administrator account:
     the folder is under C:\Program Files\IntuneAppWatch\Downloaded logs.

5. Intune package
   - Install-IntuneAppWatch.intunewin is version 2.3.0 and holds the fixed files
     (admins-only records by default, safe update with rollback). Use the detection
     script of this folder too: it looks for 2.3.0, so devices with 2.2.0 update.
     After a change of a script, build the package again.
   - Without -ReadGroup only administrators can read the recorder's records now.
     -ReadGroup "BUILTIN\Users" keeps the old behaviour.
