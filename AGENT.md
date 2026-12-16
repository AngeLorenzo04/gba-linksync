# AGENT.md — Guida Operativa per gli Agenti di Sviluppo

Questo repository ospita **GBA LinkSync** (nome provvisorio): un emulatore GBA open-source *for fun* per **Linux Desktop** e **Android** con sincronizzazione offline-first dei salvataggi `.sav` (con **Branching stile Git**), **QR Code Auth (Telefono → PC)** e **Handoff "Continua qui" + Modalità Joystick LAN (UDP)**.

Prima di scrivere codice, leggi sempre `SRS.md` per i requisiti completi e `VALIDATION_REPORT.md` per il contesto delle decisioni architetturali.

---

## 1. Architettura & Confini dei Moduli

| Cartella | Responsabilità | Stack |
| :--- | :--- | :--- |
| `native/mgba` | Submodule Git del core `mGBA` pinnato a un tag stabile (es. `0.10.x`). **Non modificare direttamente salvo assoluta necessità (licenza MPL 2.0).** | C / CMake |
| `native/mgba_bridge` | Wrapper C sottile e stabile (`mgba_bridge.h/.c`) che espone un'API flat (`init`, `load_rom`, `step_frame`, `set_keys`, `read_sram`, `write_sram`, `capture_rgba`, `destroy`) consumata via `dart:ffi`. | C / CMake |
| `server/` | Backend self-hostable: REST API (Auth, QR Auth, Games, Branches, Revisions, Blob upload/download) + WebSocket Hub (QR stream + Presence/Handoff). | Go + PostgreSQL + File/S3 BlobStore |
| `app/` | Client unificato **Linux Desktop + Android**: UI Flutter, integrazione FFI con `mgba_bridge`, database locale SQLite offline-first, sync engine, QR scanner/generator, Controller UDP. | Flutter (Dart) |

---

## 2. Regole d'Oro (Non Negoziabili)

1. **ZERO ROM commerciali o BIOS nel repository o nei test:**
   - Non aggiungere mai ROM protette da copyright né file `gba_bios.bin` in Git o nei test.
   - Per test automatici e prove manuali usa solo ROM homebrew open-source/pubblico dominio (o una mini ROM di test generata/free) e il BIOS HLE integrato in `mGBA`.
   - Aggiungi `*.gba`, `*.sav`, `*.ss*`, `gba_bios.bin` al `.gitignore`.
2. **Mai sovrascrivere un `.sav` in silenzio:**
   - Ogni push verso il server deve includere `expected_head_revision_id`.
   - Su `409 Conflict`, il client deve conservare intatti entrambi gli stati e delegare la scelta all'utente (o creare un branch automatico).
   - Scritture su filesystem locale sempre **atomiche** (scrivi su `.sav.tmp` → `fsync` → `rename` su `.sav`).
3. **Versione di `mGBA` sempre identica tra Linux e Android:**
   - Entrambi i target compilano dallo stesso submodule `native/mgba` pinnato allo stesso commit.
   - Esponi `mgba_bridge_core_version()` via FFI per logging e futuri controlli di compatibilità save states.
4. **Protocollo Controller UDP sicuro e a prova di blocco:**
   - Usa il formato binario fisso da 12 byte definito in `SRS.md` §4.5 (Big-Endian, `magic=0x4742`, `session_token`, `seq_num`, `buttons_mask`).
   - Scarta pacchetti con `session_token` errato o `seq_num <= last_seq`.
   - Implementa **sempre** il watchdog lato PC: nessun pacchetto valido per `200ms` → azzera tutti i tasti (`buttons_mask = 0`).
5. **Licenza MPL 2.0:**
   - Mantieni pulita la separazione tra `native/mgba` e il resto del codice. Prevedi una schermata *"Licenze Open Source"* nell'app con attribuzione a `mGBA`.

---

## 3. Ordine di Sviluppo Consigliato (Step-by-Step)

Segui questa sequenza per avere sempre qualcosa di eseguibile e testabile ad ogni passo:

### Step 1 — Bootstrap Monorepo & Backend Go + Postgres (`server/`)
- Crea `docker-compose.yml` (Postgres 16 + Go server), `.gitignore`, e migrazioni SQL per lo schema in `SRS.md` §5.
- Implementa Auth (Argon2id + JWT access/refresh), **QR Code Auth** (`POST /auth/qr/init`, `WS /ws/qr/{id}`, `POST /auth/qr/approve`), CRUD Games/Branches e Push/Pull delle `save_revisions` con controllo ottimistico `409 Conflict` + upload/download `.sav` e screenshot.
- **Verifica:** test automatici Go (`go test ./...`) che coprono QR auth (inclusa scadenza/riutilizzo), branching e rilevamento conflitto `409`.

### Step 2 — Core Emulazione C Bridge (`native/mgba_bridge/`)
- Aggiungi `mGBA` come submodule pinnato in `native/mgba` (o script di fetch pinnato).
- Scrivi `mgba_bridge.h` / `mgba_bridge.c` + `CMakeLists.txt` per compilare `libmgba_bridge.so` su **Linux** e **Android NDK (`arm64-v8a`)**.
- Scrivi un mini smoke-test C su Linux che carica una ROM homebrew, esegue 120 frame, legge il framebuffer `240×160` e verifica lettura/scrittura SRAM.
- **Verifica:** build verde su Linux (e check cross-compile Android NDK se installato nell'ambiente).

### Step 3 — Client Flutter v0.1: Emulatore Locale su Linux & Android (`app/`)
- Inizializza il progetto Flutter (`linux`, `android`) e genera/scrivi i binding `dart:ffi` per `libmgba_bridge.so`.
- Implementa loop di emulazione (isolate o ticker sincronizzato a ~60Hz), rendering pixel-perfect `240×160`, audio PCM, input tastiera (Linux) + overlay touch (Android) e import ROM locali con calcolo `rom_sha256` e parsing header GBA.
- **Verifica:** una ROM homebrew è giocabile fluidamente sia su Linux Desktop sia su Android con salvataggio `.sav` persistente in locale.

### Step 4 — Client Flutter v0.1: Offline-First SQLite, QR Auth & Sync con Branching
- Aggiungi SQLite locale + Sync Engine (coda offline, push/pull con `expected_head_revision_id`, cattura screenshot WebP/PNG al salvataggio).
- Implementa schermata **QR Login** (generazione QR su Linux, scansione + conferma su Android).
- Implementa UI **Branching & Time Machine** (crea branch, cambia branch, timeline con screenshot) e **Dialog di Risoluzione Conflitti** (`Locale` vs `Remoto` vs `Nuovo Branch`).
- **Verifica:** test end-to-end tra istanza Linux e dispositivo/emulatore Android contro il backend Docker, includendo uno scenario offline con conflitto risolto senza perdita dati.

### Step 5 — Milestone v0.2: Handoff "Continua qui" & Modalità Joystick LAN
- Aggiungi `WS /ws/presence` sul server Go per tracciare la sessione attiva e inoltrare i messaggi `handoff_request` / `handoff_ready`.
- Implementa il banner **"Continua qui"** su Linux e il flusso automatico di flush → push → pull → avvio su PC → switch Android a `ControllerView`.
- Implementa invio/ricezione UDP da 12 byte, D-Pad flottante, haptics, `wakelock`, watchdog `200ms` e banner diagnostico di rete.
- **Verifica:** test di integrazione UDP (compreso test caduta connessione → azzeramento tasti entro 200ms) e test manuale LAN Android → Linux.

---

## 4. Comandi Standard (da mantenere funzionanti)

- **Avvio backend locale:** `docker compose up -d`
- **Test backend Go:** `cd server && go test ./...`
- **Build bridge C (Linux):** `cmake -S native/mgba_bridge -B native/mgba_bridge/build-linux && cmake --build native/mgba_bridge/build-linux`
- **Run app Linux:** `cd app && flutter run -d linux`
- **Run app Android:** `cd app && flutter run -d android`
- **Test Flutter:** `cd app && flutter test`

---

## 5. Convenzioni di Codice & Qualità

- **Separazione pulita:** la UI Flutter non chiama mai direttamente puntatori `dart:ffi` o socket grezzi; passa sempre attraverso servizi dedicati (`EmulatorService`, `SyncService`, `AuthService`, `ControllerTransport`).
- **Logging chiaro:** logga errori di rete, mismatch `rom_sha256` e timeout UDP in modo leggibile (mai fallimenti silenziosi).
- **Piccoli commit verificabili:** completa e testa uno Step prima di passare al successivo.
