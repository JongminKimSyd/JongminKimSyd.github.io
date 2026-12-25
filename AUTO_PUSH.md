# Automatic commit and push

This repository includes a Windows PowerShell watcher that commits working-tree changes and pushes the current branch to `origin`.

Run once from the repository root in PowerShell:

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\auto-push.ps1 -Action Install
```

The watcher starts immediately and at each Windows sign-in. It waits until the repository has been quiet for five seconds, stages all non-ignored changes, creates a timestamped commit, and pushes the current branch. Git must be authenticated for `origin`, and a Git author name and email must be configured. Failed commits or pushes are logged and retried.

The watcher only runs on this Windows account and checkout. It does not run while the machine is off or signed out. To disable it:

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\auto-push.ps1 -Action Uninstall
```

Logs are written to `%LOCALAPPDATA%\GitAutoPush\<checkout-folder>.log`.
