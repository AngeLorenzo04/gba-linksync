# Privacy Policy — GBA LinkSync

**Last Updated / Ultimo aggiornamento:** December 18, 2026  
**Project Website:** https://github.com/AngeLorenzo04/gba-linksync  
**Contact / Contatto:** https://github.com/AngeLorenzo04/gba-linksync/issues

---

## English (Summary & Google API Limited Use Disclosure)

**GBA LinkSync** is a free, open-source emulator with optional cloud save synchronization and optional user-owned Google Drive ROM synchronization.

### 1. Data We Collect (Optional Cloud Save Sync via Supabase)
You can use GBA LinkSync **100% offline** without creating an account. If you choose to create an account on the default community sync backend (hosted on Supabase EU — Frankfurt), we store only:
- **Account email address** (used solely for authentication and account identification).
- **Game metadata** (`rom_sha256` hash, header title, and game code — never the ROM binary itself).
- **Save files (`.sav`) and optional `240×160` gameplay thumbnails** created by you for branch history and conflict resolution.
- **Ephemeral active session status** (`active_sessions`) used for the "Continue Here" handoff between your own devices.

All user tables and storage buckets are strictly isolated per user using PostgreSQL Row Level Security (RLS). We never sell, rent, or share your data with third parties, and the app contains zero ads and zero analytics trackers.

### 2. Google Drive Integration (`drive.appdata` — Limited Use Disclosure)
If you optionally connect your Google account to sync your own ROM files across your personal devices:
- GBA LinkSync requests **only** the restricted `https://www.googleapis.com/auth/drive.appdata` scope.
- This scope grants access **exclusively** to a hidden, application-private folder inside your own Google Drive. GBA LinkSync **cannot view, read, list, or modify any other files or folders** in your Google Drive.
- Your ROM files are compressed locally and uploaded directly from your device to your own Google Drive. **No ROM files are ever uploaded to or stored on GBA LinkSync or Supabase servers.**
- OAuth tokens are stored locally on your device (`gdrive_session.json`) and can be revoked at any time from inside the app (**Disconnect Drive**) or from your [Google Account Permissions](https://myaccount.google.com/permissions).
- GBA LinkSync's use and transfer of information received from Google APIs adheres to the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy), including the Limited Use requirements.

### 3. Data Retention & Account Deletion
You can permanently delete your cloud account and all associated save files, branches, and thumbnails at any time directly inside the app:
- Open **GBA LinkSync → Account icon → "Elimina account e dati" (Delete account & data)**.
- Deletion immediately removes all your cloud database records and Storage files. You may also request deletion or contact the maintainer via [GitHub Issues](https://github.com/AngeLorenzo04/gba-linksync/issues).

---

## Italiano (Informativa sulla Privacy)

**GBA LinkSync** è un progetto open-source gratuito, senza pubblicità e senza tracciamento.

1. **Modalità Offline:** puoi usare l'emulatore senza alcun account; in tal caso nessun dato lascia il tuo dispositivo.
2. **Sync Salvataggi Cloud (Supabase EU — Francoforte):** se crei un account, conserviamo solo la tua email, i metadati dei giochi (hash `SHA-256`, titolo, codice), i tuoi salvataggi `.sav` con le miniature `240×160` e lo stato temporaneo di sessione per la funzione *Continua qui*. Ogni account è isolato tramite Row Level Security (RLS). **Nessuna ROM e nessun BIOS vengono mai salvati sui nostri server.**
3. **Google Drive Personale (opzionale):** se colleghi Google Drive per sincronizzare le tue ROM tra PC e telefono, l'app utilizza esclusivamente lo scope ristretto `drive.appdata` (cartella privata dedicata all'app) e **non può leggere né accedere agli altri file del tuo Google Drive**. Puoi scollegare Drive in qualsiasi momento dall'app o dalle impostazioni del tuo account Google.
4. **Cancellazione Account e Dati:** puoi eliminare permanentemente il tuo account e tutti i salvataggi dal cloud in qualsiasi momento cliccando l'icona **Account → Elimina account e dati** dentro l'app, oppure aprendo una richiesta su [GitHub Issues](https://github.com/AngeLorenzo04/gba-linksync/issues).
