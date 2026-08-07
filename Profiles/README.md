# Policy profiles

A policy profile is a JSON file that overrides individual steps without
editing any code. Run one with:

```powershell
.\Core\DSOpt.ps1 -PolicyProfile workstation
```

## Shape

```jsonc
{
  "extends": "Balanced",        // Safe | Balanced | Aggressive, or another profile name
  "steps": {
    "PrivCopilot":    "off",    // never run this step
    "WindowsOld":     "on",     // run it even though it normally needs Aggressive
    "PerfVisualEffects": "askuser"
  },
  "services": {
    "keep":    ["SysMain", "WSearch"],   // never change these services
    "protect": ["MyCompanyAgent"]        // add to the protected list
  },
  "apps": {
    "keep": ["Microsoft.WindowsMaps"]    // never remove these Store packages
  },
  "features": {
    "keep": ["WindowsMediaPlayer"]       // never disable these optional features
  }
}
```

`steps` values are `on`, `off` or `askuser`. Keys are step names; a trailing
`*` acts as a wildcard, so `"Priv*": "off"` disables every privacy step.

`on` is the only setting that also overrides the **edition gate**: a step aimed
at a surface this Windows edition never shipped (Copilot on LTSC, BitLocker on
Home) is normally skipped with that as the reason, and `"on"` forces it anyway —
for the case where the surface was installed by hand after the fact.

### Renamed keys

`PrivAiFeatures` was one step covering Copilot, Recall, Click to Do and Widgets
at once, which meant a profile could only accept or refuse all four. It is now
four keys — `PrivRecall`, `PrivRecallData`, `PrivCopilot`, `PrivWidgets` — and
**existing profiles keep working**: any of the four inherits a `PrivAiFeatures`
setting unless the profile names it specifically.

| Key | What it governs |
|---|---|
| `PrivRecall` | Turns Recall and Click to Do off, and on the Aggressive profile removes the optional feature |
| `PrivRecallData` | **Deletes the snapshots Recall already took.** Permanent, not covered by `-Rollback`, always asks first unless forced `on` |
| `PrivCopilot` | Copilot policies, the 24H2 shell keys and the Edge sidebar. Does not remove the app — that is `AppsDebloat` |
| `PrivWidgets` | Widgets and the news feed |

## Finding step names

Every step name appears in the log file:

```
[10:04:12][STEP]  Turning off the advertising ID and personalised ads
```

and in `Reports\report-*.json` under `actions[].action`. The step *key* is
shown when a policy override fires:

```
Turning off the advertising ID and personalised ads  ->  disabled by policy profile
```

The keys follow a predictable pattern by module: `Priv*` for privacy, `Svc*`
for services, `Sec*` for security, `Net*` for network, `Dns*` for DNS,
`Perf*` for performance, `Disk*`, `Apps*`, `Feat*`, `Boot*`, `Space*`,
`Stability*`, `Driver*`, `Health*`, `Inventory*`.
