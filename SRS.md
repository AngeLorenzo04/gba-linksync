# Software Requirements Specification (SRS)

**Nome provvisorio progetto:** **GBA LinkSync**  
**Modalità:** Open-Source / Progetto Personale (*for fun* — zero paywall, zero ads, self-hostable)  
**Piattaforme Target:** **Linux Desktop** (app nativa) + **Android** (app nativa)  
**Riferimento validazione:** `VALIDATION_REPORT.md`

---

## 1. Obiettivo del Sistema

Costruire un emulatore **Game Boy Advance (GBA)** nativo per **Linux Desktop** e **Android** basato su un unico codebase condiviso e sul core `libmgba`, caratterizzato da tre pilastri distintivi:

1. **Sync Offline-First dei Salvataggi con Branching (stile Git):** i salvataggi SRAM (`.sav`) vengono versionati su rami nominali (*"Run principale"*, *"Prima della Lega"*, *"Nuzlocke"*) con screenshot di anteprima e gestione sicura dei conflitti senza mai perdere progressi.
2. **Auth & Pairing Rapido via QR Code (Telefono → PC):** stile WhatsApp Web/Discord, per collegare l'app desktop allo stesso account senza digitare credenziali.
3. **Handoff "Continua qui" + Modalità Joystick LAN:** passaggio istantaneo di una partita dal telefono al PC con commutazione automatica dello smartphone in controller a bassa latenza (UDP su LAN, zero driver kernel).

---

## 2. Vincoli & Principi Non Negoziabili

- **Zero ROM e zero BIOS sul server:** le ROM GBA e l'eventuale BIOS restano **100% locali** sui dispositivi dell'utente (e mai nel repository Git). I test automatici e le demo usano esclusivamente ROM homebrew open-source / pubblico dominio.
- **SRAM (`.sav`) come *Source of Truth*:** i file `.sav` sono compatti (32–128 KB) e universalmente portabili tra ARM (Android) e x86_64/ARM64 (Linux). I save states sono opzionali (v0.2+) e strettamente vincolati alla corrispondenza esatta di `core_version` e `rom_sha256`.
- **Offline-First & Immutabilità:** ogni salvataggio viene prima scritto su disco locale e registrato su SQLite; la sincronizzazione avviene in background. In caso di divergenza offline tra due dispositivi, **non si sovrascrive mai automaticamente**: si presenta una schermata di risoluzione conflitto con screenshot.
- **Core `mGBA` Pinnato:** entrambi i client (Linux e Android) compilano la **stessa esatta versione/commit** di `mGBA` (licenza MPL 2.0, con dovuta attribuzione in-app).

---

## 3. Architettura & Stack Tecnologico

```
┌────────────────────────────────────────┐     ┌────────────────────────────────────────┐
│        Android App (Flutter)           │     │       Linux Desktop App (Flutter)      │
│  ┌──────────────┐  ┌────────────────┐  │     │  ┌──────────────┐  ┌────────────────┐  │
│  │ UI + Touch   │  │ Sync Engine    │  │     │  │ UI + Input   │  │ Sync Engine    │  │
│  │ JoystickView │  │ SQLite Offline │  │     │  │ Keyboard/Pad │  │ SQLite Offline │  │
│  └──────┬───────┘  └───────┬────────┘  │     │  └──────┬───────┘  └───────┬────────┘  │
│         │   dart:ffi       │           │     │         │   dart:ffi       │           │
│  ┌──────▼──────────────────┴────────┐  │     │  ┌──────▼──────────────────┴────────┐  │
│  │   libmgba + mgba_bridge.c (C)    │  │     │  │   libmgba + mgba_bridge.c (C)    │  │
│  └──────────────────────────────────┘  │     │  └──────────────────────────────────┘  │
└───────────────┬──────────────▲─────────┘     └─────────▲──────────────┬───────────────┘
                │              │   UDP LAN (12 byte)     │              │
                │              └─────────────────────────┘              │
                │ REST + WebSocket (Auth QR, Sync, Handoff Presence)    │
                ▼                                                       ▼
┌───────────────────────────────────────────────────────────────────────────────────────┐
│                      Sync Backend Self-Hostable (Docker Compose)                      │
│   ┌───────────────────────────┐   ┌────────────────────┐   ┌───────────────────────┐  │
│   │  Go Server (REST + WS)    │──▶│  PostgreSQL (Meta) │   │ File / S3 Storage     │  │
│   │  Auth, Branching, Hub     │   │  Users/Branches/   │   │ (.sav + WebP thumbs)  │  │
│   └───────────────────────────┘   │  Revisions         │   └───────────────────────┘  │
│                                   └────────────────────┘                              │
└───────────────────────────────────────────────────────────────────────────────────────┘
```

### 3.1 Client Unificato (Linux + Android)
- **Framework:** **Flutter** (Dart) con target nativi `linux` e `android`.
- **Emulazione:** submodule `mGBA` (pinnato es. `0.10.x`) + sottile wrapper C (`native/mgba_bridge`) compilato come shared library (`.so`) tramite CMake su Linux e Android NDK, collegato via `dart:ffi`.
  - Video: framebuffer GBA `240×160` RGBA @ `59.7275 Hz` renderizzato pixel-perfect (nearest-neighbor).
  - Audio: stream PCM stereo (44.1 kHz / 48 kHz) con ring buffer a bassa latenza.
- **Database Locale (Offline-First):** **SQLite** (via `drift` o `sqlite3`) per catalogo ROM locali, alberi di revisioni in cache e coda di sync persistente.
- **QR & LAN:**
  - Generazione QR su Linux (`qr_flutter`), scansione QR su Android (`mobile_scanner`).
  - Controller LAN via `RawDatagramSocket` (UDP nativo Dart) + discovery mDNS opzionale.

### 3.2 Backend Self-Hostable
- **Linguaggio:** **Go** (singolo binario leggero, ottima concorrenza per WebSocket).
- **Database Metadati:** **PostgreSQL** (con migrazioni SQL versionate).
- **Storage Binari:** astrazione `BlobStore` (default: directory su volume Docker per semplicità in locale; opzionale S3/MinIO/R2).
- **Deploy:** singolo `docker-compose.yml` per avviare tutto in locale o su un VPS/homelab.

---

## 4. Requisiti Funzionali

### 4.1 Gestione ROM Locali & Identificazione (FR-01)
- L'utente seleziona una cartella locale (Linux) o importa file `.gba` tramite Storage Access Framework (Android).
- All'importazione, il client calcola localmente:
  - `rom_sha256` (identificativo univoco della ROM).
  - `game_title` (byte `0xA0..0xAB` dell'header GBA) e `game_code` (byte `0xAC..0xAF`).
- Le ROM non vengono mai inviate al server; solo `rom_sha256`, `game_code` e `game_title` vengono usati per collegare i salvataggi tra dispositivi.

### 4.2 Emulazione GBA Core (FR-02)
- Avvio, pausa, ripresa, reset, salvataggio SRAM automatico su flush della cartuccia e alla chiusura/pausa dell'app.
- **Linux:** input da tastiera (rimappabile) + gamepad USB/Bluetooth + input remoto UDP dal telefono.
- **Android:** overlay touch ergonomico (D-Pad, A, B, L, R, Start, Select) + supporto gamepad Bluetooth.
- **Import/Export `.sav`:** possibilità di esportare o importare manualmente file `.sav` standard (compatibili con mGBA / RetroArch `.srm`) per zero lock-in.

### 4.3 Autenticazione & QR Code Login Telefono → PC (FR-03)
- Registrazione/login standard (email + password con Argon2id e JWT access + refresh token).
- **Flusso QR Code (Telefono già loggato → PC non loggato):**
  1. Il PC invia `POST /api/v1/auth/qr/init` → riceve `session_id` e `challenge` (TTL **120 secondi**, monouso) e apre `WS /ws/qr/{session_id}`.
  2. Il PC visualizza un QR Code con payload compatto:
     ```json
     {"v":1,"t":"qr_auth","s":"<session_id>","c":"<challenge>","srv":"<server_url>"}
     ```
  3. L'app Android scansiona il QR, mostra una schermata di conferma (*"Collegare Linux Desktop al tuo account?"*) e chiama `POST /api/v1/auth/qr/approve` autenticata con il proprio JWT.
  4. Il backend valida `session_id` + `challenge` (non scaduto, non usato), registra il nuovo `device` PC e invia i token al PC sul WebSocket aperto, chiudendo la sessione QR.

### 4.4 Motore di Sync Offline-First & Branching "Save Time Machine" (FR-04)
- Ogni gioco (`user_id + rom_sha256`) possiede uno o più **Branch** (di default esiste il branch `"main"`).
- Ogni salvataggio crea una **Save Revision** immutabile legata a un `parent_revision_id`, comprensiva di:
  - file `.sav` + checksum `sav_sha256`;
  - **screenshot del frame corrente** (WebP/PNG compresso `240×160`, ~10–25 KB);
  - `device_id`, `created_at`, `playtime_delta_sec`, `note` opzionale.
- **Operazioni Branching:**
  - **Crea Branch:** crea un nuovo ramo nominale (es. *"Prima della Lega"*, *"Run Nuzlocke"*) a partire da qualsiasi `revision_id` esistente.
  - **Cambia Branch:** salva eventuali modifiche pendenti sul ramo attivo, quindi carica in emulatore il `.sav` della `head_revision_id` del ramo selezionato.
  - **Time Machine / Ripristina:** visualizza la timeline di un ramo (con screenshot, data, dispositivo) e permette di ripristinare una revisione precedente creando un nuovo commit in testa o un nuovo branch (nessuna cancellazione distruttiva).
- **Protocollo di Sync & Gestione Conflitti:**
  - Al push (`POST /api/v1/games/{rom_sha256}/branches/{branch_id}/revisions`), il client invia `expected_head_revision_id`.
  - Se `expected_head_revision_id == remote_head_revision_id` → **Fast-Forward** (accettato, `201 Created`).
  - Se `expected_head_revision_id != remote_head_revision_id` → **`409 Conflict`** con i metadati e lo screenshot della revisione remota più recente.
  - **UI Risoluzione Conflitto:** mostra affiancati *Locale* vs *Remoto* (screenshot, dispositivo, data/ora, dimensione) con 3 scelte sicure:
    1. **Mantieni Remoto** (archivia il locale come nuovo branch automatico `conflict-<timestamp>` o lo scarta esplicitamente).
    2. **Mantieni Locale** (crea una nuova revisione sopra la testa remota conservando quella remota nello storico).
    3. **Tieni Entrambi (Crea Branch)** (crea un nuovo ramo nominale con la versione locale e sincronizza entrambi).

### 4.5 Handoff "Continua qui" (PC) & Modalità Joystick LAN (FR-05 — Milestone v0.2)
- **Presence WebSocket (`WS /ws/presence`):** quando un client avvia una partita, notifica `{type: "session_active", device_id, rom_sha256, game_title, branch_id}`.
- **Banner *"Continua qui"* su PC:** se il telefono sta giocando e l'utente apre l'app sul PC, compare il banner *"Stai giocando a [Titolo] sul telefono — Continua qui?"*.
- **Sequenza Handoff:**
  1. Il PC avvia il proprio listener UDP su una porta locale effimera, genera un `udp_session_token` (32-bit random) e invia via WS `handoff_request {target_device_id, pc_lan_ips, udp_port, udp_session_token}`.
  2. Il telefono mette in pausa l'emulazione, forza il flush della SRAM `.sav`, esegue il push della nuova `save_revision` e invia via WS `handoff_ready {revision_id}`.
  3. Il PC scarica la `revision_id`, carica la ROM locale corrispondente (`rom_sha256`) con quel `.sav` e avvia il gioco sul monitor. *(Se la ROM manca sul PC, avvisa l'utente prima di interrompere il telefono).*
  4. Il telefono commuta automaticamente nella **ControllerView (Modalità Joystick)** verso `pc_lan_ip:udp_port`.
- **Protocollo Controller UDP (12 byte fissi, Big-Endian):**
  ```
  Byte 0..1  : magic          (uint16 = 0x4742, "GB")
  Byte 2..5  : session_token  (uint32 — token sessione concordato via WS o QR LAN)
  Byte 6..9  : seq_num        (uint32 — monotonico; scarta se seq_num <= last_seq)
  Byte 10..11: buttons_mask   (uint16 bitmask)
               bit 0: A        bit 5: Left      bit 10: FastForward (hold/toggle)
               bit 1: B        bit 6: Up        bit 11: QuickSave trigger
               bit 2: Select   bit 7: Down      bit 15: Heartbeat flag
               bit 3: Start    bit 8: R
               bit 4: Right    bit 9: L
  ```
- **Requisiti Ergonomici & Failsafe Controller:**
  - Invio immediato ad ogni evento touch + **heartbeat ogni 50ms**.
  - **Watchdog PC (Dead-Man Switch):** se non arrivano pacchetti validi per **200ms**, il PC azzera `buttons_mask = 0` per prevenire tasti bloccati.
  - **UI "alla cieca" (Android):** `wakelock` attivo, D-Pad flottante nella metà sinistra (centrato dove poggia il pollice), grandi aree A/B nella metà destra, **feedback aptico** su pressione/rilascio/cambio direzione, barra superiore discreta per *Fast-Forward*, *Quick Save* e indicatore latenza/connessione.
  - Diagnostica chiara se il pacchetto UDP non raggiunge il PC dopo 1,5s (es. *"Controlla di essere sulla stessa Wi-Fi o che il firewall Linux permetta UDP sulla porta X"*).

---

## 5. Schema Database (PostgreSQL — Modello Concettuale)

- `users`: `id (UUID PK)`, `email (UNIQUE)`, `password_hash`, `created_at`
- `devices`: `id (UUID PK)`, `user_id (FK)`, `name`, `platform ('linux' | 'android')`, `refresh_token_hash`, `last_seen_at`
- `qr_auth_sessions`: `id (UUID PK)`, `challenge_hash`, `status ('pending' | 'approved' | 'expired')`, `approved_by_user_id`, `expires_at`
- `games`: `id (UUID PK)`, `user_id (FK)`, `rom_sha256`, `game_code`, `title`, `created_at` — `UNIQUE(user_id, rom_sha256)`
- `branches`: `id (UUID PK)`, `game_id (FK)`, `name`, `head_revision_id (UUID NULL)`, `created_at` — `UNIQUE(game_id, name)`
- `save_revisions`: `id (UUID PK)`, `branch_id (FK)`, `parent_revision_id (UUID NULL)`, `device_id (FK)`, `sav_sha256`, `sav_size_bytes`, `sav_blob_key`, `screenshot_blob_key`, `playtime_delta_sec`, `note`, `created_at`

---

## 6. Struttura del Repository (Monorepo)

```text
/
├── VALIDATION_REPORT.md      # Report validazione Idea Council
├── SRS.md                    # Questo documento di specifiche
├── AGENT.md                  # Regole operative e piano per gli agenti
├── docker-compose.yml        # Postgres + Go Sync Server (avvio locale 1-comando)
├── native/
│   ├── mgba/                 # Git submodule mGBA pinnato a tag stabile (es. 0.10.x)
│   └── mgba_bridge/          # Wrapper C minimale (CMakeLists.txt, mgba_bridge.h/.c)
├── server/                   # Backend Go (REST API, WS Hub, Postgres migrations, BlobStore)
└── app/                      # Client unificato Flutter (Linux Desktop + Android)
```

---

## 7. Milestone & Criteri di Accettazione

### Milestone v0.1 — Emulatore + QR Auth + Sync con Branching
- [ ] `native/mgba_bridge` compila su Linux e Android NDK ed esegue una ROM homebrew GBA a ~60fps con audio e salvataggio `.sav`.
- [ ] Backend Go + Postgres partono con `docker compose up` e passano i test unitari/integrazione su auth, QR login, branching e rilevamento conflitti `409`.
- [ ] App Linux e Android si autenticano via **QR Code** (Android → Linux).
- [ ] Sync offline-first end-to-end: gioco su Android (anche in modalità aereo), torno online, sincronizzo, apro Linux e riprendo dal punto esatto; conflitto forzato risolto via UI con screenshot; creazione e cambio branch funzionanti.

### Milestone v0.2 — Handoff "Continua qui" & Modalità Joystick
- [ ] Presence WebSocket attiva tra dispositivi dello stesso account.
- [ ] Banner *"Continua qui"* su Linux esegue flush + sync + apertura gioco e commuta Android in `ControllerView`.
- [ ] Input UDP end-to-end funzionante su LAN (<10ms su 5GHz) con D-Pad flottante, haptics, `wakelock` e watchdog 200ms verificato scollegando il Wi-Fi.
- [ ] *(Opzionale)* Quick Resume tramite save state sincronizzato solo a parità esatta di `core_version` + `rom_sha256`.
