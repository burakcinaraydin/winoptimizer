# WinOptimizer

A lightweight, modern system optimisation tool for Windows 11, built as a fully functional UI prototype in pure HTML/CSS/JS. Real system operations will be integrated in a future C# application.

---

## Features (Planned)

### Windows Tweaks
Toggle-based system settings organised by category, each labelled with a risk level.

| Category | Contents |
|---|---|
| System | Disable Recall, Long Path support, TPM bypass, VBS, classic photo viewer |
| Privacy & Telemetry | Telemetry, Cortana, MS ads, Edge/Office telemetry, Copilot |
| Windows Update | Stop automatic updates, Store, Insider, driver exclusion |
| Taskbar & Interface | Left alignment, Widgets, Search icon, compact mode, classic context menu |
| Gaming & Performance | Game Mode, Game Bar, HPET, UTC, OneDrive |

### UWP Package Manager
- Lists pre-installed Windows applications
- Search, bulk select, and remove
- Safety badges: **Removable** · **Caution** · **Critical**

### Startup Manager
- Lists registry and Startup folder entries (`HKLM:Run`, `HKCU:Run`, `HKLMWoW:Run`, `LMStartupFolder`)
- Disable or remove selected items with backup support

### Application Installer
- Downloads the latest release automatically via GitHub Releases API
- Categories: Tools · Internet · Dev · Media · System
- Includes: 7-Zip, Firefox, Brave, Ungoogled Chromium, Tor Browser, Notepad++, VSCodium, Git, VLC, GIMP, LibreOffice, RustDesk, and more
- Optional auto-install after download

### Disk Cleaner
Temporary files, cache, browser history, Recycle Bin, old Windows Update files, error logs, thumbnail cache — with total size indicator.

### DNS & Ping
- Network adapter selection
- Independent IPv4 and IPv6 sections, each with Primary and Secondary DNS fields
- One-click presets: Cloudflare · Google · Quad9 · OpenDNS
- DNS cache flush
- Live ping test (domain or IP input)

> **Note — IPv6 DNS:** IPv6 DNS only works if your Internet Service Provider (ISP) supports IPv6. If you are experiencing connectivity issues, log into your router's admin panel (usually 192.168.1.1) and ensure IPv6 is enabled.

### Hardware Info
Displays CPU, GPU, RAM, storage, network adapter, and peripherals in a card-based layout.
Copy to clipboard or save as a report.

### Options
- Quick access menu, launch with Windows, update check on startup
- Language selection (EN / TR / DE / FR / ES)
- Accent colour (8 presets, real-time preview)
- Update check and troubleshooting tools

---

## Technical Details (Prototype)

| Property | Detail |
|---|---|
| Language | Pure HTML + CSS + Vanilla JS (zero dependencies) |
| Theme | Dark, driven by CSS custom properties |
| Default accent | `#8b5cf6` (violet) — changeable at runtime |
| Tab system | Dynamic content rendered via `go(index, el)` |
| Status bar | `st(msg, state)` — green / violet / red indicator + toast |
| Backup | `backup()` — will create a registry snapshot in the real app |

---

## Directory Structure

```
WinOptimizer/
├── index.html   — Application shell & tab structure
├── styles.css   — All styles, modular and commented
├── app.js       — All logic, backend bridge layer included
└── README.md
```

---

## Backend Integration

All system calls are routed through the `API` object at the top of `app.js`.
To connect a C#, Python, or C++ backend, replace only the `exec()` method — the UI code remains untouched.

```js
// C# (WebView2)
async exec(cmd, data = {}) {
  window.chrome.webview.postMessage({ cmd, ...data });
}

// Python (FastAPI / Flask)
async exec(cmd, data = {}) {
  return fetch(`http://localhost:5000/api/${cmd}`, {
    method: 'POST',
    body: JSON.stringify(data),
  }).then(r => r.json());
}
```

**DNS (C# — netsh):**
```csharp
// IPv4
netsh interface ipv4 set dns "Adapter" static <primary>
netsh interface ipv4 add dns "Adapter" <secondary> index=2

// IPv6
netsh interface ipv6 set dns "Adapter" static <primary>
netsh interface ipv6 add dns "Adapter" <secondary> index=2
```

---

## Roadmap

- [x] UI prototype (HTML / CSS / JS)
- [ ] Project skeleton (C# / WPF or WinUI 3)
- [ ] Registry read/write infrastructure
- [ ] Real system integration for each module
- [ ] Registry backup & restore
- [ ] GitHub Releases API integration (app installer)
- [ ] Multi-language support
- [ ] Code signing & installer

---

## Requirements (*for the future C# application*)

- Windows 10 21H2+ / Windows 11
- .NET 8+ 
- Administrator privileges

---

## Requirements (for now)

- Web Browser
- Javascript Active

## Licence

Not yet decided.