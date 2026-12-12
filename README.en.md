<div align="center">

<img src="docs/icono.png" width="72" alt="">

# Uso de Claude

**A floating Windows widget that keeps your Claude plan usage in view at all times.**

5-hour session, weekly limit and per-model limits. It refreshes every 30 seconds<br>
and adds what you do with Claude Code on this PC right away.

[![Windows 10 and 11](https://img.shields.io/badge/Windows-10%20and%2011-0078D4)](#requirements)
[![PowerShell 7](https://img.shields.io/badge/PowerShell-7-5391FE?logo=powershell&logoColor=white)](#requirements)
[![MIT license](https://img.shields.io/badge/license-MIT-3fb950)](LICENSE)

<img src="docs/demo.gif" width="440" alt="The widget goes from 24.6% to 27.3% with the ≈ sign while Claude Code answers, and settles at 27.4% when the exact figure from Anthropic arrives">

<sub>While Claude Code answers, the widget calculates usage live (≈). When Anthropic's figure arrives, it adjusts.</sub>

[Español](README.md) · **English**

</div>

> **Personal, unofficial project.** It is not an Anthropic product and is not affiliated with
> Anthropic. "Claude" is a trademark of Anthropic. It relies on an internal, undocumented service,
> so it can stop working at any time; use it at your own risk and within the terms of your plan.

The widget's interface is in Spanish. This page explains what each part says.

## What it solves

To see how much of your plan is left you have to open Settings → Usage, and that number runs a few
minutes behind. When you work with agents, you usually find out the session is over when Claude
stops answering.

The widget keeps that figure in a corner of the screen:

- A bar, a percentage and the reset time for each limit.
- Green, yellow (60% used) or red (85% used).
- It follows the whole account every 30 seconds, including what you spend on other computers, on
  your phone or in the chat app.
- What you do with Claude Code on this PC is added right away, before Anthropic counts it.
  Calculated values are marked with "≈".
- One-line compact mode, always on top, start with Windows.
- No installer: it is a single PowerShell script you can read in full.

## What it looks like

| Normal | Compact (double-click) |
| :---: | :---: |
| <img src="docs/widget.png" width="282" alt="Widget in normal mode: three limits, each with a bar, a percentage and its reset time"> | <img src="docs/compacto.png" width="243" alt="Widget in compact mode: the three percentages on one line"> |

<details>
<summary>The "Acerca de…" (About) window: how it works, what it costs and current figures</summary>
<br>
<img src="docs/acerca.png" width="560" alt="About window, with the data sources, the cost of the probe and current figures">
</details>

The screenshots use sample numbers. The rows read "Sesión (5 h)" (5-hour session), "Semanal · todos
los modelos" (weekly, all models) and "Semanal · Fable" (weekly, one model); "Se reinicia en" means
"resets in".

## Requirements

- Windows 10 or 11.
- [PowerShell 7](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows) (`pwsh`).
- [Claude Code](https://claude.com/claude-code) installed and signed in with a Pro, Max or Team
  plan account.

## How to use it

1. Download or clone this folder.
2. If you have not done so yet, sign in to Claude Code from a terminal:

   ```powershell
   claude auth login
   ```

3. Double-click `Iniciar widget.cmd`. The widget appears at the bottom right.

If you downloaded the ZIP instead of cloning, Windows may block the downloaded scripts. Unblock
them once, from PowerShell in the project folder:

```powershell
Get-ChildItem -Recurse | Unblock-File
```

To see it with sample numbers, without signing in:

```powershell
& ".\Iniciar widget.cmd" -Demo
```

## Controls

| Action | What it does |
| --- | --- |
| Drag | Moves the widget (it remembers the position) |
| Double-click | Switches between normal and compact mode |
| Right-click | Opens the options menu |

From the menu you can refresh now, choose how often it refreshes, show what is used or what is
left, show decimals, choose how often it follows the whole account, keep it on top, start it with
Windows, create a Desktop shortcut and quit. **Acerca de…** opens a window that sums up how it
works, how current it is, what the probe costs and the figures at that moment.

## How it works

Anthropic keeps one usage counter per account, and it is the only thing that knows what you spent
everywhere (other computers, your phone, the chat app). It has two problems: the usage service
does not allow frequent requests, and the counter runs behind. The widget combines three sources:

```mermaid
flowchart LR
    A["Usage request<br/>every 3 min<br/>exact value of every limit"] --> E
    B["Probe through Claude Code<br/>every 30 s<br/>whole account, whole numbers"] --> E
    C["Local Claude Code logs<br/>every 5 s<br/>what Anthropic has not counted yet"] --> E
    E(["Estimator<br/>adds local usage and bounds it with each reading"]) --> W["Widget"]
```

1. **Usage request**, every 3 minutes. It is the same service the `/usage` command in Claude Code
   uses. It gives the exact value, with decimals, of every limit.
2. **Whole-account probe**, every 30 seconds. Every Claude response carries the state of the
   account's limits, and Claude Code reports it. The widget asks Claude Code for a one-word answer
   from the lightest model and reads that state: 5-hour session and weekly, rounded to whole
   numbers. Because it is an ordinary request, it is not blocked for frequency.
3. **Local calculation**, every 5 seconds. Claude Code records the tokens of each response in
   `~/.claude/projects`; the widget reads them (nothing leaves the computer) and adds what the
   counter does not show yet. It learns by itself how much each limit rises for those tokens, by
   comparing consecutive usage requests, and saves it in `calibracion.json`.

Between one reading and the next, the widget starts from the last value and adds new local usage.
Each reading from Anthropic bounds it: it cannot sit below what Anthropic has already counted, nor
above that plus what this PC spent in the last 6 minutes. That way the error does not build up.
Values that are not an exact figure from Anthropic are marked with "≈".

What to expect:

- **What you do with Claude Code on this PC** shows right away. That is why the widget can run a
  few minutes ahead of Claude's usage page; they match a little later.
- **What you spend on another computer, on your phone or in the chat app** shows once Anthropic
  counts it, 2 to 5 minutes later. That delay is Anthropic's and no method avoids it; the probe
  lets the widget pick it up within 30 seconds of being counted, instead of waiting for the next
  usage request.
- The per-model weekly limit is not in the probe: it updates with the usage request.

With decimals, the widget shows the exact value (for example 42.2%); Claude's page rounds it up
(43%). You can turn decimals off from the menu.

## What had to be found out

None of this is documented, so every decision came from testing and measuring.

| Problem | What was found | What the widget does |
| --- | --- | --- |
| The usage service does not allow frequent requests | At one request every 30 seconds it answered HTTP 429 after 10 minutes and took more than 8 to come back | It asks every 3 minutes (2 at the least). After a block it waits 5, 10 or 15 minutes |
| A fresh whole-account figure is needed | Every Claude response carries the state of the limits. 17 minimal requests in a row, one every 20 seconds, caused no block | The probe: a one-word request to the Haiku model every 30 seconds |
| Anthropic's counter runs behind | A response takes 2 to 5 minutes to show up, on the official usage page too | It adds the local usage that does not show yet and bounds the result with each reading |
| How much each limit rises per token is unknown | Anthropic does not publish it | It learns it: it compares two exact usage requests with the tokens spent between them |
| The probe must not eat into the plan | Each probe uses about 600 tokens read from cache and 4 output tokens | By calculation, a whole session of probes spends about 0.01% of that session |
| The probe must not start a session | The 5-hour session starts with the first request you make | It only probes while a session is already running |
| Each source rounds differently | The official page rounds up, the probe rounds to the nearest whole number and the usage request gives tenths | It shows tenths and treats each probe as a range of ±0.6 points |

The cost of the probe is a calculation made on a Team plan; it cannot be measured directly because
Anthropic reports usage in tenths of a point. With a probe every 30 seconds, a whole week around
the clock would come to about 0.05% of the weekly limit.

## Privacy

- The widget reads the sign-in that Claude Code keeps in `~/.claude/.credentials.json`. The token
  is only sent to Anthropic; it does not go through any other server. When it expires, the widget
  renews it and saves it in that same file, as Claude Code would.
- Claude Code's logs are read on your computer; nothing from them leaves it.
- The probe uses the installed Claude Code, in an empty temporary folder and without loading your
  settings or hooks. It does not save the conversation or send telemetry, and it runs with no API
  keys in its environment, so it never bills a key.
- There is no server of its own and no usage statistics for the widget.

## Files

| File | What it is for |
| --- | --- |
| `widget.ps1` | The widget |
| `Iniciar widget.cmd` | Opens it without leaving a console window in view |
| `icono.ico` | Icon for the shortcuts |
| `crear-icono.ps1` | Generates the icon again if you want to change the drawing |
| `docs/` | The images on this page and the script that builds the animation |

While it runs, the widget creates `config.json` (preferences and position), `widget.log` (errors),
`ultima-respuesta.json` (the last response received, useful for troubleshooting) and
`calibracion.json` (what it learned for the live calculation) in its folder. None of them goes to
the repository.

## If something does not work

- **"Falta iniciar sesión en Claude Code"** (sign-in needed): run `claude auth login`, or use the
  menu option.
- **"Anthropic limitó las consultas"** (requests limited): the service cuts off when it is asked
  too often. The widget waits and retries at the time it shows; if it happens often, raise the
  interval from the menu. Meanwhile the probe keeps the 5-hour session and the weekly limit up to
  date. Opening Claude's usage page often also counts toward that limit.
- **Numbers are slow to move for work done on another computer**: that is Anthropic's delay (2 to
  5 minutes). If they still do not move afterwards, check `widget.log` for lines that say "sonda".
- **It stopped working after a Claude update**: the usage service is internal and can change.
  Check `widget.log` and open an
  [issue](https://github.com/guntherjoaquin-debug/uso-claude-widget/issues).
- **Nothing shows up**: check `widget.log` in the folder.

## Development

The whole widget is `widget.ps1`: PowerShell 7 with WPF, no external modules. It has two modes that
do not contact Anthropic:

- `-Demo` opens the widget with sample numbers.
- `-Demo -Captura <file.png>` draws the widget and the About window into images and exits. It is
  useful for checking visual changes, and it is how the images on this page were made;
  `docs/armar_animacion.py` builds the animation from those frames.

## Author

Made by [guntherjoaquin-debug](https://github.com/guntherjoaquin-debug), with help from Claude Code.
If you find it useful, a star helps others find it. Bugs and ideas go in an
[issue](https://github.com/guntherjoaquin-debug/uso-claude-widget/issues).

## License

[MIT](LICENSE): free to use, copy and modify, with no warranty of any kind.
