# Software Requirements Specification (SRS)

**Nome progetto:** **GBA LinkSync**  
**Versione Specifica:** `v0.3.0`  
**Modalità:** Open-Source / Progetto Personale (*for fun* — zero paywall, zero ads, Cloud globale pronto all'uso + opzione self-hostable)  
**Piattaforme Target:** **Windows Desktop (x64)** + **Linux Desktop (x64)** + **Android (ARM64)**  

---

## 1. Obiettivo del Sistema

Costruire un emulatore **Game Boy Advance (GBA)** nativo per **Windows**, **Linux** e **Android** basato su un unico codebase Flutter condiviso e sul core nativo **`mGBA 0.10.5`**, caratterizzato da quattro pilastri distintivi:

1. **Sync Cloud Globale Offline-First con Branching (stile Git):** i salvataggi `.sav` (SRAM/Flash/EEPROM) vengono salvati prima in locale (con scrittura atomica e cronologia locale di 10 backup), poi versionati nel cloud su rami nominali (*"main"*, *"Prima della Lega"*, *"Nuzlocke"*) con screenshot di anteprima `240×160` e risoluzione non distruttiva dei conflitti. Funziona da **qualsiasi rete (4G/5G/Wi-Fi)** tramite **Supabase Cloud** (oppure su server Go self-hosted in LAN).
2. **Protocollo QR Code Universale (`qr_auth`, `udp_pad`, `srv_cfg`) + Fallback PIN:** un unico scanner QR su smartphone riconosce automaticamente login PC (Telefono → PC anche da reti diverse), pairing Joystick LAN (con fallback PIN a 6 cifre) e configurazione di eventuali server LAN self-hosted.
3. **Handoff *"Continua qui"* + Modalità Joystick LAN:** passaggio rapido di una partita dal telefono al PC con commutazione automatica dello smartphone in controller a bassa latenza (pacchetti UDP da 12 byte su LAN, zero driver kernel, watchdog anti-tasti bloccati da `200ms`).
4. **Distribuzione Multi-Piattaforma Automatizzata:** release pronte all'uso (`.zip` Windows, `.tar.gz` Linux, `.apk` Android) generate automaticamente da GitHub Actions ad ogni tag `v*`.

---

## 2. Vincoli & Principi Non Negoziabili

- **Zero ROM e zero BIOS sul server:** le ROM GBA e l'eventuale BIOS restano **100% locali** sui dispositivi dell'utente (e mai nel repository Git). I test automatici usano esclusivamente una ROM homebrew sintetica generata in memoria.
- **`.sav` (SRAM/Flash/EEPROM) come *Source of Truth*:** file compatti (32–128 KB) portabili al 100% tra ARM64 (Android) e x86_64 (Windows/Linux). Ripristino affidabile tramite `core->loadSave(VFileMemChunk)` + `reset()` prima del boot della cartuccia.
- **Offline-First & Immutabilità:** ogni salvataggio viene prima scritto atomicamente su disco locale (con backup rotativo di 10 copie locali e coda offline persistente `pending_queue.json`); la sincronizzazione avviene in background senza mai bloccare il gameplay. In caso di divergenza offline tra due dispositivi, **non si sovrascrive mai automaticamente**: si presenta la finestra di risoluzione conflitto con entrambi gli screenshot affiancati.
- **Sicurezza & Isolamento Multi-Utente (RLS):** sul backend Supabase il client utilizza esclusivamente la `publishable key` pubblica; l'isolamento dei dati e dei file binari per utente è imposto lato database/storage tramite **Row Level Security (RLS)** (`auth.uid() = user_id`), mentre le chiavi `service_role` non esistono nel client né in Git.
- **Core `mGBA` Pinnato:** tutte le piattaforme (Windows, Linux, Android) compilano la **stessa esatta versione** di `mGBA` (`0.10.5`, licenza MPL-2.0, con dovuta attribuzione in-app) sempre ottimizzata (`-O3` / `/O2`).

---

## 3. Architettura & Stack Tecnologico

```text
┌────────────────────────────────────────┐     ┌────────────────────────────────────────┐
│        Android App (Flutter)           │     │   Windows / Linux Desktop (Flutter)    │
│  ┌──────────────┐  ┌────────────────┐  │     │  ┌──────────────┐  ┌────────────────┐  │
│  │ UI + Touch   │  │ Sync Engine    │  │     │  │ UI + Input   │  │ Sync Engine    │  │
│  │ JoystickView │  │ LocalStore     │  │     │  │ Keyboard/Pad │  │ LocalStore     │  │
│  └──────┬───────┘  └───────┬────────┘  │     │  └──────┬───────┘  └───────┬────────┘  │
│         │   dart:ffi       │           │     │         │   dart:ffi       │           │
│  ┌──────▼──────────────────┴────────┐  │     │  ┌──────▼──────────────────┴────────┐  │
│  │   libmgba + mgba_bridge.c (C)    │  │     │  │   libmgba + mgba_bridge.c (C)    │  │
│  └──────────────────────────────────┘  │     │  └──────────────────────────────────┘  │
└───────────────┬──────────────▲─────────┘     └─────────▲──────────────┬───────────────┘
                │              │   UDP LAN (12 byte)     │              │
                │              └─────────────────────────┘              │
                │  HTTPS (4G / 5G / Wi-Fi — qualsiasi rete)             │
                ▼                                                       ▼
┌───────────────────────────────────────────────────────────────────────────────────────┐
│                  Default: Supabase Cloud Globale (eu-central-1)                       │
│  ┌────────────────────┐  ┌──────────────────────────┐  ┌───────────────────────────┐  │
│  │ Supabase Auth      │  │ Postgres + RLS + RPC     │  │ Storage Privato (`saves`) │  │
│  │ Email/Pass + JWT   │  │ games, branches,         │  │ <uid>/<rom>/<uuid>.sav    │  │
│  │ Auto-Refresh       │  │ save_revisions,          │  │ <uid>/<rom>/<uuid>.png    │  │
│  ├────────────────────┤  │ active_sessions,         │  └───────────────────────────┘  │
│  │ Edge Function      │  │ push_save_revision()     │                                 │
│  │ `qr-auth` (Deno)   │  └──────────────────────────┘                                 │
│  └────────────────────┘                                                               │
├───────────────────────────────────────────────────────────────────────────────────────┤
│            Opzionale: Backend Self-Hosted (Docker Compose — LAN / VPS)                │
│  Go Server (REST + WebSocket `/ws/qr`, `/ws/presence`) + PostgreSQL 16 + LocalBlob    │
└───────────────────────────────────────────────────────────────────────────────────────┘
```

### 3.1 Client Unificato (Windows + Linux + Android)
- **Framework:** **Flutter** (Dart) con target nativi `windows`, `linux` e `android`.
- **Emulazione (`native/mgba_bridge`):**
  - Submodule `mGBA` pinnato al tag **`0.10.5`**, avvolto da `mgba_bridge.h` / `mgba_bridge.c` compilato come libreria condivisa (`libmgba_bridge.so` su Linux/Android NDK, `mgba_bridge.dll` su Windows MSVC) sempre con ottimizzazioni `-O3` / `/O2`.
  - Loop a `59.7275 Hz` pilotato da `Ticker` + `ValueNotifier<ui.Image?>` isolato in `RepaintBoundary` (zero rebuild di Scaffold/controlli), `mgba_bridge_step_frame_fast` per fast-forward/frameskip, controllo modifiche salvataggi in-game via hash nativo C `FNV-1a` (`mgba_bridge_sram_hash`) ogni 2s ed encoding PNG degli screenshot in `Isolate.run`.
  - Tuning emulazione in-game: velocità `1x–3x`, frame-skip `0–2`, filtro `Pixel-Perfect` / `Smooth`, FPS live e slider opacità controlli mobile.
- **Persistenza Locale (Offline-First):** `LocalStore` con file JSON e `.sav` scritti atomicamente (`temp` + `rename`), cronologia rotativa di **10 backup locali** per ramo e coda di upload offline `pending_queue.json`.
- **Dual-Backend Trasparente (`ApiClient` + `PresenceService`):**
  - Rileva automaticamente da `SupabaseConfig.isSupabaseUrl(serverUrl)` se usare le API HTTPS Supabase (con auto-refresh trasparente dei JWT su `401`) oppure le API REST/WebSocket del server Go self-hosted.
- **QR & LAN:**
  - Generazione QR (`qr_flutter`), scanner universale (`mobile_scanner` con torcia, cambio camera, auto-restart su ripresa permessi Android, tab PIN manuale e tab Incolla Codice).
  - Controller LAN via `RawDatagramSocket` (UDP nativo Dart) con filtro automatico interfacce virtuali (`docker0`, `virbr0`, `veth*`, ecc.).

### 3.2 Backend Cloud (Default — Supabase)
- **Progetto:** `gba-linksync` (`eu-central-1`, Francoforte).
- **Auth:** GoTrue Email + Password con JWT access/refresh token e rotazione sicura.
- **Database:** PostgreSQL gestito con migrazioni SQL in `supabase/migrations/` e **Row Level Security** obbligatoria su ogni tabella.
- **Concorrenza Ottimistica Atomica:** funzione PL/pgSQL `public.push_save_revision(...)` (`SECURITY INVOKER`, `search_path = ''`, `SELECT ... FOR UPDATE` sul branch) che restituisce `{conflict: false, revision}` in fast-forward oppure `{conflict: true, remote_head}` in caso di divergenza.
- **QR Auth Edge Function (`supabase/functions/qr-auth`):** Deno Edge Function con `verify_jwt: false` che gestisce `init`, `poll` (one-time consumption) e `approve` (validando il JWT dello smartphone e coniando una sessione indipendente per il PC via `generateLink` + `verifyOtp`).
- **Keepalive CI:** workflow schedulato `.github/workflows/supabase-keepalive.yml` (ogni 3 giorni) su `/auth/v1/health` e `/rest/v1/games` per evitare l'auto-pausa del piano Free.

### 3.3 Backend Self-Hosted (Opzionale — Docker Compose)
- **Server:** Go (`server/` — REST API, Argon2id + JWT, WebSocket `/ws/qr/{id}` e `/ws/presence`, `LocalBlobStore`).
- **Database:** PostgreSQL 16 in container con migrazioni automatiche (`docker-compose.yml`).

---

## 4. Requisiti Funzionali

### 4.1 Gestione ROM Locali & Identificazione (FR-01)
- L'utente importa file `.gba` locali su Windows, Linux o Android (`file_picker`).
- Il client calcola localmente `rom_sha256`, `game_title` (`0xA0..0xAB`) e `game_code` (`0xAC..0xAF` → `AGB-XXXX`).
- Le ROM non lasciano mai il dispositivo; solo metadati e salvataggi `.sav` vengono sincronizzati.

### 4.2 Emulazione GBA Core & UI Adattiva (FR-02)
- Avvio istantaneo offline-first dal salvataggio locale, controllo non bloccante in background di eventuali salvataggi cloud più recenti (con banner *"Carica"*).
- Salvataggio automatico quando il gioco scrive su SRAM/Flash/EEPROM (watcher C `FNV-1a` ogni 2s) + salvataggio manuale e alla pausa/chiusura.
- **Desktop (Windows/Linux):** tastiera (`Frecce`, `Z/X`, `A/S`, `Enter/Backspace`, `Spazio` Fast-Forward) + input remoto UDP dal telefono.
- **Android:** layout verticale con plancia GBA ergonomica + layout orizzontale **full-height** con controlli semi-trasparenti (opacità regolabile) agli angoli.

### 4.3 Autenticazione & QR Code Login Telefono → PC (FR-03)
- Registrazione e login con Email + Password sul **Cloud Globale** di default (con sezione espandibile *"Server"* per configurare un URL self-hosted).
- **Flusso QR Code (Telefono già loggato → PC non loggato):**
  1. Il PC invoca `qr-auth` (`action: "init"`) su Supabase (oppure `POST /api/v1/auth/qr/init` su Go) → riceve `session_id`, `challenge` (TTL **120s**, monouso) e mostra un QR `{"v":1,"t":"qr_auth",...}` con countdown live.
  2. Il PC resta in attesa tramite polling ogni `1.5s` su `qr-auth` (`action: "poll"`) in modalità Cloud, oppure WebSocket `/ws/qr/{session_id}` in modalità self-hosted.
  3. Lo smartphone inquadra il QR con lo Scanner Universale, chiede conferma (*"Autorizzare <Device>?"*) e invoca `approve` con il proprio Bearer JWT.
  4. Il backend emette una sessione indipendente per il PC e la consegna una sola volta, invalidando immediatamente il challenge.

### 4.4 Motore di Sync Offline-First & Branching "Save Time Machine" (FR-04)
- Ogni gioco (`user_id + rom_sha256`) possiede uno o più **Branch** (default `"main"`).
- Ogni salvataggio crea una **Save Revision** immutabile legata a `parent_revision_id` con `.sav`, `sav_sha256`, screenshot PNG `240×160`, `device_id`, `playtime_delta_sec` e `note`.
- **Operazioni Branching:**
  - **Crea Branch:** nuovo ramo nominale a partire da qualsiasi revisione esistente.
  - **Cambia Branch:** salva lo stato corrente, scarica la testa del ramo scelto e ricarica la cartuccia.
  - **Time Machine visiva:** vista split desktop / lista mobile con anteprima screenshot espandibile, ripristino non distruttivo e biforcazione da qualsiasi punto passato.
- **Risoluzione Conflitti (`409` / `conflict: true`):** finestra con screenshot Locale vs Remoto e 3 scelte sicure:
  1. **Usa Cloud**
  2. **Usa Locale** (crea nuova revisione sopra la testa remota conservando lo storico)
  3. **Tieni Entrambi (Nuovo Branch)**

### 4.5 Handoff *"Continua qui"* & Modalità Joystick LAN (FR-05)
- **Presence & Signaling:**
  - Su **Supabase Cloud:** heartbeat/polling leggero su `public.active_sessions` (ogni 3s, heartbeat ogni 15s, `handoff_payload` JSONB one-shot).
  - Su **Go Self-Hosted:** WebSocket `/ws/presence`.
- **Banner *"Continua qui"* su PC:** rileva sessioni attive dello stesso account su un altro dispositivo; al click avvia il listener UDP locale, invia `handoff_request`, attende il push del salvataggio (`handoff_ready`), carica il `.sav` sul PC e commuta lo smartphone in **ControllerView**.
- **Pairing diretto Controller senza account/server:** dentro l'emulatore PC, il pulsante Gamepad mostra un QR `udp_pad` + **IP, Porta UDP e PIN a 6 cifre**.
- **Protocollo Controller UDP (12 byte fissi, Big-Endian):**
  ```text
  Byte 0..1  : magic          (uint16 = 0x4742, "GB")
  Byte 2..5  : session_token  (uint32 — PIN 6 cifre o token handoff)
  Byte 6..9  : seq_num        (uint32 — monotonico; scarta pacchetti fuori ordine)
  Byte 10..11: buttons_mask   (uint16 bitmask: A, B, Sel, Start, R, L, D-Pad, FastForward, QuickSave, Heartbeat)
  ```
- **Failsafe & Ergonomia:** heartbeat ogni `50ms`, watchdog PC dead-man switch da **`200ms`** (azzera i tasti se cade la Wi-Fi), `wakelock` attivo, D-Pad flottante, grandi aree `A`/`B` e feedback aptico.

---

## 5. Schema Database (Supabase PostgreSQL + RLS)

- `auth.users` *(gestito da Supabase Auth)*
- `public.games`: `id (UUID PK)`, `user_id (UUID FK → auth.users)`, `rom_sha256`, `game_code`, `title`, `created_at` — `UNIQUE(user_id, rom_sha256)`, RLS `auth.uid() = user_id`
- `public.branches`: `id (UUID PK)`, `user_id (UUID FK)`, `game_id (UUID FK → games)`, `name`, `head_revision_id (UUID NULL)`, `created_at` — `UNIQUE(game_id, name)`, RLS `auth.uid() = user_id`
- `public.save_revisions`: `id (UUID PK)`, `user_id (UUID FK)`, `branch_id (UUID FK → branches)`, `parent_revision_id (UUID NULL)`, `device_id (TEXT)`, `sav_sha256`, `sav_size_bytes`, `sav_blob_key`, `screenshot_blob_key`, `playtime_delta_sec`, `note`, `created_at` — RLS `auth.uid() = user_id`
- `public.active_sessions`: `(user_id, device_id) PK`, `platform`, `rom_sha256`, `game_title`, `branch_id`, `status`, `handoff_payload (JSONB)`, `updated_at` — RLS `auth.uid() = user_id`
- `public.qr_auth_sessions`: `id (UUID PK)`, `challenge_hash`, `device_name`, `platform`, `status`, `session_payload (JSONB)`, `expires_at`, `created_at` — RLS abilitata con **0 policy** e `REVOKE ALL` da `public/anon/authenticated` (accessibile esclusivamente dalla Edge Function `qr-auth` via `service_role`)
- **Storage bucket privato `saves`:** `max_file_size = 2 MB`, RLS `(storage.foldername(name))[1] = auth.uid()::text`

---

## 6. Struttura del Repository (Monorepo)

```text
/
├── README.md                              # Guida utente completa (installazione, sync cloud, QR, joystick)
├── SRS.md                                 # Questo documento di specifiche (v0.3.0)
├── AGENT.md                               # Linee guida operative per lo sviluppo
├── supabase/
│   ├── migrations/                        # 001 schema+RLS+RPC, 002 indici, 003 qr_auth_sessions lockdown
│   └── functions/qr-auth/index.ts         # Edge Function Deno per QR Login cross-rete
├── docker-compose.yml                     # (Opzionale) PostgreSQL 16 + Go Sync Server self-hosted
├── server/                                # (Opzionale) Backend Go REST + WS + Postgres + BlobStore
├── native/
│   ├── mgba/                              # Submodule Git mGBA pinnato al tag 0.10.5 (MPL-2.0)
│   └── mgba_bridge/                       # Wrapper C (CMakeLists.txt, mgba_bridge.h/.c, smoke_test.c)
├── app/                                   # Client unificato Flutter (Windows, Linux, Android)
├── assets/                                # Logo master 1024x1024
├── scripts/                               # build_android_apk.sh (Docker), install_linux_desktop.sh
└── .github/workflows/
    ├── release.yml                        # CI/CD Release automatica Windows + Linux + Android su tag v*
    └── supabase-keepalive.yml             # Ping schedulato ogni 3 giorni per piano Free Supabase
```

---

## 7. Milestone & Stato Avanzamento

### Milestone v0.1 — Emulatore + QR Auth + Sync con Branching (Completata)
- [x] `native/mgba_bridge` compila su Linux, Windows e Android NDK a `-O3`/`/O2` ed esegue ROM GBA a 60fps con ripristino completo SRAM/Flash/EEPROM.
- [x] Backend Go + Postgres self-hosted funzionante via `docker compose up` con test automatici (`3/3 PASS`).
- [x] Sync offline-first con backup locali, coda offline, Branching, Save Time Machine con screenshot e finestra di risoluzione conflitti `409`.

### Milestone v0.2 — Handoff *"Continua qui"*, Joystick LAN, QR Universale & Release Multi-OS (Completata)
- [x] Protocollo QR Universale (`qr_auth`, `udp_pad`, `srv_cfg`) + fallback PIN a 6 cifre + scanner Android con gestione permessi e torcia.
- [x] Controller LAN UDP da 12 byte con D-Pad flottante, haptics, `wakelock` e watchdog dead-man `200ms`.
- [x] Branding/icona personalizzata (Windows `.ico`, Linux PNG, Android Adaptive Icon) + installer desktop Linux + CI/CD GitHub Actions per Windows, Linux e Android.

### Milestone v0.3 — Sync Cloud Globale con Supabase (Completata)
- [x] Progetto Supabase EU (`ahznymysioodtzfsffmm`) con schema Postgres, RLS multi-utente, bucket privato `saves`, RPC atomica `push_save_revision` e Edge Function `qr-auth`.
- [x] Client Flutter integrato con Cloud Globale di default (auto-refresh JWT, QR polling, Presence su `active_sessions`) e retrocompatibilità con server self-hosted.
- [x] Workflow keepalive automatico su GitHub Actions + test unitari/widget (`10/10 PASS`) + Release `v0.3.0`.
