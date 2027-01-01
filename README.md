# Hone

A **modular macOS power-tools suite** that lives in the menu bar. One refined app
to replace a pile of single-purpose utilities — each tool is a self-contained
*module* you flip on or off, and new tools slot in without touching the rest.

> Status: early but functional. **Scroll** (replaces [MOS](https://github.com/Caldis/Mos))
> and **Window Peek** (replaces [DockDoor](https://github.com/ejbills/DockDoor)) both
> work as v1.

## Tools

| Tool | Replaces | Status | What it does |
|------|----------|--------|--------------|
| **Scroll** | MOS | ✅ Working | Reverses the physical mouse wheel independently of the trackpad, and turns discrete wheel notches into smooth, eased pixel scrolling. |
| **Window Peek** | DockDoor | ✅ Working (v1) | Hover a Dock icon to preview that app's open windows as live thumbnails, then click one to focus it. |
| **Alt-Tab Visual** | [AltTab](https://github.com/lwouis/alt-tab-macos) | ✅ Working (v1) | Hold ⌥ Option and tap Tab for a full-screen grid of every open window — app icons by default, or opt into static / live window previews; cycle by keyboard or mouse, release to switch. |
| **Clean Keyboard** | — | ✅ Working | Locks every key so you can wipe the keyboard clean without typing or firing shortcuts. A small floating card sits over the screen (nothing is covered); unlock with Esc ×3 or its button. |
| **Quit on Close** | RedQuits / Quitter | ✅ Working | Closing an app's last window (red dot or ⌘W) quits the app instead of leaving it running with no windows — right away, or after a delay you pick (default 1 min), cancelled if you open a window again. Per-app lists; it only quits an app it can *prove* has no windows left, and the Finder and Steam are never touched. |
| **Key Swap** | Karabiner-Elements | ✅ Working | Swaps ⌘ with ⌃ system-wide, both keys and both directions, so ⌃C / ⌃V / ⌃Z copy, paste and undo like on Windows. Tab is never swapped — ⌘Tab stays the app switcher, ⌃Tab keeps cycling tabs. ⌃+click stays the macOS right-click; per-app exception list. |
| **Key Remap** | Karabiner-Elements / Modifier Keys | New (off by default) | Makes Fn / 🌐, ⌃, ⌥ and ⌘ work as any other key, one by one: Fn as ⌃, ⌘ as ⌥, a modifier as Esc, an arrow, an F-key or a letter, or a key switched off. It remaps in the HID layer, so it needs no permission and covers every keyboard, password fields included. With Key Swap on, a key that becomes ⌃ or ⌘ ends up as the other one (Fn → ⌃ acts as ⌘), and the pane says so. |
| **Lid Fold** | — (adapted from MacDuo) | New (off by default) | Folds the built-in display as the lid moves, like the iPhone Duo: six effects (Duo, Ghost, Roll, Shutter, Flex, Iris) over the real desktop or a plain black fade. The real desktop needs Screen Recording and shows the recording indicator only while the lid moves; the fade captures nothing. Reads the lid-angle sensor (MacBook Air M2+, MacBook Pro 14"/16" M1 Pro+), has a "Testar" button for Macs without it, and never touches brightness or sleep: Sleepy keeps owning those. |

## Clippy, Screenly e Sleepy — agora dentro do Hone

As três apps de barra de menus que eram separadas vivem agora no Hone como
ferramentas. Ligam-se e desligam-se como as outras, cada uma com a sua página nas
Definições.

| Ferramenta | O que faz |
|------------|-----------|
| **Clippy** | Histórico do clipboard (o Win + V do Windows): um atalho (`⌥V` por omissão) abre um painel junto ao ponteiro com o que copiaste, texto e imagens, para voltares a colar. |
| **Screenly** | Capturas de ecrã com atalhos globais — região, janela ou ecrã inteiro — com editor de anotação, galeria das capturas recentes e conta-gotas para tirar a cor de qualquer pixel. |
| **Sleepy** | Mantém o ecrã aceso e impede o Mac de dormir, mesmo de tampa fechada (`pmset disablesleep` + power assertions, incluindo a do ecrã), com desligar sozinho ao fim de um tempo, com a bateria no limite escolhido ou com o Mac a aquecer de tampa fechada (e uma notificação a dizer porquê). Opcionalmente liga-se sozinho durante sessões SSH e de Partilha de Ecrã e desliga quando acabam. |

**No menu ou com ícone próprio.** No menu do Hone, cada uma destas linhas tem uma
seta `›` que abre o painel da ferramenta ali mesmo (a `‹` volta à lista). Se
preferires, a ferramenta pode ter o seu próprio ícone na barra de menus, como
antigamente: o botão no cabeçalho do painel separa-a para a barra (ou junta-a de
volta ao Hone), e o mesmo existe nas Definições em **Ícone próprio na barra de
menus**. Com ícone próprio continua também no menu do Hone. O ícone aparece onde
estava o da app antiga.

**Dados e definições ficam onde estavam.** Cada ferramenta lê e grava no domínio de
preferências da app antiga (`com.tiagof.clippy`, `com.tiagof.screenly`,
`com.tiagof.sleepy`) e usa as mesmas pastas em `~/Library/Application Support`
(histórico do Clippy, capturas do Screenly). Não há migração: atalhos, histórico,
capturas e a regra sem password do Sleepy (`/etc/sudoers.d/sleepy`) continuam a
funcionar. Um Sleepy ligado continua ligado ao passar da app antiga para o Hone e
quando o Hone se relança (update ou `build.sh`); sair do Hone pelo menu desliga-o,
como a app antiga fazia.

**As apps antigas.** Uma ferramenta nunca corre ao mesmo tempo que a sua app
antiga (usam os mesmos dados, atalhos e ícones). Enquanto a app antiga estiver
aberta, a ferramenta fica **em pausa** no Hone, com um botão para a fechar. No
arranque o Hone pergunta se as fecha — se disseres que sim, passa a
fechá-las sempre que abrirem (por exemplo, no arranque do Mac). Depois podes
apagá-las de `/Applications` e tirá-las de **Definições do Sistema ▸ Geral ▸
Itens de início de sessão**.

**Permissões.** O Screenly precisa de **Gravação de Ecrã** dada ao **Hone** (a
autorização da app antiga não passa). As miniaturas do Window Peek passaram a
opt-in (desligadas por omissão), para que o indicador de gravação não acenda a
cada hover no Dock.

## Stats — CPU, memória, GPU, ventoinhas, temperatura, energia e rede

O Stats mostra **CPU, memória, GPU, ventoinhas (rpm), temperatura do chip, consumo
de energia (W) e rede (↑/↓ por segundo)** em direto na barra de menus,
como widgets pequenos lado a lado (etiqueta por cima do valor, ou um símbolo antes
do valor) num único ícone. Clicar abre um painel com o detalhe de cada um —
histórico, utilizador/sistema/inativo e núcleos, pressão e swap da memória, GPU por
componente, rpm de cada ventoinha, temperatura do CPU/GPU/bateria, média e pico do
consumo, receção e envio — e os 5 que mais gastam: "Processos
principais" nos separadores CPU e Memória, e "Apps a usar a GPU" no separador GPU,
com a percentagem de tempo de GPU de cada app (várias janelas e processos auxiliares
da mesma app, como os "Helper" do Chrome, contam numa só linha).

Substitui a app [Stats](https://github.com/exelban/Stats) e vem **desligado por
omissão**. Ao ligá-lo, o Hone fecha a app Stats antiga (`eu.exelban.Stats`); se
ainda não aceitaste fechar as apps antigas, o Hone pergunta primeiro. Não há dados
partilhados com ela: as preferências do Stats vivem nas definições do próprio Hone
(`stats.*`) e o ícone próprio é independente.

Nas Definições escolhes que métricas aparecem, se levam etiquetas, se as cores
seguem a carga (laranja a partir de 60%, vermelho a partir de 85%; na temperatura
aos 85 °C e 95 °C) e de quanto em
quanto tempo atualiza (1, 2, 5 ou 10 s). Temperatura, energia e rede começam
desligadas. Só mede enquanto alguém vê: com o ícone
próprio visível ou com o painel aberto.

Está escrito de raiz com APIs do sistema — `host_statistics` e `sysctl` para CPU e
memória, IOKit para a GPU, o SMC (não documentado, **só leitura**) para as
ventoinhas, a temperatura e o consumo, `sysctl` para os contadores de rede e `/usr/bin/top` para os processos de CPU e memória. O tempo de GPU por
app vem dos clientes do acelerador no IOKit (`AppUsage.accumulatedGPUTime`, o mesmo
valor da coluna "Tempo de GPU" do Monitor de Atividade), sem root. Não pede permissões nem captura o
ecrã. As ventoinhas nunca são controladas, e uma métrica que o Mac não expõe (sem
ventoinhas, sem sensores) aparece desativada nas Definições.

**Fora de âmbito:** disco e bateria.

## Requirements

- macOS 14+
- Xcode / Swift toolchain (build only) — `swift --version` should report 6.x

## Build & run

```bash
./setup-signing.sh   # once: create the stable self-signed cert (dedicated keychain)
./build.sh           # compile + sign (stable) + install to /Applications + relaunch
./build.sh debug     # faster debug build
```

UI previews without opening windows: `swift build && HONE_RENDER_PREVIEWS=/tmp/renders .build/debug/Hone`
renders the popover (fake data, `Sources/Hone/UI/Home/PreviewRenderer.swift`) to PNGs and exits
before anything else starts. The shared look (tokens, `Blob` mascot, controls) lives in `Sources/HoneDesign`.

`Hone` appears in the menu bar (no Dock icon) — a switch in **Settings ▸ Geral ▸ Barra de
menus** hides the icon while the enabled tools keep running; reopening Hone from Launchpad
brings Settings back. Both tools need **Accessibility**
access — toggle one on and macOS will prompt; grant it in System Settings ▸
Privacy & Security ▸ Accessibility. **Window Peek** can additionally use **Screen
Recording** for live window thumbnails — opt-in, off by default (without it, it shows
titles only). **Screenly** needs **Screen Recording** to capture.

### Why the stable signature matters

macOS ties Accessibility/Screen-Recording grants to the app's **code signature**.
Ad-hoc signing (`codesign --sign -`) produces a *different* signature every build,
so the grant is silently lost on each rebuild and the app keeps re-prompting.
`setup-signing.sh` creates a persistent self-signed certificate in a dedicated
keychain; `build.sh` signs with it, giving a stable Designated Requirement
(`identifier "com.tiagof.hone" and certificate leaf = H"…"`) — so you grant
permission **once** and it sticks across rebuilds. (Same approach as Clippy/Sleepy.)

## Architecture

Everything is a `HoneModule` — a protocol carrying the tool's metadata, its
`start()`/`stop()` lifecycle, and its SwiftUI settings pane. `ModuleManager`
registers the modules, restores their saved on/off state at launch, and keeps
them in sync with the Accessibility permission.

```
Sources/Hone/
├── App/            HoneApp (@main, MenuBarExtra + Settings) · AppDelegate
├── Core/           HoneModule protocol · ModuleManager · Permissions · LaunchAtLogin ·
│                   EventTapThread · MainRelay
├── UI/             MenuBarContent · SettingsView
└── Modules/
    ├── Scroll/     ScrollModule · ScrollEventTap · ScrollAnimator · ScrollSettings(+View)
    ├── WindowPeek/ WindowPeekModule · WindowPeekController · DockObserver ·
    │               WindowEnumerator · WindowFocuser · WindowPeekPanel(+View) · AXHelpers
    ├── AltTab/     AltTabModule · AltTabController · AltTabHotKeyTap · AltTabMachine ·
    │               AltTabWindowLister · AltTabOverlay(+View) · AltTabSettings(+View)
    ├── CleanKeyboard/ CleanKeyboardModule · CleanKeyboardController · KeyboardBlocker ·
    │               CleanKeyboardOverlay(+View) · CleanKeyboardSettings(+View)
    ├── QuitOnClose/ QuitOnCloseModule · QuitOnCloseController · AppWindowWatcher ·
    │               QuitRules · WindowCensus · QuitOnCloseSettings(+View)
    ├── KeySwap/    KeySwapModule · KeySwapTap · KeySwapSettings(+View)
    ├── KeyRemap/   KeyRemapModule · KeyRemapEngine · KeyRemapRules · KeyRemapSettings(+View)
    └── LidFold/    LidFoldModule · LidFoldSettings(+View)

Sources/LidFoldKit/ Motor da Dobra da tampa (só frameworks do sistema, sem Kits): LidSensor (ângulo da
                    tampa, HID só de leitura) · LidFoldController · LidFoldPolicy · FoldEffect · overlay Metal

Sources/StatsKit/   Kit à parte, como SleepyKit / ClippyKit / ScreenlyKit (só `StatsTool` é público)
                    StatsTool · SystemMonitor · CPUSampler · MemorySampler · GPUSampler ·
                    FanSampler (SMC, só leitura) · TopProcesses · MenuBarRenderer · MenuPanel

Sources/SoundlyKit/ Volume por app (taps do Core Audio, sem driver; só `SoundlyTool` é público)
                    SoundlyTool · SoundlyMixer · AppTap · MenuPanel · PanelModel · SoundlySettingsView
```

Most tools are on/off **toggles**, but a module can instead be **momentary** —
it exposes a one-shot button (`performAction()`) rather than a persistent switch.
Clean Keyboard is the first of these.

### How the Scroll tool works

A session-level `CGEventTap` inspects every scroll event:

- **Continuous** input (trackpad, Magic Mouse) is passed through untouched — the
  system's natural-scrolling behaviour is respected.
- **Discrete** mouse-wheel input is optionally direction-flipped, then (if smooth
  scrolling is on) swallowed and replaced by a stream of small pixel-scroll events
  that ease out over ~120 Hz frames via `ScrollAnimator`.

Synthetic events are marked continuous, so the tap ignores its own output (no loop).

A notch against the current glide drops what is left of it rather than netting
against it — reversing means "stop, go the other way". This matters most at the
end of a page, where the pending distance was going nowhere: without it the first
two or three notches back were eaten cancelling a glide the page could no longer
follow. The acceleration ramp restarts on a reversal for the same reason.

### How the Window Peek tool works

`DockObserver` hit-tests the cursor against the system-wide AX tree each move
(throttled) to detect when it's over an application Dock icon. On hover,
`WindowEnumerator` lists that app's normal windows via `CGWindowList` (titles
enriched from the AX API so they show without Screen Recording) and captures a
thumbnail per window. `WindowPeekPanel` — a borderless, non-activating floating
panel — shows them above the icon; clicking one calls `WindowFocuser`, which
activates the app and raises the matching AX window. Hover-intent keeps the panel
alive while you move from the icon to the panel.

### How the Alt-Tab Visual tool works

`AltTabHotKeyTap` — a session-level `CGEventTap` modelled on the Clean Keyboard
blocker — watches for the activation modifier (⌥ Option by default; ⌃/⌘ optional)
plus **Tab**. On the first press it asks `AltTabWindowLister` for every open
window across all regular apps: a single global `CGWindowList` pass keeps them in
front-to-back (most-recently-used) order, minimized windows are appended via the
AX API, and each shows its **app icon** by default. Two opt-in modes swap in real
window content — **static** (a one-shot snapshot taken when the switcher opens, so
the recording indicator only blinks) or **live** (re-captured on a timer while
open, indicator stays lit). Both need Screen Recording, which is exactly why icons
are the default: that mode never captures, so the recording indicator never
appears. `AltTabOverlay` — a
borderless, non-activating, full-screen panel — draws the grid and takes the
mouse, so a window can be **hovered to highlight and clicked to focus**; a click
on the dimmed backdrop cancels. Hover only kicks in after real pointer movement,
so a cursor resting over the grid can't hijack the keyboard's starting selection.
Alongside the mouse the tap is **modal**: Tab/Shift-Tab, the arrow keys, Return
and Esc drive the highlight and never leak to the app underneath. Releasing the
modifier (or Return, or a click) commits: `WindowFocuser` activates the app and
raises the matching AX window — restoring it first if it was minimized. Esc
cancels. Because selection starts on the *second* window, a quick tap-and-release
flips straight to the previously used window, exactly like the system switcher.

### How the Clean Keyboard tool works

Hit **Limpar** and `KeyboardBlocker` installs a session-level `CGEventTap` that
**swallows** every `keyDown`/`keyUp`/`flagsChanged` (and, optionally, the
`NSSystemDefined` media/function keys) — so wiping the keys types nothing and
fires no shortcuts. The mouse is deliberately left untouched. A small floating
card (`CleanKeyboardOverlay`) sits near the top of the screen without covering
it: icon + text on the left, the unlock button on the right.

Two unlock paths, both of which always work while the keys are blocked:

- the on-screen **Desbloquear** button (the mouse is never blocked);
- pressing **Esc three times** — detected inside the tap, ignoring key-repeat and
  resetting on any other key, so a flat-hand wipe can't trigger it by accident.

The tap is created **before** the card appears (and only if Accessibility is
granted), so it never claims the keys are locked when they aren't. The tap is
per-process: quitting or crashing Hone restores the keyboard instantly.

### How the Quit on Close tool works

`QuitOnCloseController` attaches an `AppWindowWatcher` to every running app with a
`.regular` activation policy. Each watcher is one `AXObserver` on the app's run
loop source: `kAXWindowCreatedNotification` on the application element, plus
`kAXUIElementDestroyedNotification` on **each window** — that notification is
delivered per element, so every window (the ones already open, and each new one)
is registered individually. A watcher never reports anything on attach, only
destruction, so an app that has just launched and hasn't drawn a window yet can't
be mistaken for one that was just closed.

When a window dies, the app's remaining windows are counted after a ~0.35 s
debounce — and **quit on proof, never on silence** is the rule that decides what
"zero" means. A quit can't be taken back (Steam was once quit three minutes after
every launch, the game it had started with it), so an app is left alone unless
every one of these holds (`QuitRules`, kept free of system calls so it is unit
tested; `WindowCensus` gathers the evidence):

- **the AX query answered.** Only a clean `AXWindows` reply is an answer: a
  timeout, a refusal or an app that doesn't expose the attribute is *doubt*, not
  an empty list;
- **nothing counts as a window.** Minimized windows count (an app with a window in
  the Dock was not closed), floating palettes don't, and `AXUnknown` windows —
  the invisible helpers apps draw — only count while minimized;
- **nothing of the app is on screen.** `CGWindowListCopyWindowInfo(.optionOnScreenOnly)`
  is the veto for apps whose windows AX doesn't list (owner, layer and bounds
  only — no screen capture, no permission);
- **it isn't hidden** (⌘H) **and holds no running GUI child** — a launcher with
  its game up is in use with nothing on screen of its own (children are found
  with `proc_listchildpids`, a few levels down);
- **it was seen with a window in this Space.** `WindowStamps` records the apps
  seen with an ordinary AX window since the Spaces last changed (Space switch,
  wake, display change). An app that AX never shows a window for can't earn the
  mark, and one whose windows are all on another Space or in full screen loses it
  as soon as the user moves away. An app that itself announced a window closing,
  with no other known to its watcher, carries a stale mark over — otherwise
  closing a full-screen window (which also changes the Space) could never quit
  anything.

Zero is **confirmed a second time** one debounce later, because leaving full
screen (and a few apps mid-transition) passes through a moment with no windows.
Confirmed zero starts a countdown rather than quitting, unless the delay is set to
*Imediato* (`0`). The delay is picked from a list (10 s to 1 h, default 1 min).
`kAXWindowCreatedNotification` cancels a pending quit outright — the app is in use
again — and a further destroyed window does **not** restart the countdown, so
emptying an app one window at a time can't keep pushing its own deadline away.
When the timer fires nothing from the earlier verdict is reused: the app is still
running, still watchable, still allowed by the lists, and the whole proof above is
gathered again before it is asked to quit.

That notification is the fast path, never the only one. A window can go away with
nobody listening — in an app that never announces the destruction at all — leaving
the app windowless with no one counting. So a sweep every 20 s re-counts the
windows of every app that isn't already being decided about, and feeds the answer
through the very same proof. It costs one AX query per app, and any app that
answers with a window is dropped on the spot. An app launched less than a minute
ago is skipped (it hasn't failed to draw a window, it just hasn't got there yet),
and an app that was asked to quit is left alone for five minutes, so one that
refuses — an unsaved document, a modal sheet — is never nagged sweep after sweep.
The price of the proof: an app that was already windowless before Hone saw it with
a window is not auto-quit until it gets one.

Every decision that matters is logged — `quitting`, the countdown start, and
`left alone` with the reason (once per change, not every sweep). The full path is
needed because `log` is a zsh builtin:

```
/usr/bin/log show --predicate 'subsystem == "com.tiagof.hone" AND category == "quit-on-close"' --last 1h
```

Quitting is `NSRunningApplication.terminate()`, the normal quit AppleEvent and
never `forceTerminate`, so the app can still show its "save changes?" sheet or
refuse outright.

Two modes: **all apps except a list**, or **only the apps you pick** (two separate
lists, so switching mode doesn't lose the other). Underneath both there is a hard
floor in code — Hone itself, the **Finder**, **Steam**, apps with no bundle id, and
anything not `.regular` are never watched and never quit; the Finder because the
desktop and the Dock's Finder icon depend on it running with no windows, Steam
because it lives happily with its window closed or minimized and quitting it ends
the game it launched. The tool does no screen capture at all.

### How the Key Swap tool works

`KeySwapTap` is a session-level `CGEventTap` on `keyDown`/`keyUp`/`flagsChanged`.
For each event it crosses the ⌘ and ⌃ bits in `event.flags` — both the generic
`maskCommand`/`maskControl` and the device-dependent left/right bits from
`IOLLEvent.h`, which Chrome, Electron apps and games read straight off the event.
All bits are read from the original value first, then written back crossed, so a
pair isn't swapped twice. On `flagsChanged` the key code is swapped too
(`kVK_Command` ⇄ `kVK_Control`, and the right-hand pair), otherwise an app that
tracks the *physical* key sees Control go down while the flags say Command.

Mouse events are deliberately **not** tapped: on macOS ⌃+click is the right-click,
and swapping the modifier there would turn every ⌘+click into a context menu. The
event is always passed on — the tool rewrites keys, it never swallows them. (Under
secure input the mapping swaps them too, so for that time a tap crosses theirs back.)

Only *hardware* key presses are swapped. An event posted by another process — a
clipboard manager firing ⌘V, a launcher replaying a shortcut, a text expander —
means "run this shortcut", not "the user pressed the key marked ⌘"; swapping it
would hand the app a shortcut nobody asked for. Those carry a source pid that
isn't 0, and pass through untouched.

Tab is never swapped: ⌘Tab stays the app switcher (⌘ sits where Alt does on a PC
keyboard, so it *is* Alt-Tab) and ⌃Tab keeps cycling tabs, as on Windows. The Dock
keeps the switcher open for as long as ⌘ is held and commits on its release, so
the whole hold has to look like one plain ⌘ press. By the time Tab arrives the
system has already been shown the *swapped* modifier going down, so on that Tab
the tap posts — ahead of it, via `CGEventTapPostEvent` — a release of the
modifier it was shown and a press of the one physically held, and from then on
reports that key as itself (Tab, Shift-Tab, arrows, Q, the release) until it comes
back up. Events posted from a tap skip that tap, so they are never re-swapped.

An optional per-app exception list passes events through untouched for the apps on
it. The frontmost bundle id is cached and refreshed from a
`didActivateApplicationNotification` observer rather than asked per keystroke —
that IPC round-trip inside the callback is enough for the OS to kill the tap by
timeout. While an app holds *secure input* (a password field, or an app that forgot to
let go of it) no tap gets key presses, and the swap moves into the HID mapping: see
[below](#how-the-keyboard-tools-work-under-secure-input).

### How the Key Remap tool works

Unlike Key Swap, this is **not** an event tap. `KeyRemapEngine` writes the system's
`UserKeyMapping` property (through `HIDKeyMapping`, its one owner) with a public
`IOHIDEventSystemClient` — the same list `hidutil property --set` and System Settings'
Modifier Keys write. Each entry is a source and a destination HID usage
(`page << 32 | usage`: the Fn / 🌐 key is usage 3 on Apple's vendor page 0xFF, the
modifiers and every other key live on page 7).
The remap happens before an event exists, so a remapped Fn is wholly the new key
(Fn as ⌃ + arrows is ⌃ + arrows; an event tap would already get Home/End), every app and
password field sees the new key, and nothing reads the keyboard — no Accessibility
and no Input Monitoring. Nothing is written until a key is actually remapped.

⌃ ⌥ ⌘ are remapped on both sides: left to left and right to right when the destination
has sides (⌃ ⌥ ⌘ ⇧), and both to the one key otherwise. Fn becomes the *left* modifier.
"Desligada" maps a key to usage 0 of the keyboard page, which is "no event".

The mapping is one list shared with whoever else writes to it, so the engine reads it
first, keeps every entry that isn't its own and replaces only the ones for the same
source key. What it wrote is remembered in `keyRemap.applied`: `stop()` takes out
exactly those pairs (and a launch with the tool off does the same, after a crash that
never got to), leaving anybody else's entries alone. The pure part — the key catalogue,
choices to pairs, merging and removing — is in `KeyRemapRules` and tested without the
HID system.

The system forgets the mapping on a restart and a keyboard plugged in later may not have
it, so it is written again after wake (`NSWorkspace.didWakeNotification`) and whenever a
keyboard service appears (`IOServiceAddMatchingNotification`, ~1 s after the last one).

Key Swap is an event tap, so it runs *after* the HID mapping: with both on, Fn → ⌃
reaches the apps as ⌘. The pane says so when a destination is ⌃ or ⌘ and Key Swap is on.

### How the keyboard tools answer without the main thread

macOS holds every key an active tap listens to until the tap answers, with the mouse
waiting behind it. So Key Swap, Alt-Tab and Windows Shortcuts answer on a thread of their
own (`EventTapThread`), and an ordinary key never waits for Hone's interface, however busy.
The exception is Scroll (off by default), whose tap still answers on the main thread:

- **What is needed to answer is kept there**, under a lock, and the main thread tells it of
  every change: the app in front, the exceptions, the switches, the swap in the HID mapping
  (`KeySwapRewriter`, `AltTabFilter`, `WindowsShortcutsFilter`).
- **What follows from a key goes to the main thread afterwards**, in order, through
  `MainRelay`. ⌥Tab is swallowed and counts as an open switcher at once; if there was
  nothing to switch between, the main thread says so with the number of that session, so it
  can't close a newer one.
- **⌘Q is held there too**, without asking: the main thread gets the time it went down and
  the time it came up, so however late it hears of them a short press never quits.
- **Only a key that can be another Windows shortcut waits** (⌥ + arrows, ⌘X, ⌘V and F2 in the
  Finder, a click on a window's traffic lights), and not for long: the main thread has 0.4 s
  to take it, or it goes to the app as it was typed and is not looked at again, and then
  0.4 s to answer. What a later answer types is sent straight to the app.
- **What is typed right after a switch waits for it**, 0.3 s at most in all, or it would land
  in the window being left.

### How the keyboard tools work under secure input

While any app holds secure input (`IsSecureEventInputEnabled()`), macOS gives event taps
no key presses, only modifier changes. Key Swap, Alt-Tab and Windows Shortcuts would stop,
sometimes for hours. `SecureInputFallback` looks at that switch four times a second while
one of the three is running and, for as long as it is on, stands in for the taps without
reading the keyboard:

- **⌘ ⇄ ⌃ goes into the HID mapping.** The mapping sends each key once and doesn't chain,
  so `HIDKeyMapping` works the swap into whatever is there (Key Remap's Fn → ⌃ becomes
  Fn → ⌘) and shows everybody else the mapping without it. It only changes with every
  modifier up: one that is down would come up as the other and stay stuck. Meanwhile Key
  Swap's tap lets keys through, and a second one crosses the modifiers of *mouse* events
  back, so ⌃+click is still the right-click.
- **The shortcuts become system hotkeys** (`RegisterEventHotKey`), registered only while
  they mean something: the Finder ones with the Finder in front, ⌘V only with a cut
  waiting, the arrows and Esc only with the switcher open. `SecureInputHotKeys.wanted` is
  the pure function that says which. A key that turns out not to be ours is handed to the
  app with `postToPid`, which passes no hotkey on the way, and so is a held ⌘Q that fires
  (to the app in front, never to the system, where it would set off our own hotkey).
- **The system's own hotkeys on the same keys are turned off in SkyLight**, because they
  win over ours: ⌘Tab and ⌘⇧Tab (the Dock's switcher) while one of ours sits on them (Alt-Tab on
  ⌘, or the swap making the key marked ⌃ come as ⌘), and, with the switcher open, ⌃ + arrows (Spaces, Mission
  Control, App Exposé: 79-82, 32-35) so the arrows move through the list. An arrow one is
  only touched if it is still on its stock combination (read with
  `CGSGetSymbolicHotKeyValue`) and was on; one the user moved or turned off is left alone
  (here Mission Control and App Exposé are on F9 and F10). A switch that refuses to go
  off doesn't stop the rest from being registered.
- **With the list open, Q, W, H and M are taken** on the switcher's modifier, so they don't
  quit, close, hide or minimize the app behind it (in the tap they go nowhere).
- **⌃Tab in apps that only pick when ⌃ comes up** (VS Code, JetBrains): the Tab Hone
  sends has no ⌃ going down before it, so one is sent (`flagsChanged`, once per
  sequence) and let go with the ⌘ of the event, or by the next look, the end of the block,
  a change of app in front or Hone quitting.
- **Smooth scrolling** crosses the modifiers of the events it re-posts while the swap is in
  the mapping, so ⌃ + scroll still zooms.
- **Clippy's panel** gives the focus back to the app it came from when it is closed with
  Esc or its shortcut, since it has to activate Hone to take keys under secure input.

What is changed in the system is written down first and put back when the block ends, when
the tool or Hone stops, and on the next launch after a crash (`keySwap.hidBase`,
`secureInput.symbolicHotKeysOff`).

**If Hone dies in the middle of a block** (Force Quit, a crash, SIGKILL) it can't put
anything back, and the keyboard would stay crossed. So while there is something out of
place (a block, the swap in the mapping, a system hotkey off) a small detached `sh`
(`SecureInputWatchdog`, on the Sleepy watchdog) waits for Hone's PID to go and opens the app
again, whose launch runs the restore above. It opens nothing if a Hone of the same user
is already running, and not twice within 60 s. It is stopped when Hone quits normally
(SIGTERM and SIGINT now quit it normally too). It only exists when Hone runs from a `.app`.

Limits:
- With the swap on and Alt-Tab *not* on ⌘, the two Tabs are crossed during a block, and a
  held ⌃Tab doesn't repeat.
- With Alt-Tab off, or on another modifier, the Dock's own switcher is the one on ⌘Tab and
  Hone can't see it open during a block: a Q there starts the "hold to quit" of the app in
  front instead of quitting the one picked in the list.
- Keys Hone hands on go to the app in front, not to a floating panel over it.

## Adding a new tool

1. Create `Sources/Hone/Modules/<Name>/<Name>Module.swift` conforming to
   `HoneModule` (see `ScrollModule` for the full shape).
2. Add one line to `ModuleManager.registerModules()`.

That's it — the menu row, the settings sidebar entry, persistence, and the
permission flow are all wired off the protocol.

## Roadmap

- **Window Peek** polish: migrate thumbnails to ScreenCaptureKit (drop the
  deprecated capture API), support left/right Dock positions, keyboard navigation
  and click-to-close-window.
- Per-app scroll overrides (exclusion list) for the Scroll tool.
- App icon + stable signing (so Accessibility grants survive rebuilds) + Sparkle updates.
- Future modules: window snapping, clipboard history…
