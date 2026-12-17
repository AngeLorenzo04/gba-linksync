<p align="center">
  <img src="assets/app_icon_1024.png" alt="GBA LinkSync Logo" width="120" />
</p>

<h1 align="center">GBA LinkSync</h1>

<p align="center">
  <strong>Emulatore Game Boy Advance open-source per Windows, Linux e Android</strong><br/>
  Sync <strong>Cloud Globale (da qualsiasi rete 4G/5G/Wi-Fi)</strong> con <strong>Branching stile Git</strong>, <strong>QR Code universale</strong> e <strong>Telefono Android come Joystick LAN</strong>.
</p>

<p align="center">
  <a href="https://github.com/AngeLorenzo04/gba-linksync/releases/latest"><strong>Scarica l'ultima Release (Windows / Linux / Android)</strong></a>
</p>

## Anteprima

| Libreria & Sync ROM su Google Drive | Gameplay Desktop (mGBA nativo + Turbo) |
| :---: | :---: |
| ![Libreria e Google Drive Sync](assets/screenshots/library.png) | ![Gameplay Desktop su Apotris](assets/screenshots/gameplay_desktop.png) |

| Save Time Machine & Branching (stile Git) | Risoluzione Conflitti Visiva |
| :---: | :---: |
| ![Save Time Machine e Branching](assets/screenshots/time_machine.png) | ![Risoluzione Conflitti con Screenshot](assets/screenshots/conflict_resolution.png) |

*(Tutti gli screenshot mostrano esclusivamente giochi GBA homebrew open-source come [Apotris](https://akouzoukos.com/apotris/).)*

---

## Cos'è e Come Funziona

**GBA LinkSync** unisce un unico client nativo **Flutter** (Windows, Linux e Android) al core di emulazione **`mGBA 0.10.5`** (compilato in C nativo via `dart:ffi` a `-O3`/`/O2`) e un **Cloud Sync globale su Supabase** (PostgreSQL + Row Level Security + Storage privato + Edge Function per QR Login), mantenendo comunque opzionale il backend **Go + PostgreSQL** self-hosted via Docker.

- **Sync da qualsiasi rete (zero configurazione):** registrati o accedi una volta e sincronizza salvataggi, branch, screenshot e *Continua qui* ovunque ti trovi — in **4G/5G**, sulla Wi-Fi di casa, da PC Windows/Linux o da telefono Android, senza dover condividere la stessa rete locale né tenere acceso un server sul PC.
- **ROM sempre tue (BYOS — Google Drive privato opzionale):** nessuna ROM viene mai ospitata sui server di GBA LinkSync. Puoi importare `.gba` localmente **oppure** collegare il **tuo Google Drive personale** (cartella privata `appDataFolder`, 15 GB gratis): le ROM caricate dal PC compaiono direttamente dentro l'app sul telefono (e viceversa!) pronte da scaricare compresse con 1 tap, con verifica `SHA-256` automatica.
- **Salvataggi `.sav` (SRAM/Flash/EEPROM) come *Source of Truth*:** file leggeri (32–128 KB) portabili al 100% tra ARM (Android) e x86_64 (Windows/Linux), salvati prima in locale con **scrittura atomica** e **10 backup locali automatici**, poi sincronizzati in cloud con screenshot `240×160` e isolamento dati per utente (RLS).
- **Nessun driver per il Joystick:** controllando sia l'app PC sia l'app Android, il telefono invia i tasti direttamente all'emulatore PC tramite pacchetti **UDP da 12 byte su rete locale** (3–8 ms su Wi-Fi 5GHz, con watchdog anti-tasti bloccati da `200ms`).

---

## Download e Installazione Rapida

Scarica i pacchetti pronti dalla pagina **[Releases](https://github.com/AngeLorenzo04/gba-linksync/releases/latest)**:

### Android
1. Scarica **`GBA-LinkSync-android-arm64.apk`** sul telefono e toccalo per installarlo *(abilita "Installa app sconosciute" se richiesto)*.
2. Apri l'app e importa le tue ROM `.gba` locali.

### Windows (x64)
1. Scarica **`GBA-LinkSync-windows-x64.zip`** ed **estrai tutti i file** nella stessa cartella (affinché `gba_linksync.exe` trovi `mgba_bridge.dll` e le librerie accanto).
2. Avvia **`gba_linksync.exe`** *(se Windows SmartScreen chiede conferma perché l'app non ha firma commerciale → "Ulteriori informazioni" → "Esegui comunque")*.

### Linux (x64)
1. Assicurati di avere GTK3 (`sudo apt install -y libgtk-3-0`).
2. Scarica **`GBA-LinkSync-linux-x64.tar.gz`**, estrailo ed esegui `./gba_linksync`.
3. Se compili da sorgente su Ubuntu, puoi installarlo direttamente nel **Menu Applicazioni** con icona e comando globale `gba-linksync`:
   ```bash
   ./scripts/install_linux_desktop.sh
   ```

---

## Guida alle Funzionalità

### 1. Giocare (Online e 100% Offline)
- Premi **"Importa ROM .gba"** nella Libreria per aggiungere un gioco (puoi giocare da subito anche **senza account e senza internet**, ad esempio in modalità aereo).
- **Auto-save in-game:** ogni volta che salvi dal menu interno del gioco, un watcher nativo in C (`FNV-1a`) rileva la modifica entro 2 secondi, salva su disco locale (mantenendo una cronologia locale degli ultimi 10 salvataggi) e sincronizza in cloud in background senza bloccare gli FPS.
- **Coda offline automatica:** se salvi mentre sei offline o fuori dalla Wi-Fi di casa, il salvataggio viene accodato localmente; appena torni connesso al server compare il banner **"Sincronizza ora"** (o sincronizza in automatico).
- **Impostazioni Emulazione (icona `tune` o pill FPS in alto nel gioco):**
  - **Limite FPS / Velocità (salvato in automatico):** `60 FPS (1x GBA)`, `90 FPS (1.5x)`, `120 FPS (2x, default PC)`, `144 FPS`, `240 FPS (4x)` e `MAX (Turbo fino a 650+ FPS)`
  - **Fullscreen nativo Desktop (Windows & Linux):** premi **`F11`** (o il pulsante Fullscreen nella barra) ed **`Esc`** per uscire
  - **Frame Skip:** `0 (Fluidità max)`, `1 (Leggero)`, `2 (Turbo)`
  - **Filtro Video:** `Pixel-Perfect` (nitido) oppure `Smooth` (bilineare)
  - **Contatore FPS live** e *(su Android)* **slider Opacità controlli** (`25%–100%`) per la modalità orizzontale a schermo pieno.

**Controlli Desktop (Windows & Linux):**

| Azione GBA | Tasto Tastiera |
| :--- | :--- |
| **D-Pad** | Frecce direzionali |
| **A / B** | `Z` / `X` |
| **L / R** | `A` / `S` |
| **Start / Select** | `Enter` / `Backspace` (o `Shift Destro`) |
| **Fast-Forward (240 FPS)** | `Spazio` (tieni premuto) |
| **MAX Turbo (Uncapped)** | `Tab` (tieni premuto) |
| **Schermo intero** | `F11` (`Esc` per uscire) |

**Controlli Mobile (Android):**
- **Verticale:** schermo GBA a tutta larghezza in alto + plancia GBA ergonomica sotto (`L`/`R`, D-Pad vettoriale a croce con supporto slide continuo, `A`/`B` inclinati, `SELECT`/`START`).
- **Orizzontale:** display GBA **full-height** (a tutta altezza) con controlli semi-trasparenti sovrapposti agli angoli.

---

### 2. Sync Cloud Globale (Pronto all'uso) o Self-Hosted (Opzionale)

#### Cloud Globale (Default — nessuna configurazione!)
Appena apri l'app (su Android, Windows o Linux):
1. Tocca l'icona **Accedi** in alto a destra: l'app è già collegata al **Cloud Globale (Supabase EU)**.
2. Crea un account con **Email + Password** (se richiesto, conferma il link ricevuto via email) e accedi sui tuoi dispositivi.
3. Da quel momento tutti i tuoi salvataggi `.sav`, i tuoi branch e gli screenshot si sincronizzano da **qualsiasi rete** (4G/5G/Wi-Fi). Ogni account vede esclusivamente i propri salvataggi (isolamento garantito lato database tramite **Row Level Security**).

#### Opzionale: Server Self-Hosted (Docker)
Se preferisci tenere il database interamente sul tuo PC/VPS in rete locale, avvia il backend Go + PostgreSQL 16 incluso:

```bash
docker compose up --build -d
curl http://localhost:8080/healthz
# Output atteso: {"service":"gba-linksync-server","status":"ok"}
```

Poi nella schermata **Accedi** premi **"Server"** e inserisci l'URL del tuo server LAN (es. `http://192.168.0.231:8080`), oppure inquadra il **QR Server LAN** dal menu Account sul PC.

---

### 2.5 Sync Bidirezionale ROM con il tuo Google Drive (PC ↔ Telefono)
Non vuoi trasferire manualmente le `.gba` tra PC e smartphone?
1. Nella schermata **Libreria**, clicca **"Collega Drive"** e accedi con il tuo account Google.
2. Quando importi una ROM su **PC** (o sul **Telefono**), GBA LinkSync la comprime automaticamente in `.gba.gz` e la salva nello spazio privato invisibile (`appDataFolder`) del **tuo Google Drive**.
3. Sull'altro dispositivo, la ROM compare automaticamente nella sezione **"Disponibili sul tuo Google Drive"**: premi **`Scarica`** → l'app scarica, decomprime, verifica l'integrità `SHA-256`, la aggiunge ai tuoi giochi e aggancia i tuoi salvataggi cloud!

---

### 3. Login Rapido Telefono → PC con QR Code (funziona anche da reti diverse!)
1. Accedi prima sullo **smartphone**.
2. Apri l'app sul **PC**, vai su **Accedi** e clicca **"Collega subito con QR Code dal telefono"** (appare un QR monouso valido 120 secondi con countdown live).
3. Sul telefono tocca l'icona **Scanner QR** in alto a destra e inquadra il monitor del PC → conferma su **"Autorizza"** → il PC riceve una sessione indipendente e si autentica istantaneamente!

---

### 4. Branching & Save Time Machine (stile Git) + Risoluzione Conflitti
Premi il pulsante **"Branch"** su un gioco nella Libreria (oppure il badge del ramo nella barra mentre giochi):
- **Branch multipli:** crea rami nominali per lo stesso gioco (es. `main`, `Prima della Lega`, `Run Nuzlocke`, `Boss Fight`) a partire da qualsiasi salvataggio passato.
- **Time Machine visiva:** scorri la timeline verticale con gli screenshot di ogni salvataggio (tocca uno screenshot per ingrandirlo), **ripristina un punto nel tempo** senza cancellare lo storico oppure **biforca un nuovo branch da quella revisione**.
- **Zero sovrascritture silenziose (`409 Conflict`):** se giochi offline sia su telefono sia su PC sullo stesso ramo, al momento del sync appare la finestra di **Risoluzione Conflitto** con entrambi gli screenshot affiancati e 3 scelte sicure:
  1. **Usa Cloud**
  2. **Usa Locale**
  3. **Tieni Entrambi (Nuovo Branch)**

---

### 5. Usare il Telefono Android come Joystick per il PC
Puoi trasformare lo smartphone nel gamepad a bassa latenza del PC in **2 modi**:

#### Modo A — Diretto tramite QR o PIN (funziona anche senza server!)
1. Apri un gioco sul **PC** (Windows o Linux) e clicca l'icona **Gamepad** in alto a destra.
2. Sul **telefono** (dalla Libreria) tocca l'icona **Gamepad** (o lo **Scanner QR Universale**) e inquadra il QR sul monitor — oppure passa al tab **PIN Pad** e inserisci **IP, Porta UDP e PIN a 6 cifre** mostrati sul PC.
3. Il telefono passa subito in **Modalità Joystick "alla cieca"** (schermo sempre attivo con `wakelock`, **D-Pad flottante** ovunque appoggi il pollice sinistro, grandi aree `A`/`B` con feedback aptico, tasti `L`/`R`, `2x` Fast-Forward e `Quick Save` remoto).

#### Modo B — Automatico con Handoff *"Continua qui"*
1. Mentre stai giocando su **Android** (con account collegato al server), apri la Libreria sul **PC**.
2. In alto compare automaticamente il banner **"Stai giocando a [Titolo] su android — Continua qui"**.
3. Clicca **"Continua qui"**: il telefono salva e sincronizza il `.sav`, la partita si apre subito sul monitor del PC dal punto esatto e lo smartphone si commuta automaticamente in **Modalità Joystick**!

> *Nota rete LAN:* assicurati che PC e telefono siano sulla stessa Wi-Fi senza AP Isolation e che il firewall del PC consenta il traffico UDP locale. Se il Wi-Fi cade, un watchdog da `200ms` azzera automaticamente i tasti sul PC per evitare input bloccati.

---

## Struttura del Repository & Sviluppo da Sorgente

```text
/
├── supabase/                     # Migrazioni Postgres + RLS + RPC atomica + Edge Function qr-auth
├── docker-compose.yml            # (Opzionale) Self-hosted PostgreSQL 16 + Go Sync Server
├── server/                       # (Opzionale) Backend Go self-hosted
├── native/
│   ├── mgba/                     # Submodule Git mGBA pinnato a tag 0.10.5 (MPL-2.0)
│   └── mgba_bridge/              # Wrapper C minimale (libmgba_bridge.so / mgba_bridge.dll) + smoke test
├── app/                          # Client unificato Flutter (Windows, Linux, Android)
├── assets/                       # Logo master 1024x1024
├── scripts/                      # Build APK via Docker + Installer Desktop Linux
└── .github/workflows/            # CI/CD Release (Win/Linux/Android) + Supabase Keepalive
```

### Clonare e Testare
```bash
git clone --recursive https://github.com/AngeLorenzo04/gba-linksync.git
cd gba-linksync

# 1. Test backend Go (via Docker)
docker run --rm -v "$PWD/server:/src" -w /src golang:1.23-alpine go test -v ./...

# 2. Test & build client Flutter (Linux)
cd app
flutter pub get
flutter test
flutter build linux --release

# 3. Build APK Android via Docker (zero installazione Android Studio sull'host)
cd ..
./scripts/build_android_apk.sh
```

---

## Nota Legale, Privacy & Licenze

- **Progetto indipendente open-source:** GBA LinkSync non è affiliato, approvato né sponsorizzato da Nintendo Co., Ltd.
- **Nessuna ROM commerciale e nessun BIOS proprietario** sono inclusi nel repository o ospitati sui server di GBA LinkSync. Progettato per giochi homebrew e backup personali; il sync opzionale delle ROM usa esclusivamente la cartella privata (`drive.appdata`) del Google Drive personale dell'utente.
- **Licenza:** rilasciato sotto **[Mozilla Public License 2.0 (MPL-2.0)](LICENSE)**. Il core di emulazione **[mGBA 0.10.5](https://github.com/mgba-emu/mgba)** (Copyright Jeffrey Pfau) è integrato come submodule sotto licenza **MPL-2.0**.
- **Privacy & Cancellazione Dati:** leggi l'informativa completa in **[PRIVACY.md](PRIVACY.md)**. Puoi eliminare permanentemente il tuo account e tutti i salvataggi dal cloud in qualsiasi momento direttamente dall'app (**Account → Elimina account e dati**).
