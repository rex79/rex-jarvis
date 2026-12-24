# Jarvis

Assistente locale in Ruby (solo libreria standard) basato su Ollama, con un "second brain" di note Markdown.

## Requisiti
- Ruby 3.x, Ollama in esecuzione
- `ollama pull qwen3.5:4b` e `ollama pull nomic-embed-text`

## Uso
```bash
mkdir -p ~/brain          # metti qui le tue note .md
ruby jarvis.rb --index    # indicizza (solo i file cambiati)
ruby jarvis.rb            # chat
ruby test/test_tools.rb   # test
```

## Configurazione (variabili d'ambiente)
`JARVIS_MODEL`, `JARVIS_EMBED_MODEL`, `JARVIS_BRAIN` (default `~/brain`), `OLLAMA_URL`.

### Indicizzazione lenta su CPU vecchie
`nomic-embed-text` è in formato F16: sulle CPU senza istruzioni F16C (`grep f16c /proc/cpuinfo` non
trova nulla, come sul Mac mini 2011) un frammento richiede ~50 s. La versione quantizzata ne impiega ~4
e dà vettori quasi identici, quindi l'indice esistente resta valido:
```bash
printf 'FROM nomic-embed-text\n' > /tmp/Modelfile
ollama create nomic-embed-text-q8 --quantize q8_0 -f /tmp/Modelfile
echo 'JARVIS_EMBED_MODEL=nomic-embed-text-q8' >> ~/.jarvis_env
```
L'indice viene salvato dopo ogni file, dai più recenti: se l'indicizzazione si interrompe, la volta
dopo riprende da dove era arrivata.

## Tool dell'agente
`search_notes`, `list_files`, `read_file`, `save_note`, `current_time`.
L'accesso ai file è limitato alla cartella note.

## Daily digest
Raccoglie Reddit, Hacker News, blog e GitHub (`config/sources.yml`), deduplica e classifica
con regole semplici, poi riassume in italiano i migliori con Ollama. Il risultato è
`~/brain/digest/AAAA-MM-GG.md` e viene indicizzato, quindi `search_notes` lo trova.

```bash
ruby jarvis.rb --digest --dry-run   # solo raccolta e classifica, senza Ollama
ruby jarvis.rb --digest             # digest completo
```
Ogni mattina alle 7 con cron (`crontab -e`):
```
0 7 * * * cd ~/jarvis && ruby jarvis.rb --digest >> ~/jarvis-digest.log 2>&1
```
### Digest con un modello online (OpenRouter)
Solo il digest può usare un provider online; chat e note restano su Ollama locale
(i frammenti delle note non escono dalla macchina). Il digest invia a OpenRouter solo
titoli e testi di contenuti pubblici.
Metti le impostazioni in `~/.jarvis_env` (letto in automatico, ignorato da git):
```bash
OPENROUTER_API_KEY=sk-or-...
JARVIS_DIGEST_PROVIDER=openrouter
JARVIS_DIGEST_MODEL=provider/modello   # vedi openrouter.ai/models
```
```bash
chmod 600 ~/.jarvis_env   # solo tu puoi leggerlo (Jarvis avvisa se è troppo aperto)
ruby jarvis.rb --digest
```
Una variabile già presente nell'ambiente ha la precedenza sul file. Un altro percorso si
indica con `JARVIS_ENV_FILE`. Il cron funziona senza altro, perché Jarvis legge il file da solo.
Se la chiave è errata o il credito è finito il digest si ferma subito con un messaggio chiaro.

Variabili: `JARVIS_DIGEST_PROVIDER` (`ollama`, `openrouter` o `claude`), `JARVIS_DIGEST_MODEL`
(con Ollama default = modello principale, con OpenRouter obbligatorio), `JARVIS_DIGEST_ITEMS` (8),
`JARVIS_DIGEST_HOURS` (48), `GITHUB_TOKEN` (opzionale, alza i limiti dell'API).
I contenuti dei feed sono non attendibili: il modello che li riassume non ha tool
e i link nel digest li scrive il codice, non il modello.

### Digest e ricette con l'abbonamento Claude
Con Claude Code installato sul Mac mini, digest e ricette della dispensa possono usare il tuo piano Claude
invece di OpenRouter: consumano i limiti dell'abbonamento, gli stessi di Claude Code. Chat, note e contesto
di lavoro restano su Ollama locale.

1. `claude setup-token` apre il browser e stampa un token valido un anno (il normale accesso scade, e il cron
   non può rifarlo). Copialo solo in `~/.jarvis_env`, mai in chat o nel repository.
2. In `~/.jarvis_env`:
   ```bash
   CLAUDE_CODE_OAUTH_TOKEN=...
   JARVIS_DIGEST_PROVIDER=claude
   ```
3. `bin/hud-service install`, poi prova con `ruby jarvis.rb --ask "personale: la ricetta della carbonara"`.

- **Riserva:** se `OPENROUTER_API_KEY` e `JARVIS_DIGEST_MODEL` (o `JARVIS_DISPENSA_MODEL`) ci sono ancora,
  quando Claude non risponde o i limiti sono finiti Jarvis usa OpenRouter per 15 minuti, poi riprova. Quelle
  richieste si pagano a consumo: togli la chiave se non le vuoi.
- **Modello:** `JARVIS_CLAUDE_MODEL` (default `haiku`, veloce e leggero sui limiti; oppure `sonnet`).
- **Sicurezza:** Claude parte senza strumenti, MCP, hook né impostazioni, in una cartella vuota, e non vede le
  altre chiavi. `ANTHROPIC_API_KEY` non gli viene passata, così non si paga l'API per sbaglio.
- `JARVIS_CLAUDE_BIN` indica dove si trova `claude` se non è in `~/.local/bin` o nel `PATH`.

### Reddit con OAuth
Reddit limita spesso i feed RSS pubblici (errore 429). Con un'app gratuita di tipo *script*
(reddit.com/prefs/apps) Jarvis usa l'API ufficiale. Servono solo id e secret dell'app,
**non** la password dell'account: legge contenuti pubblici. In `~/.jarvis_env`:
```
REDDIT_CLIENT_ID=...
REDDIT_CLIENT_SECRET=...
REDDIT_USER_AGENT=jarvis-digest/0.1 by u/tuo_username
```
Senza credenziali, o se l'API rifiuta quelle indicate, il digest usa i feed RSS e lo segnala.
Il token resta in memoria e non viene mai scritto su disco né stampato.

### Memoria dei link già visti
Dopo ogni digest i contenuti pubblicati vengono registrati in `~/brain/digest/.visti.json`
(link e titolo normalizzati, voci più vecchie di 30 giorni eliminate). Il giorno dopo non
ricompaiono e al loro posto entrano altre voci. Rilanciare il digest nello stesso giorno
mantiene quelle già pubblicate oggi. Se un giorno non c'è nulla di nuovo, non viene creato
nessun file. Per ripartire da zero basta cancellare `~/brain/digest/.visti.json`.

### Interfaccia web
`ruby jarvis.rb --site` trasforma i digest in `~/brain/digest/*.md` in un sito statico in
`~/jarvis-site` (cambiabile con `JARVIS_SITE_DIR`): ultimo digest in home, archivio per giorno,
ricerca, voci "poco rilevanti" solo attenuate (con un interruttore per nasconderle; i contatori delle sezioni seguono le card visibili), tema chiaro/scuro, adatto al telefono.
Viene rigenerato da solo alla fine di ogni `--digest`. Nessuna risorsa esterna: HTML, CSS e JS inline.
Titoli e testi arrivano da internet, quindi sono sempre escapati e i link accettati sono solo http(s).

Per consultarlo dalla rete di casa serve solo un server di file (il sito pubblica solo quella
cartella, non `~/brain`). Sul Mac mini:
```bash
python3 -m http.server 8080 --bind 0.0.0.0 --directory ~/jarvis-site
```
poi `http://<ip-del-mac-mini>:8080` dal telefono o dal computer. Non esporlo su internet: non ha
autenticazione. Per l'accesso da fuori casa usa una VPN (per esempio Tailscale).

Per averlo sempre attivo all'avvio, crea `~/.config/systemd/user/jarvis-site.service`:
```ini
[Unit]
Description=Jarvis site

[Service]
ExecStart=/usr/bin/python3 -m http.server 8080 --bind 0.0.0.0 --directory %h/jarvis-site
Restart=on-failure

[Install]
WantedBy=default.target
```
```bash
systemctl --user daemon-reload && systemctl --user enable --now jarvis-site
loginctl enable-linger "$USER"   # resta attivo anche senza sessione aperta
```

### Pubblicazione su uno spazio web (FTPS/SFTP)
Se non vuoi servire il sito dal Mac mini, Jarvis può caricarlo sul tuo hosting. In `~/.jarvis_env`:
```
JARVIS_FTP_URL=ftps://ftp.tuodominio.it/public_html/jarvis/
JARVIS_FTP_USER=...
JARVIS_FTP_PASSWORD=...
```
```bash
ruby jarvis.rb --publish   # genera il sito e lo carica
```
Con `JARVIS_FTP_URL` impostata, ogni `--digest` pubblica da solo alla fine (un errore di upload
non perde il digest). Usa `curl`: schemi `ftps://` (TLS implicito), `sftp://` oppure `ftp://`, che
pretende comunque TLS esplicito; l'FTP in chiaro si consente solo con `JARVIS_FTP_ALLOW_PLAIN=1`
(sconsigliato: la password viaggia in chiaro). Le credenziali passano a `curl` da stdin, non stanno
nell'URL né nella lista dei processi e vengono oscurate negli errori. `index.html` è caricato per ultimo.

Attenzione: lo spazio web è **pubblico**. Le pagine hanno `noindex` e c'è un `robots.txt`, ma non
sono una protezione: metti una password sulla cartella dal pannello dell'hosting (es. "Directory
Privacy" in cPanel o `.htaccess` con Basic auth) e non pubblicare nulla di riservato.

### Fonti e punteggio
Le fonti sono in `config/sources.yml`; ogni feed accetta queste opzioni:
`boost` (punti extra per le fonti primarie), `max_items` (tetto di voci di quella fonte in un digest),
`hours` (finestra di freschezza: 48 di default, più lunga per blog e newsletter che pubblicano di rado —
la memoria dei link visti evita i doppioni), `title_prefix`, `exclude_url` ed `exclude_title` (regex).
Le parole chiave contano come parola intera ("rag" non scatta su "storage"; "llm" vale anche per "LLMs")
e il loro contributo ha un tetto, così una voce piena di parole chiave non schiaccia le fonti primarie.
Il digest ha 10 voci (`JARVIS_DIGEST_ITEMS`).

Fonti valutate e scartate: il feed di OpenAI (quasi solo storie di clienti), Mistral (nessun feed),
il blog di Qwen (fermo da oltre un anno), arXiv (centinaia di articoli al giorno), TechCrunch e The Verge
(troppo rumore generalista) e le fonti in italiano (richiederebbero parole chiave in italiano).
Un feed che smette di funzionare viene saltato con un avviso: non ferma il digest.

### Progetti GitHub
La sezione cerca i repository nuovi più seguiti, un gruppo di interessi per fonte (`type: github` in
`config/sources.yml`): skill e agenti (Claude Code, MCP), modelli locali, casa e self-hosting, Ruby e
"scoperte", cioè i più seguiti di qualsiasi argomento. Ogni gruppo ha un tetto di voci, così nessun tema
occupa tutta la sezione. Per seguire un interesse nuovo aggiungi una riga con i suoi `topics` (i topic di
GitHub) o `queries` (qualificatori di ricerca), `days`, `min_stars` e, se il topic attira repository
fuori tema, `require_text`. Senza `GITHUB_TOKEN` le ricerche sono distanziate di 7 secondi (limite di
10 al minuto): il digest impiega circa un minuto e mezzo in più.

### Categorie
Ogni fonte ha una `category` (in `config/sources.yml`): Ufficiali, Analisi e newsletter, Community
(Reddit, Hacker News, Lobsters), Ricerca e stampa, Progetti GitHub. Ogni categoria ha dei posti
garantiti (`slots`): così Reddit, che ha molte voci e un bonus di posizione, non occupa tutto il digest
e le fonti primarie, che pubblicano di rado, hanno sempre il loro spazio. I posti che una categoria
non riempie passano alle migliori voci rimaste. Il totale è la somma dei posti (16 di default;
`JARVIS_DIGEST_ITEMS` lo limita). Nel digest ogni voce ha la riga `Categoria:` e nel sito le voci sono
raggruppate in sezioni, con una barra per saltare dall'una all'altra e le card su più colonne sugli
schermi larghi. I digest vecchi, senza categorie, restano una lista unica.

## Trading (progetto separato)
L'analisi dei titoli con TradingAgents, i segnali crypto e il bot Telegram che li legge non fanno più
parte di Jarvis: stanno in un repo a sé (`~/trading`, comando `ruby trading.rb`). Continuano a scrivere
le note in `~/brain/trading` e `~/brain/signals`, che `--index` indicizza come tutte le altre: `search_notes`
le trova ancora. La dashboard non le mostra più.

## Moduli (casa)
Le funzioni che non servono a tutti stanno fuori dal nucleo, ognuna in `modules/<nome>/` con il suo codice,
i suoi dati, il suo pezzo di dashboard e i suoi test. Si accendono per macchina in `~/.jarvis_env`:
```
JARVIS_MODULES=cucina,dispensa,voce
```
Senza quella riga Jarvis è quello di sempre. I moduli valgono solo nel contesto personale: un comando con
parole o prefisso di lavoro non li raggiunge mai. Per scriverne uno nuovo basta una cartella con
`<nome>.rb` (una classe che eredita da `Modules::Base`, vedi `lib/modules.rb`) e, se serve, `hud/hud.js` e
`hud/hud.css`: può riconoscere comandi con regole fisse, dare strumenti all'agente, esporre API sotto
`/api/modules/<nome>/`, aggiungere una sezione alla dashboard con `Jarvis.addView`, allegare link alle
risposte e dichiarare i siti che la dashboard può mostrare in un riquadro interno (`frame_sources`).

### Dispensa
Cosa c'è in congelatore, frigo e dispensa, e cosa cucinarci. Detto a voce o scritto:

| Frase | Cosa succede |
|---|---|
| "Aggiungi al congelatore due confezioni di piselli e il pane" | li segna (anche "metti in frigo…", "ho messo nel freezer…") |
| "Cosa ho in congelatore?" · "Cosa ho in casa?" | elenca |
| "Ho finito i piselli" · "Togli il pollo dal freezer" | li toglie |
| "Cercami la ricetta della carbonara" · "Un'idea per un dolce?" | risponde a quello che chiedi, senza guardare cosa hai in casa |
| "Cerca su Cookidoo il risotto ai funghi" · "Cerca sul Bimby la vellutata di zucca" · "Apri Cookidoo" | apre subito la ricerca di Cookidoo, senza passare dal modello |
| "Aprila" · "Apri la seconda" · "Apri la carbonara" | dopo le idee di Jarvis, apre quel piatto su Cookidoo (entro 10 minuti) |
| "Chiudi la ricetta" · "Torna a Jarvis" | chiude Cookidoo e torna alla dashboard |
| "Cosa cucino con quello che ho in casa?" · "Una ricetta con gli avanzi" | propone due o tre piatti con gli alimenti segnati |
| "Ho in frigo zucchine e uova, cosa posso cucinare?" | come sopra: nominare frigo, congelatore o dispensa basta |
| "Come si fa il risotto?" · "Ho voglia di pizza" | frasi che sembrano di cucina: risponde lo stesso modello, che se non è cucina le lascia all'agente |
| "Vai con quello che ho in frigo" | riprende la richiesta di poco prima (entro 10 minuti) usando gli alimenti segnati |
| "Cosa ho in congelatore e che posso mangiare a pranzo o cena?" | elenca e propone |

- **Elenco:** `~/brain/casa/dispensa.md`, una nota come le altre (indicizzata, correggibile a mano). Aggiungere,
  togliere ed elencare usa regole fisse, senza modello: risposta immediata e sempre uguale.
- **Ricette e idee per i pasti:** Claude se `JARVIS_DIGEST_PROVIDER=claude`, altrimenti un modello su
  OpenRouter (`JARVIS_DISPENSA_MODEL` o quello del digest), a cui arriva la tua frase; l'elenco degli alimenti gli arriva solo quando chiedi di usare quello
  che hai (un posto, "in casa", "quello che ho", "gli avanzi"). Se non risponde e avevi chiesto di usare
  quello che hai, ricevi comunque l'elenco.
- **Cosa esce dal computer:** solo la frase di cucina e, se lo chiedi, l'elenco degli alimenti. Mai le note
  né altro del contesto personale. Le frasi che parlano di note, appunti o promemoria ("scrivi una nota con
  la ricetta…") restano all'agente locale, e se cominci con **personale** valgono solo le richieste chiare
  ("la ricetta di…", "cosa cucino…"): le frasi dubbie non vengono mandate fuori per capire se sono di cucina.
- **Provarlo dal terminale:** `ruby jarvis.rb --ask "personale: cercami la ricetta della carbonara"` stampa la
  risposta e, sotto, i link di Cookidoo.
- **Dashboard:** sezione **Dispensa** con i tre elenchi; un tocco su un alimento chiede conferma, il secondo
  lo toglie, e ogni elenco ha un campo per aggiungere a mano.
- **Cookidoo (Bimby):** sotto le idee per i pasti compare un pulsante per ogni piatto proposto, che apre la
  ricerca di Cookidoo già compilata; in cima alla sezione c'è anche un campo per cercare a mano. Jarvis
  prepara solo l'indirizzo: non legge il sito e non conosce le tue credenziali. La pagina si apre in un
  riquadro sopra la dashboard (resta lo schermo intero) e **Torna a Jarvis** lo chiude. Se dentro il
  riquadro Cookidoo non ti riconosce come abbonato, **Apri in una scheda** lo apre nel browser normale.
  `JARVIS_COOKIDOO_SEARCH` cambia la pagina di ricerca (default `https://cookidoo.it/search/it-IT`).

### Cucina
Timer e lista della spesa, con regole fisse: risposta immediata, nessun modello, nulla esce da casa.

| Frase | Cosa succede |
|---|---|
| "Timer pasta 9 minuti" · "Un timer di un quarto d'ora per il riso" · "Avvisami tra 20 minuti di girare il pollo" | avvia un timer (fino a 10 insieme) |
| "Quanto manca?" · "Quanto manca alla pasta?" | dice il tempo rimasto |
| "Aggiungi 2 minuti al timer della pasta" · "Altri 5 minuti" | lo allunga |
| "Ferma il timer" · "Ferma tutti i timer" | lo ferma (chiede quale, se sono più di uno) |
| "Aggiungi il burro alla lista della spesa" · "Devo comprare il pane" | lo segna |
| "Cosa devo comprare?" · "Togli il burro dalla lista della spesa" · "Svuota la lista della spesa" | legge, toglie, svuota (con conferma) |
| "Ho finito i piselli" | li toglie dalla dispensa e propone di aggiungerli alla lista: rispondi "sì" o "no" |
| "Ho comprato il pane" | lo toglie dalla lista e chiede dove metterlo: "in dispensa" |

- **Timer:** stanno sul Mac mini (`~/.jarvis/cucina_timer.json`), quindi restano se il tablet si ricarica o la
  dashboard riparte. Suonano su ogni dashboard aperta, con un avviso a tutto schermo; il conto si vede anche
  sopra una ricetta di Cookidoo. **Se nessuna dashboard è aperta non suona nulla.**
- **Suono:** i browser lo permettono solo dopo un tocco sulla pagina: se serve, lo ricorda un avviso accanto al
  timer. Il volume è quello multimediale del tablet.
- **Schermo acceso:** con un timer attivo, una ricetta aperta o il tasto **Tieni acceso lo schermo** (3 ore) la
  dashboard non va a riposo e chiede al browser di non spegnere lo schermo. Serve HTTPS (`JARVIS_HUD_TLS=1`).
- **Lista della spesa:** `~/brain/casa/spesa.md`, correggibile a mano. Un tocco su una voce mostra dove metterla
  una volta comprata. I passaggi da e verso la dispensa valgono se è acceso anche quel modulo.

### Voce
Il tasto **Voce** della dashboard accende la modalità vocale: Jarvis ascolta una frase (finisce da sola dopo
una pausa), la trascrive, risponde a schermo e ad alta voce, poi torna ad ascoltare. Si spegne con lo stesso
tasto, dicendo "basta" o dopo 15 secondi di silenzio.

```bash
bin/setup-voce            # faster-whisper in .venv-voce e modello Whisper (default base, ~150 MB)
```
- **Trascrizione locale:** l'audio va dal tablet al Mac mini, che lo trascrive con Whisper e lo cancella
  subito: non esce da casa. Log in `~/.jarvis/voce.log`.
- **Tempi sul Mac mini del 2011:** Whisper lavora sempre su una finestra di 30 secondi, quindi il tempo non
  dipende dalla lunghezza della frase: circa 6 secondi con `base` (default), 3 con `tiny` (sbaglia più
  parole), 21 con `small`. Si sceglie con `JARVIS_VOCE_MODEL`, poi `bin/setup-voce` per scaricarlo.
- **Risposta a voce:** la legge il tablet con la sua sintesi vocale (serve una voce italiana installata).
- **HTTPS obbligatorio:** i browser concedono il microfono solo alle pagine sicure. In `~/.jarvis_env` metti
  `JARVIS_HUD_TLS=1` e rilancia `bin/hud-service install`: il Mac mini si genera un certificato suo
  (`~/.jarvis/hud_cert.pem`, valido 5 anni per i suoi nomi e indirizzi) e la dashboard passa a
  `https://192.168.2.26:7777`. Sul tablet, la prima volta, Chrome avvisa che il certificato non è
  riconosciuto: **Avanzate → Procedi**, poi abbina di nuovo il dispositivo (l'indirizzo è cambiato) e
  concedi il microfono. Se Chrome non lo chiede, installa il certificato sul tablet (Impostazioni →
  Sicurezza → Installa un certificato → Certificato CA).

## Installazione su una nuova macchina
```bash
git clone git@github.com:rex79/rex-jarvis.git && cd rex-jarvis
bin/setup            # requisiti, modelli Ollama adatti alla RAM, cartelle, ~/.jarvis_env, test
```
`bin/setup --no-pull` salta il download dei modelli. Un `~/.jarvis_env` esistente non viene mai
modificato: lo script indica le righe mancanti.

## Contesti: lavoro e personale
Jarvis ha due contesti separati, ognuno con le sue note, il suo modello e i suoi strumenti.

| | Lavoro | Personale |
|---|---|---|
| Note | `JARVIS_WORK_DIR` (default `~/jarvis-work`) | `JARVIS_BRAIN` (default `~/brain`, come il digest) |
| Modello | `JARVIS_WORK_MODEL`, **solo locale** | `JARVIS_MODEL` |
| Strumenti | note | note, musica (`JARVIS_MUSIC_APP`: Music o Spotify) |

- **Privacy del contesto di lavoro:** se `OLLAMA_URL` non punta a questo computer (`localhost`,
  `127.0.0.1`, `::1`), Jarvis si rifiuta di avviare il contesto di lavoro e di indicizzarne le note.
  Ogni contesto legge e scrive solo nella sua cartella e può usare solo i suoi strumenti.
- **Smistamento:** il prefisso `lavoro:` o `personale:` sceglie il contesto; altrimenti decidono le
  parole chiave (basta un segnale di lavoro per restare nel contesto di lavoro) e, se non bastano, un
  modello locale. Nel dubbio vince il lavoro, dove nulla esce dal computer.

```bash
ruby jarvis.rb                                   # chat, ogni messaggio va al contesto giusto
ruby jarvis.rb --ask "personale: metti la playlist Focus"
ruby jarvis.rb --ask "che riunioni ho segnato?" --context work
ruby jarvis.rb --index                           # indicizza le note di entrambi i contesti
```
La prima volta che Jarvis controlla un'app musicale, macOS chiede il permesso di automazione per il
Terminale: va concesso (una volta per Musica e una per Spotify).

Comandi rapidi: pausa, riprendi/continua, avanti e indietro sulla musica ("riprendi la musica",
"Jarvis, pausa", "prossima canzone", "ferma Spotify") sono riconosciuti con regole fisse, senza
modello: istantanei e sempre uguali. Un comando con parole di lavoro non è mai un comando rapido.
Le richieste più complesse (una playlist, un brano) passano all'agente.

Musica: l'app preferita è `JARVIS_MUSIC_APP` (Music o Spotify); nominandola nel comando ("metti
Spotify", "pausa su Apple Music") si usa quella. Solo "play" avvia un'app chiusa: pausa, avanti e
indietro non aprono nulla. Con Spotify: play, pausa, avanti e indietro; cercare una playlist o un
brano per nome richiede la Web API di Spotify (OAuth), non ancora supportata.

## Dashboard (HUD)
```bash
ruby jarvis.rb --hud            # poi apri http://localhost:7777
ruby jarvis.rb --hud --port 8080
```
Interfaccia in stile Jarvis: reattore animato (accelera mentre elabora), orologio, console comandi
(stesso smistamento lavoro/personale della CLI, tasto `/` per scrivere), sistema (carico, RAM,
batteria, disco), modelli Ollama in memoria, indicatore di privacy del contesto di lavoro, Spotify o
Musica (cosa suona e comandi) e i titoli dell'ultimo digest. Si adatta al telefono e rispetta
"riduci movimento".

Digest nella dashboard: il sito pubblicato dal Mac mini contiene anche `digest.json` (ultimo digest
con titoli, fonti, categorie, link e riassunti). Sul Mac di lavoro, in `~/.jarvis_env`:
```
JARVIS_DIGEST_URL=https://tuodominio.it/jarvis/
# solo se la cartella è protetta da password (Basic auth, accettata solo su https):
JARVIS_DIGEST_USER=...
JARVIS_DIGEST_PASSWORD=...
```
La dashboard lo scarica al massimo ogni 15 minuti e, se il sito non risponde, mostra l'ultima copia con
un avviso. Senza `JARVIS_DIGEST_URL` usa i digest locali in `~/brain/digest`. Il contenuto arriva da
internet: viene validato (solo link http(s), lunghezze limitate) e inserito solo come testo.

Sicurezza: il server ascolta solo su `127.0.0.1` (non è raggiungibile dalla rete), accetta solo
Host `localhost`/`127.0.0.1` sulla sua porta (difesa dal DNS rebinding), le API richiedono un token
casuale generato a ogni avvio e le POST con un Origin diverso vengono rifiutate; Content Security
Policy senza script inline e testo dal server inserito sempre come testo, mai come HTML.

### Dashboard sempre attiva (macOS)
```bash
bin/hud-service install     # parte al login e si riavvia se si ferma (porta: JARVIS_HUD_PORT, default 7777)
bin/hud-service status      # stato del servizio e della dashboard
bin/hud-service logs        # ultime righe di ~/Library/Logs/jarvis-hud.log
bin/hud-service open        # apre la dashboard
bin/hud-service uninstall   # ferma e rimuove
```
Usa un LaunchAgent (`~/Library/LaunchAgents/com.jarvis.hud.plist`). Dopo un `git pull` che cambia il
codice Ruby, rilancia `bin/hud-service install` per riavviarlo con la versione nuova (HTML, CSS e JS
della dashboard invece si aggiornano subito). Ollama deve essere attivo: l'app di Ollama parte al login.

### Dashboard personale sul Mac mini (tablet)
Sul Mac mini la dashboard ascolta sulla rete di casa, così un tablet può aprirla nel browser:
```bash
bin/hud-service install                                 # avvia ruby jarvis.rb --hud --lan come servizio systemd utente
sudo ufw allow from 192.168.2.0/24 to any port 7777 proto tcp
sudo loginctl enable-linger $USER                       # parte anche senza login
ruby jarvis.rb --hud-pair                               # codice monouso per abbinare un dispositivo (10 minuti)
ruby jarvis.rb --hud-revoke                             # tablet perso: rimuove tutti gli abbinamenti
```
Sul tablet apri `http://192.168.2.26:7777` e inserisci il codice. Dopo un `git pull` che cambia il codice
Ruby rilancia `bin/hud-service install`.

**Senza numero di porta (nginx):** `sudo deploy/installa-nginx.sh` mette davanti nginx con la
configurazione `deploy/nginx-jarvis.conf`: `http://192.168.2.26` rimanda a `https://192.168.2.26/`
(dashboard) e `/digest/` porta al digest e alla pagina Finanza (dashboard servizi, porta 8080). Usa il
certificato in `~/.jarvis` e passa all'HUD Host e Origin con la sua porta, così i suoi controlli restano
validi. Ogni dispositivo va abbinato di nuovo sul nuovo indirizzo; le porte 7777 e 8080 restano attive.
Con ufw attivo: `sudo ufw allow from 192.168.2.0/24 to any port 80,443 proto tcp`.

- **Interfaccia per il tocco:** una sezione alla volta con pulsanti grandi (Casa, Jarvis, Digest, Sistema,
  più le sezioni dei moduli accesi). **Schermo intero**, in alto a destra, toglie le barre del browser.
  Dopo 3 minuti senza tocchi compare la schermata a riposo con l'ora, che si sposta di poco ogni minuto
  per non segnare lo schermo; un tocco la chiude. Tenere acceso lo schermo spetta al tablet (app kiosk o
  impostazioni). Dopo un `git pull` che cambia solo HTML, CSS o JS basta ricaricare la pagina.
- **Solo contesto personale:** i comandi non arrivano mai al contesto di lavoro e il pannello
  Audio è nascosto (i comandi musicali funzionano solo su macOS).
- **Accesso:** la pagina non contiene token. Ogni dispositivo ne ottiene uno suo con il codice (5 tentativi,
  poi il codice non vale più); sul Mac mini, in `~/.jarvis/hud_pairing.json`, restano solo le impronte.
  Host accettati: indirizzi privati e nome della macchina, più `JARVIS_HUD_HOSTS`. `JARVIS_HUD_BIND` cambia
  l'indirizzo di ascolto.
- **Limite:** senza `JARVIS_HUD_TLS=1` il traffico è HTTP in chiaro sulla LAN, quindi chi è sulla stessa rete
  Wi-Fi potrebbe leggerlo. Con HTTPS (vedi il modulo Voce) viaggia cifrato con il certificato del Mac mini.

## Finanza (modules/finanza)
Il piccolo portafoglio Fineco (ETF azionario globale + ETF monetario + PAC): ogni mattina alle 6:30 Jarvis
aggiorna `finanza.html` sul sito del digest e manda su Telegram (via `hermes send`) solo le proposte nuove,
il riepilogo della domenica e il promemoria due giorni prima della rata.

- Impostazioni: `~/brain/finanza/portafoglio.yml` (creato al primo avvio: obiettivo, cuscinetto, ETF, PAC, soglie, fonti).
- Acquisti: `~/brain/finanza/movimenti.csv` (`data,isin,quote,prezzo,nota`). Con `pac.attivo: true` le rate le
  aggiunge Jarvis al prezzo di chiusura del giorno di esecuzione (stima, correggibile a mano).
- Le proposte nascono solo da regole in codice (`Finanza::Rules`); Ollama riassume le notizie in una frase e basta.
- Dati: prezzi Yahoo Finance, tassi API BCE, notizie RSS (Sole 24 Ore, FT, BCE, MarketWatch).

```bash
ruby jarvis.rb --finanza --dry-run   # stampa il report, senza Ollama, Telegram né upload
ruby jarvis.rb --finanza             # giro completo
ruby modules/finanza/test_finanza.rb
```
Cron: `30 6 * * * cd ~/jarvis && ruby jarvis.rb --finanza >> ~/jarvis-finanza.log 2>&1`.
Variabili opzionali: `JARVIS_FINANZA_MODEL` (default il modello principale), `HERMES_BIN`.
Con `finanza` in `JARVIS_MODULES`, in chat "come va il portafoglio?" risponde con l'ultimo riepilogo.
