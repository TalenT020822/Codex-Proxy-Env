# codex-proxy-env

Codex skill for managing user-level proxy environment variables on Windows. It is useful when Codex App can reach the ChatGPT HTTP endpoint but WebSocket features, first-run reconnects, or `codex-auto-review` requests time out unless Codex uses a local proxy.

## What It Does

- Sets user-level `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, and `NO_PROXY`.
- Removes the managed proxy variables for before/after testing.
- Restores the values captured before the first enable.
- Verifies Codex connectivity with `codex doctor --ascii --no-color --all`.
- Auto-detects common local proxy ports, or accepts an explicit proxy URL.

## Install

Copy this folder into your Codex skills directory:

```powershell
Copy-Item -Recurse . "$env:USERPROFILE\.codex\skills\codex-proxy-env"
```

Restart Codex so the skill list refreshes.

## Usage

Enable with an explicit local proxy:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Manage-CodexProxyEnv.ps1 -Action enable -Proxy http://127.0.0.1:7897
```

Show current state:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Manage-CodexProxyEnv.ps1 -Action status
```

Disable the managed variables:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Manage-CodexProxyEnv.ps1 -Action disable
```

Restore the pre-enable backup:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Manage-CodexProxyEnv.ps1 -Action restore
```

## Notes

The proxy app, such as Clash, Verge, Mihomo, V2Ray, or sing-box, must stay running. These environment variables only tell supporting programs where the local proxy entrypoint is; the proxy app still chooses the final node.

Already-running apps need to be restarted before they inherit user-level environment changes.

## License

MIT
