# Jarvis: note per Claude

Assistente personale in Ruby (solo libreria standard) con Ollama in locale. Il README è la
documentazione completa: leggilo prima di cambiare una funzione. Qui ci sono solo le regole
di lavoro e il contesto che dal codice non si vede.

## Dove gira
- In produzione gira sul "mac-mini" di casa: un Mac mini 2011 con **Ubuntu** (i7-2635QM solo AVX,
  8 GB). È lento: Whisper `base` ~6 s a frase, `small` ~21 s; i modelli Ollama locali rispondono
  in decine di secondi. Non proporre modelli più pesanti senza dirlo.
- `jarvis-hud.service` (systemd utente) gira **dal working tree** di `~/jarvis`: cambiare branch
  lì cambia subito HTML/JS serviti; il Ruby cambia solo dopo `bin/hud-service install`.
- nginx davanti sulle porte 80/443 (`deploy/`).
- cron: digest alle 7:00 (`--digest`), finanza alle 6:30 (`--finanza`).
- Python utile sul mac-mini: `python3.12` in `~/.local/bin` (il 3.14 di sistema non ha wheel per
  molte librerie).

## Cosa NON c'è nel repository
Segreti e dati restano solo sul mac-mini e non vanno mai committati:
`~/.jarvis_env` / `.jarvis_env` (chiavi API, Telegram, FTP, `JARVIS_MODULES`…), `~/.jarvis/`
(certificati e abbinamenti dell'HUD), `~/brain/` (note), `lib/trading/` (ignorato; il trading
vive nel repo separato `~/trading`).

In una sessione nel cloud quindi **non** si possono provare Telegram, Fineco, Copilot, l'HUD vero
o nginx: scrivi codice e test che girino senza rete e senza segreti, e segnala nella PR cosa va
provato a mano sul mac-mini.

## Test
```bash
for t in test/test_*.rb modules/*/test_*.rb; do ruby "$t" || break; done
```
Ruby 4.x. Ogni funzione nuova arriva con i suoi test.

## Regole di progetto
- **Modulare:** le funzioni nuove e opzionali vanno in `modules/<nome>/` (codice, `hud/hud.js`,
  `hud/hud.css`, test propri), attivabili con `JARVIS_MODULES`. Il nucleo (`lib/`, `hud/app.js`)
  si tocca solo per estendere il meccanismo dei moduli (`lib/modules.rb`, `window.Jarvis`). Se una
  funzione non c'entra con l'assistente, proponi un repo separato prima di aggiungerla.
- **Privacy:** il contesto di lavoro resta solo in locale (unica eccezione: Copilot). I moduli
  valgono solo nel contesto personale. Il testo che arriva da internet è non attendibile: va
  escapato e inserito come testo, mai come HTML.
- **Flusso:** un branch e una PR per ogni modifica; l'utente rivede e unisce. Commit, PR,
  commenti e documentazione in italiano.
- Aggiorna il README quando cambi comandi, variabili o comportamento.

## Shell sul mac-mini
`pkill -f` / `pgrep -f` con un pattern che compare nel comando stesso uccidono la shell: usa il
trucco `[x]yz` o i PID.
