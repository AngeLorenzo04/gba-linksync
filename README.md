# GBA LinkSync

Emulatore **Game Boy Advance (GBA)** open-source (*for fun*) per **Linux Desktop** e **Android** basato su un unico codebase Flutter + core `mGBA 0.10.5` via FFI, con:

1. **Sync Offline-First & Branching (stile Git):** salvataggi `.sav` (SRAM) versionati su rami nominali (*"main"*, *"Prima della Lega"*, *"Nuzlocke"*) con screenshot e risoluzione visuale dei conflitti `409`.
2. **QR Code Login (Telefono → PC):** collega l'app Linux all'account già autenticato su Android inquadrando un QR effimero (120s, monouso).
3. **Handoff *"Continua qui"* + Modalità Joystick LAN:** passa una partita dal telefono al PC con un click e trasforma automaticamente lo smartphone in un controller UDP a bassa latenza (pacchetti da 12 byte, D-Pad flottante, haptics, watchdog anti-tasti bloccati da `200ms`).

> **Nota legale:** nessuna ROM commerciale e nessun BIOS proprietario sono inclusi nel repository o trasmessi al server. Le ROM restano 100% locali e sono abbinate via `SHA-256`. Il core `mGBA 0.10.5` è incluso sotto licenza **MPL-2.0**.

---

## Struttura del Monorepo

- `server/` — Backend self-hostable in **Go** (REST + WebSocket QR/Presence/Handoff) + **PostgreSQL 16** + BlobStore locale.
- `native/mgba` & `native/mgba_bridge/` — Core `mGBA 0.10.5` pinnato + wrapper C (`libmgba_bridge.so`) e smoke test.
- `app/` — Client nativo unificato **Flutter** (Linux Desktop + Android).
- `docker-compose.yml` — Avvio 1-comando del backend di sync + PostgreSQL.

---

## Avvio Rapido

### 1. Avvia il Sync Server (PostgreSQL + Go)
```bash
docker compose up --build -d
curl http://localhost:8080/healthz
```

### 2. Esegui i test del backend Go (via Docker)
```bash
docker run --rm -v "$PWD/server:/src" -w /src golang:1.23-alpine go test -v ./...
```

### 3. Compila e testa il bridge C (`libmgba_bridge.so`)
```bash
./native/mgba_bridge/build-linux/mgba_bridge_smoke_test
```

### 4. Avvia l'app Flutter (Linux Desktop & Android)
Una volta installato Flutter (`sudo snap install flutter --classic` oppure SDK ufficiale + `cmake ninja-build libgtk-3-dev` su Ubuntu):
```bash
cd app
flutter pub get
flutter run -d linux      # App nativa Linux Desktop (compila automaticamente libmgba_bridge.so)
flutter run -d android    # App nativa Android (compila libmgba_bridge.so via Android NDK)
```

Per eseguire `flutter analyze` e `flutter test` senza installare Flutter sull'host:
```bash
docker run --rm -v "$PWD:/work" -w /work/app ghcr.io/cirruslabs/flutter:stable bash -lc "flutter pub get && flutter analyze && flutter test"
```
