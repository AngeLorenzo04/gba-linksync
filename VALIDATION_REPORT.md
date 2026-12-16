# Idea Council — Report di Validazione

**Progetto:** Emulatore GBA Cross-Platform con Cloud Sync dei Salvataggi  
**Data:** 15 Dicembre 2026  
**Lingua:** Italiano  

---

## Contesto & Ipotesi Raccolte (Fase 0)

- **L'idea:** Un emulatore (inizialmente per Game Boy Advance) capace di salvare in un database/cloud lo stato e i salvataggi delle ROM di un utente, permettendo di riprendere su PC una partita iniziata su telefono (e viceversa) senza attrito.
- **Obiettivo primario:** Progetto personale e da portfolio (risolvere un bisogno reale quotidiano e dimostrare solide competenze ingegneristiche; la monetizzazione non è prioritaria).
- **Vantaggio chiave scelto:** Esperienza *plug & play* cross-platform (client mobile + desktop) basata su un core GBA già maturo (es. mGBA), eliminando la complessità di configurazione di soluzioni come RetroArch + Syncthing.
- **Assunzione più rischiosa individuata:** Gestione delle ROM senza violare il copyright (mai hostare ROM sul server), abbinamento affidabile della stessa ROM tra dispositivi diversi, gioco offline su mobile e prevenzione di conflitti/sovrascritture dei salvataggi.

---

## La Tavola Rotonda (Dibattito Multi-Prospettiva)

**Al tavolo:**
- **Steve Jobs** — *Prodotto, Semplicità & Desiderio*
- **Niccolò Machiavelli** — *Strategia, Distribuzione & Realpolitik*
- **Leonardo da Vinci** — *Primi Principi, Ingegneria & Fattibilità*
- **Charlie Munger** — *Inversione, Rischi & Sostenibilità*
- **John Carmack** *(Ospite Speciale)* — *Sistemi di Gioco, Emulazione & Architettura*

---

### Il Dibattito

**Steve Jobs:**  
Partiamo dal momento magico, altrimenti stiamo solo costruendo l'ennesimo wrapper brutto di mGBA. Chiudo *Pokémon Smeraldo* sul treno dal telefono, arrivo a casa, apro il PC e sono esattamente davanti alla palestra dove mi ero fermato. Zero cartelle `.srm`, zero configurazioni WebDAV, zero "scegli quale file è più nuovo". Il problema è che oggi **Delta** ti offre quell'eleganza ma è prigioniero di iOS e sul PC devi fare i salti mortali manuali con Google Drive. **RetroArch** gira ovunque, ma sembra progettato da qualcuno che odia gli esseri umani. Se vuoi un progetto da portfolio che faccia spalancare gli occhi, l'esperienza deve sembrare *magia*.

**John Carmack:**  
Steve, la tua "magia" si schianta contro un muro di cemento armato dopo dieci minuti se confondi i **salvataggi SRAM (`.sav`)** con i **save states (`.ss`)**. Ho visto cosa succede sotto il cofano di mGBA: i file `.sav` sono dump grezzi della memoria della cartuccia (pochi kilobyte: 32KB–128KB), portabili al 100% tra ARM, x86, persino su una cartuccia fisica reale. I save states invece sono uno snapshot completo di RAM, registri CPU e pipeline audio-video. Anche se mGBA è scritto in modo portabile, basta una differenza minore di versione del core tra l'app sul telefono e quella sul PC e il save state crasha o corrompe la partita. Peggio ancora: se carichi un save state vecchio sul PC dopo aver fatto un salvataggio in-game sul telefono, lo stato sovrascrive la SRAM e ti brucia ore di gioco.

**Leonardo da Vinci:**  
John ha toccato il primo principio fondamentale della macchina! Prima di disegnare l'involucro, guardiamo gli ingranaggi minimi. L'utente ha dichiarato la sua paura più grande: **ROM, offline e conflitti**. Risolviamola con eleganza matematica:
1. Le ROM non toccano mai il server — restano locali sul dispositivo. Ogni ROM viene identificata da un **hash SHA-256** (o dal Game Code dell'header GBA + hash, gestendo anche patch o versioni regionali con un'associazione esplicita).
2. Il database non salva "un blob che sovrascrive il precedente": salva una **cronologia immutabile di revisioni** (come un mini-Git per i salvataggi), con timestamp, `device_id`, `parent_revision_id` e checksum.
3. Su mobile lavori **offline-first**: scrivi prima su SQLite/filesystem locale, poi una coda di sync sincronizza quando torna la rete. Se hai giocato offline su entrambi i dispositivi, non sovrascrivi mai alla cieca: rilevi il *fork* e chiedi quale ramo tenere, conservando l'altro nello storico.

**Charlie Munger:**  
Fermi tutti. Facciamo l'esercizio che nessuno fa quando è innamorato della propria idea: **invertiamo**. Come fallirà questo progetto entro 60 giorni?  
Non fallirà per colpa degli avvocati di Nintendo — a patto che tu non faccia mai l'idiozia di caricare ROM o file BIOS proprietari sul server, perché i precedenti legali (*Sega v. Accolade*, *Sony v. Connectix*, fino al caso *Yuzu*) dicono chiaramente che l'emulazione senza elusione DRM e i salvataggi personali sono leciti, mentre hostare ROM è suicidio puro.  
No, questo progetto fallirà per **due trappole banali**:  
Primo, hai scelto di fare un'app nativa mobile + app desktop da solo. Scrivere controlli touch decenti, gestione permessi file Android/iOS, distribuzione su iPhone (che senza account Apple Developer da 99$/anno scade ogni 7 giorni via sideloading), binding C/C++ di mGBA su due piattaforme *e* il motore di sync... è il lavoro di un team di tre persone. Al giorno 30 sarai ancora a litigare con il build CMake di Android NDK e abbandonerai tutto.  
Secondo, se salvi i blob dei salvataggi direttamente dentro un DB relazionale (tipo colonne `BYTEA` su Postgres) senza pensare a versioning e pulizia, appena aggiungi i save states (diversi megabyte l'uno) ti ritrovi un database gonfio e lento invece di un object storage (S3/R2) affiancato da metadati nel DB.

**Niccolò Machiavelli:**  
Charlie ha ragione sul rischio di sfinimento, ma io guardo la **posizione strategica** di chi costruisce questo progetto per il proprio **portfolio** — e questo cambia tutte le regole del gioco.  
Non devi battere **Afterplay.io** sul marketing (loro hanno già web + iOS + Android con abbonamento freemium) né sostituire **RomM** per chi ha un NAS a casa. Se ti metti a fare l'ennesimo "emulatore generico", un recruiter o un tech lead ti guarderà per cinque secondi e penserà: *"Carino, ha impacchettato una libreria open-source"*.  
Vuoi un vantaggio sleale per il portfolio? **Sposta il centro di gravità sul motore di sincronizzazione distribuito e sulla UX dei conflitti.** Presentalo come *"Un emulatore GBA cross-device offline-first con sync versionato e risoluzione conflitti (tipo Git per i salvataggi)"*. Quello fa gola sia ai giocatori stanchi di perdere 20 ore di *Fire Emblem* su Syncthing, sia a chi assume ingegneri software!  
E quanto alla distribuzione mobile: non combattere guerre che non puoi vincere. Se punti a iOS App Store, affronti review e vincoli Apple; se parti da **Desktop (Linux/Windows/macOS) + Android** (o PWA/WebAssembly sul telefono come primo client mobile), consegni qualcosa di usabile subito invece di restare ostaggio di Xcode.

**Leonardo da Vinci:**  
Machiavelli ha visto un taglio brillante sull'architettura. Se il cuore del valore è il **protocollo di sync + client leggero**, puoi persino usare **un solo codebase** (es. **Flutter** con FFI verso `libmgba`, oppure **Tauri/Web** con `mGBA-wasm`) per desktop e mobile, pinnando la **medesima esatta versione del core** su entrambi i dispositivi. Così dimezzi la fatica di sviluppo e garantisci la compatibilità binaria.

---

### Scontro Finale (Cross-Examination)

**Steve Jobs:**  
Aspetta, John. Se togliamo i save states dal sync e sincronizziamo solo i `.sav` in-game, rompiamo la promessa! Sul telefono la gente gioca 4 minuti in metro: chiude l'app di colpo mentre è a metà di una battaglia, non cerca il punto di salvataggio dentro il gioco. Se quando apre il PC ha perso quei 4 minuti, l'esperienza non è magica — è vecchia di vent'anni.

**John Carmack:**  
Steve, la magia che ti corrompe un salvataggio da 40 ore non è magia, è un tradimento. I `.sav` sono la **source of truth** indistruttibile: funzionano sempre, pesano 64KB, non si rompono mai al cambio di versione del core e puoi persino esportarli verso mGBA o un altro emulatore. I save states li puoi sincronizzare come **livello opzionale "Quick Resume"**, *solo* se il client verifica che `core_version` e `rom_sha256` combaciano al 100% — e con una regola ferrea: al caricamento di un save state vecchio non si sovrascrive mai silenziosamente un `.sav` più recente senza avviso.

**Steve Jobs:**  
D'accordo. Accetto il compromesso a una condizione: l'utente non deve mai vedere la parola "SRAM", "SHA-256" o "revision hash". Vede solo *"Riprendi da dove hai lasciato"* (Quick Resume se compatibile) e una timeline pulita stile Time Machine se c'è un conflitto offline — con lo screenshot del momento del salvataggio per scegliere a colpo d'occhio.

**Charlie Munger:**  
Ecco, questo ha finalmente senso ingegneristico *e* umano. Uno screenshot da 20KB allegato allo snapshot risolve il conflitto offline meglio di mille righe di log, e la separazione tra `.sav` (verità persistente) e save state (cache di ripresa rapida vincolata alla versione del core) elimina il 90% dei bug catastrofici.

---

## Sintesi del Moderatore & Verdetto (Fase 3)

### 1. Verdetto del Consiglio: **PIVOT (Mirato sull'Architettura)**

L'idea è **solida e ad altissimo valore di portfolio**, ma va ri-focalizzata prima di scrivere la prima riga di codice: invece di costruire "un emulatore nativo su troppe piattaforme con salvataggi in DB", **posizionalo come un client GBA offline-first con motore di sincronizzazione versionato** (SRAM `.sav` come *source of truth* + save states opzionali vincolati alla versione del core + risoluzione visuale dei conflitti). Tieni le ROM 100% locali identificate solo tramite hash, usa un DB relazionale per i metadati/cronologia e Object Storage per i binari, e riduci la superficie iniziale a **un solo codebase condiviso** (es. Desktop + Android, oppure Web/PWA + Desktop con `mGBA-wasm`) per arrivare a una versione giocabile in settimane, non mesi.

---

### 2. Competitor Reali Individuati

| Competitor | Cosa fa | Modello di prezzo | Punto debole da sfruttare |
| :--- | :--- | :--- | :--- |
| **Delta** | Emulatore iOS lucidissimo con Delta Sync via Google Drive / Dropbox. | Gratuito (open-source / Patreon) | **Solo iOS:** nessun client PC nativo, per continuare su computer servono passaggi manuali di import/export `.sav`. |
| **Afterplay.io** | Emulatore multi-console via browser e app mobile con cloud sync automatico. | Freemium (abbonamento per slot illimitati, save states sync, funzioni avanzate) | **Chiuso e a pagamento** per le feature migliori; dipendenza dalla loro piattaforma cloud proprietaria. |
| **RetroArch** (+ Syncthing / WebDAV) | Emulatore universale su ogni OS con sync via WebDAV o cartelle esterne. | 100% Gratuito / Open-source | **UX ostile e fragile sui conflitti:** setup lungo, alto rischio di sovrascrittura accidentale tra dispositivi offline e disallineamento versioni dei core. |
| **RomM** | Server self-hosted stile "Netflix" per la propria libreria ROM con sync salvataggi. | 100% Gratuito / Self-hosted | **Richiede un server/NAS personale** e configurazione Docker + client terzi; non è un'app plug & play per chi vuole solo giocare. |

---

### 3. L'MVP Minimo (Scope Ridotto)

**L'unica funzionalità core da costruire per la v0.1:**
> **Giocare a una ROM GBA locale su 2 dispositivi (PC + Telefono) con sincronizzazione automatica, offline-first e versionata del salvataggio `.sav` (SRAM), identificata via hash della ROM, con gestione sicura dei conflitti e timeline di ripristino (con screenshot).**

**Almeno 4 cose da tagliare subito nella v0.1:**
1. **Multi-console (GB/GBC/SNES/NDS):** Resta rigorosamente solo su **GBA** finché il sync engine non è a prova di proiettile.
2. **Upload/hosting delle ROM sul server:** Zero ROM e zero BIOS proprietari sul backend (elimina rischi legali/copyright Nintendo e costi di banda/storage).
3. **Sync dei Save States nella prima iterazione:** Rimandalo alla v0.2 (dopo aver stabilizzato i `.sav`), vincolandolo a `core_version` esatta.
4. **Feature accessorie dell'emulatore:** Taglia subito cheat codes, netplay/link cable multiplayer, skin personalizzabili, shader avanzati, scraping automatico di box-art complesse e supporto iOS App Store (parti da **PC + Android** o **Web/PWA responsive**).

---

### 4. Esperimento a 48 Ore (Zero Codice)

Anche per un progetto personale/portfolio, vale la pena validare in 48 ore **sia il dolore reale di altri giocatori** (per capire se c'è una mini-community pronta a provarlo e darti stelle su GitHub/feedback) **sia i casi limite del tuo flusso personale**:

1. **Test su te stesso + mappa dei conflitti (Giorno 1 — 2 ore):**  
   Prova a giocare per 24 ore a un gioco GBA (es. *Pokémon* o *Metroid Fusion*) passando 3 volte tra telefono e PC usando la configurazione attuale (es. mGBA + Google Drive o RetroArch). Annota ogni singolo attrito esatto: quanti tap servono, cosa succede in modalità aereo, dove rischi di perdere dati, se i nomi dei file delle ROM differiscono tra telefono e PC.
2. **Validazione leggera con 5–10 utenti reali stile *Mom Test* (Giorno 2):**  
   Scrivi un post breve o contatta 5–10 appassionati in community dedicate (es. `r/emulation`, `r/EmulationOnAndroid`, `r/SBCGaming` o un server Discord di retrogaming) chiedendo *solo del passato*, senza vendere la tua app:
   - *"Come sincronizzi oggi i salvataggi GBA tra telefono e PC?"*
   - *"Qual è l'ultima volta che hai perso un salvataggio o avuto un conflitto, e cos'è successo?"*
   - *"Se esistesse un tool open-source leggero che gestisce solo GBA con cronologia salvataggi e zero setup, lo proveresti?"*

**Metrica chiara di successo / aggiustamento:**
- **Successo:** Almeno **3 persone su 10** raccontano di aver perso un salvataggio o rinunciato al cross-play per colpa della scomodità di RetroArch/Syncthing *e* ti confermano quali dispositivi usano davvero (es. Android + Windows vs iOS + Mac, dato cruciale per scegliere lo stack).
- **Segnale di aggiustamento:** Se la maggioranza usa già iOS o preferisce non installare un altro emulatore ma vorrebbe solo un **daemon/app di sync "intelligente" sopra mGBA/Delta/RetroArch**, avrai scoperto un pivot ancora più furbo prima di aver sprecato settimane sui controlli touch!

---

# Giro 2: Valutazione Feature — "Telefono come Controller per il PC"

**Proposta aggiuntiva:** Un utente che ha l'app installata sia su telefono che su PC può trasformare lo smartphone nel controller del PC mentre gioca sul monitor grande.  
**Nuovo Ospite Speciale al tavolo:** **Gunpei Yokoi** — *Creatore del Game Boy e del D-Pad, Design Tattile & "Pensiero Laterale con Tecnologia Matura"*

---

## Il Dibattito (Giro 2)

**Niccolò Machiavelli — *Strategia & Effetto Portfolio***  
Fermate le macchine: questa singola idea trasforma un ottimo progetto tecnico in una **demo impossibile da dimenticare**. Immagina una GIF di 15 secondi in cima al README su GitHub o su LinkedIn: stai giocando a *Pokémon* sul telefono, clicchi *"Continua su PC"*, il salvataggio si sincronizza in un secondo, il gioco si apre sul monitor del computer e **lo schermo del telefono si trasforma automaticamente nel gamepad del GBA**. A differenza di app generiche come **Monect** o **DroidJoy**, qui il valore non è "sostituire un pad Xbox", ma la **continuità magica dentro lo stesso ecosistema**. Per il tuo portfolio è una mossa da maestro.

**Leonardo da Vinci — *Primi Principi & Ingegneria***  
Ed è tecnicamente molto più pulito di quanto sembri! Strumenti esterni come *DroidJoy* o *Monect* sono costretti a installare driver di sistema pesanti su Windows (come **ViGEmBus**) solo perché devono fingere di essere un controller Xbox per programmi di terze parti. **Tu invece possiedi sia il client PC sia l'app mobile.**  
Non ti serve nessun driver kernel! Tutti i 10 tasti del GBA (`A, B, L, R, Start, Select, Su, Giù, Sinistra, Destra`) stanno in una **bitmask di 16 bit — letteralmente 2 byte**.  
Aggiungi un numero di sequenza (4 byte) per scartare pacchetti arrivati fuori ordine, invii il pacchetto via **UDP su rete locale (LAN)** (o WebRTC DataChannel) con pairing istantaneo tramite **QR code / mDNS**, e lo inietti direttamente nel loop di input del core mGBA. Su Wi-Fi 5GHz ottieni **3–8ms di latenza** — meno di mezzo frame GBA (16,7ms a ~60fps) — e funziona identicamente su Windows, macOS e Linux senza installare nulla!

**Gunpei Yokoi — *Design Tattile & Ergonomia (Ospite Speciale)***  
Leonardo, la tua ingegneria di rete è squisita, ma state dimenticando le **mani umane**. Ho inventato la croce direzionale (D-Pad) negli anni '80 per un unico motivo: permettere al pollice di sentire direzione e centro **senza guardare giù**. Quando giochi sul telefono, i tuoi occhi guardano comunque lo schermo del telefono, quindi la visione periferica corregge la posizione delle dita.  
Ma se guardi il monitor del PC mentre tieni in mano una lastra di vetro liscia, dopo trenta secondi i pollici scivolano fuori dai tasti. Su un platform frenetico come *Metroid Fusion* o *Mega Man Zero* sarà frustrante.  
Però — applicando il *pensiero laterale* — questa feature ha **due superpoteri reali** se la disegni con intelligenza:
1. Per i titoli **RPG e strategici a turni** — che sono metà del catalogo più amato del GBA (*Pokémon, Fire Emblem, Golden Sun, Advance Wars*) — l'assenza di tasti fisici non rovina l'esperienza ed è comodissimo giocare dal divano.
2. Lo schermo del telefono non deve replicare solo 10 tasti: può diventare una **plancia di controllo tattile con zone enormi** (D-Pad fluttuante ovunque tocchi a sinistra, feedback aptico distinto su pressione/rilascio/bordi) + **tasti rapidi da "secondo schermo"** come *Fast-Forward (2x/4x)*, *Quick Save/Load* e *Screenshot*.

**Steve Jobs — *Prodotto & Semplicità***  
Gunpei ha centrato il punto sul layout: niente simulazione kitsch di un Game Boy di plastica in miniatura con pulsantini microscopici. Quando il telefono entra in modalità Controller, l'intero schermo diventa un'interfaccia minimalista ad alto contrasto pensata per essere usata **alla cieca** — metà sinistra D-Pad dinamico che si centra dove appoggi il pollice, metà destra due grandi aree A/B con micro-vibrazione aptica, più una barra sottile in alto per Fast-Forward e Save.  
E sul pairing: **mai chiedere un indirizzo IP all'utente**. O si trovano da soli in LAN via mDNS perché sei loggato con lo stesso account, oppure inquadri un QR code sul PC e sei connesso in mezzo secondo.

**Charlie Munger — *Inversione & Rischio Scope Creep***  
Tutto molto affascinante, ma torno a fare il guastafeste. **Come può questa feature far deragliare il progetto?**
1. **Trappola di sequenza:** se provi a costruirla nella **v0.1** insieme al core emulatore e al motore di sync offline-first, raddoppi la complessità prima ancora di avere un salvataggio sincronizzato funzionante. Risultato: niente di finito.
2. **Realtà sporca delle reti:** Windows Defender / firewall che bloccano la porta UDP in ingresso al primo avvio, reti Wi-Fi 2.4GHz con jitter, o reti universitarie/ufficio con *AP Isolation* che impediscono ai dispositivi di parlarsi in LAN (in quel caso serve almeno un messaggio diagnostico chiaro, non un silenzio rotto).
3. **Piccoli dettagli che fanno la differenza:** blocco schermo del telefono (serve `wakelock` attivo), consumo batteria e gestione disconnessione improvvisa (se il telefono si scollega mentre tieni premuto "Destra", il PC deve azzerare subito la bitmask entro 150ms di timeout per non far correre il personaggio nel vuoto all'infinito!).

---

### Scontro Finale (Giro 2)

- **Gunpei Yokoi:** *"Resto scettico sul fatto che un giocatore vero preferisca un vetro liscio alla tastiera del PC o a un pad Bluetooth da 20 euro per lunghe sessioni."*
- **Niccolò Machiavelli:** *"Non deve sostituire un pad da 20 euro per 5 ore di gioco, Gunpei! Serve quando sei sul portatile in treno o sul divano senza controller nello zaino — e soprattutto serve come **momento 'wow' di continuità** che rende questo progetto unico rispetto a mGBA e RetroArch."*
- **Leonardo da Vinci:** *"E visto che il protocollo pesa letteralmente un pacchetto UDP da pochi byte senza driver di sistema, il costo ingegneristico è sorprendentemente basso — **a patto** di isolarlo come modulo pulito nella **v0.2**, dopo che il sync dei salvataggi è solido."*
- **Charlie Munger:** *"Accordo trovato: **SÌ alla feature**, ma **NO nella v0.1**. Mettila in roadmap come **Milestone v0.2 ('Continuity & Controller Mode')** e includi fin da subito un watchdog di reset input (dead-man switch) in caso di caduta del Wi-Fi."*

---

## Sintesi Aggiornata (Giro 2)

### Verdetto sulla Feature: **GO — ma come Milestone v0.2 (non v0.1)**
È un **moltiplicatore enorme per UX e portfolio** ("Continua su PC" → sync immediato → telefono che diventa controller) ed è tecnicamente molto snella perché, controllando entrambi i client, **eviti driver kernel come ViGEmBus** e inietti una semplice bitmask UDP (2 byte + sequence number) direttamente nell'input loop di mGBA su qualsiasi OS.

### Requisiti Chiave Emersi per farla Bene (v0.2)
1. **Protocollo leggero:** UDP su LAN (5GHz ideale, 3–8ms) con `packet = [seq_u32, buttons_u16, flags_u8]` + fallback opzionale su WebRTC DataChannel se si usa una PWA.
2. **Pairing a zero attrito:** Discovery automatico in LAN (mDNS) tra dispositivi dello stesso account + fallback **QR Code** (mai digitare indirizzi IP a mano).
3. **Ergonomia "alla cieca" (lezione di Yokoi):** D-Pad flottante che si ancora dove appoggi il pollice sinistro, aree A/B generose, **feedback aptico differenziato**, `wakelock` attivo, più tasti utility da secondo schermo (*Fast-Forward*, *Quick Save*).
4. **Sicurezza di rete & Failsafe (lezione di Munger):** Watchdog di timeout (es. 150–200ms senza heartbeat → rilascia tutti i tasti per evitare input bloccati) e avviso chiaro se il firewall o la rete bloccano il traffico locale.

### Roadmap Consigliata (Aggiornata)
- **v0.1 (Core MVP):** Emulatore GBA (core mGBA pinnato) + Libreria ROM locali (identificate via SHA-256) + Motore di sync `.sav` offline-first versionato con risoluzione visuale dei conflitti (screenshot).
- **v0.2 (Continuity Mode):** Handoff "Continua su PC" + Telefono come Controller LAN a bassa latenza (UDP + QR/mDNS + Haptics) + Quick Resume opzionale via save state (solo a parità esatta di `core_version`).

---

# Decisioni Consolidate & Roadmap Scelta dall'Utente

Al termine del brainstorming, lo scope del progetto viene fissato in modo pulito e disciplinato intorno a **3 pilastri distintivi**:

1. **Motore di Sync Versionato con Branching (Save Time Machine):**
   - Salvataggi `.sav` (SRAM) come *source of truth* offline-first, abbinati alle ROM locali via hash SHA-256 (zero ROM o BIOS sul server).
   - Cronologia immutabile con screenshot di anteprima per la risoluzione visuale dei conflitti offline.
   - **Branching dei salvataggi (stile Git):** possibilità di creare rami nominali per lo stesso gioco (es. *"Run principale"*, *"Prima della Lega"*, *"Run Nuzlocke"*) e passare da un ramo all'altro senza mai sovrascrivere i progressi.
2. **Login & Pairing Istantaneo tramite QR Code (Telefono → PC):**
   - Stile WhatsApp Web / Discord: il PC mostra un QR Code effimero (token monouso a breve scadenza); l'utente lo inquadra dall'app sul telefono già autenticata per collegare immediatamente il proprio account sul PC (senza digitare email/password).
   - Lo stesso canale/handshake può abilitare anche il pairing diretto in LAN per la modalità controller.
3. **Handoff "Continua qui" da PC + Switch Automatico a Modalità Joystick:**
   - Se l'utente sta giocando sul telefono e apre l'app su PC (stesso account), il PC propone *"Continua qui"*.
   - Con un solo click: il telefono esegue un flush + sync del salvataggio, mette in pausa l'emulazione locale, il PC riprende la partita dallo stato sincronizzato e lo schermo del telefono si commuta automaticamente in **modalità Joystick/Controller LAN** (UDP a bassa latenza, D-Pad flottante, feedback aptico, watchdog anti-stuck).

## Roadmap Definitiva

- **Milestone v0.1 — Core Emulatore, Auth QR & Sync con Branching:**
  - Client condiviso PC + Mobile basato su core `mGBA` pinnato alla stessa versione.
  - Libreria ROM locali (identificate via SHA-256 + header GBA).
  - Autenticazione utente + **collegamento rapido Telefono → PC via QR Code**.
  - Motore di sync offline-first dei `.sav` (metadati/albero revisioni su DB relazionale + binari/screenshot su Object Storage) con **Branching** e risoluzione visuale dei conflitti.
- **Milestone v0.2 — Handoff "Continua qui" & Modalità Joystick:**
  - Presence/sessione attiva sull'account (es. WebSocket) per mostrare il banner *"Continua qui"* sul PC.
  - Handoff automatizzato (flush salvataggio → sync → avvio su PC → passaggio automatico del telefono in modalità Joystick).
  - Protocollo Controller LAN via UDP (bitmask 16-bit + `seq_num` + watchdog 150–200ms) con layout "alla cieca" (D-Pad flottante + haptics + wakelock).
  - *Quick Resume* opzionale tramite save state vincolato a corrispondenza esatta di `core_version` e `rom_sha256`.

---

# Giro 3: Produzione, Google Play, Monetizzazione & Pubblicizzazione

**Nuovo obiettivo esplorato:** Portare il progetto in produzione, pubblicarlo su **Google Play Store**, promuoverlo a budget ridotto e generare un'entrata sostenibile senza correre rischi legali o bruciare soldi di server.  
**Nuovo Ospite Speciale al tavolo:** **David Ogilvy** — *Marketing, Posizionamento & Distribuzione B2C*

---

## Il Dibattito (Giro 3)

**Charlie Munger — *Unit Economics, Licenze & Rischi Legali***  
Se passi da "progetto portfolio" a "prodotto in vendita su Google Play", devi prima mettere in sicurezza le fondamenta — altrimenti ti bannano l'account nella prima settimana:
1. **Licenza `mGBA` (MPL 2.0):** Ottima notizia: la Mozilla Public License 2.0 **permette l'uso commerciale sul Play Store** e ti lascia tenere proprietario il resto della tua app, purché tu includa le attribuzioni (schermata *Licenze Open Source*), controlli eventuali sotto-dipendenze (es. librerie LGPL) e renda pubbliche eventuali modifiche fatte ai file sorgenti coperti da MPL 2.0.
2. **Policy Google Play (dove cadono quasi tutti):**
   - **Mai** includere ROM o file BIOS nell'app o link per scaricarli.
   - **Mai usare screenshot di giochi Nintendo commerciali** (*Pokémon, Mario, Zelda*) nella scheda del Play Store: i bot di Google e i DMCA di Nintendo ti sospendono la scheda subito. Usa **solo giochi homebrew open-source / pubblico dominio** e schermate della tua UI.
   - **Brand pulito:** evita marchi registrati come "Nintendo" o "Game Boy" nel nome dell'app.
   - **Regola dei 12 tester:** se il tuo account Google Play Developer è personale (creato dopo novembre 2023), prima di andare in produzione devi completare un **test chiuso con almeno 12 tester attivi per 14 giorni consecutivi** (reclutane 18–20 per avere margine). Costo account: 25 USD una tantum + verifica identità.
3. **Trappola economica:** non vendere mai *cloud sync illimitato a vita* con un pagamento una tantum! Le vendite una tantum devono sbloccare **funzioni locali** (costo server zero); lo spazio cloud ricorrente deve avere limiti chiari o un micro-abbonamento. E ricorda gli aspetti fiscali: vendere in modo continuativo su uno store richiede di verificare col commercialista l'inquadramento corretto (in Italia, tipicamente Partita IVA / regime forfettario prima di attivare gli incassi).

**Leonardo da Vinci — *Infrastruttura Ultra-Snella (Costi Vicini a Zero)***  
La matematica dei costi gioca tutta a tuo favore! Un salvataggio `.sav` del GBA pesa **32–128KB** e uno screenshot WebP ~20KB. Anche con **2.000 utenti attivi**, parliamo di pochi gigabyte di storage e traffico minuscolo.  
Se separi i metadati (DB relazionale leggero su Supabase/Neon/Turso o piccolo VPS da ~5€/mese) dai binari su **Cloudflare R2** (che ha egress gratuito a 0€), il tuo costo di produzione per iniziare resta tra **0€ e 15€/mese**. E per l'utente gratuito puoi persino aggiungere in futuro il *BYO Cloud* (sincronizzazione sul suo Google Drive personale) così il tuo costo server su quell'utente è letteralmente zero!

**Steve Jobs — *Esperienza & Monetizzazione Rispettosa***  
Una regola non negoziabile se vuoi recensioni a 4.8 stelle su Google Play: **niente banner pubblicitari invasivi mentre giochi** e niente pop-up a tutto schermo ogni 3 minuti. I giocatori retro odiano gli ad-ware e ti distruggono le recensioni in 24 ore.  
Piuttosto, segui lo stile che ha reso amati *Pizza Boy A Pro* e *My Boy!* su Android: un'app gratuita onesta, pulita e usabile davvero, con un upgrade trasparente che vale ogni centesimo.

**David Ogilvy — *Marketing a Budget Zero & Posizionamento (Ospite Speciale)***  
Non sprecare un solo euro in Facebook Ads o Google Ads: con un'app da 4–5€, il costo per acquisire un cliente pagante supererà il tuo margine. Hai già un'arma di marketing molto più forte dei soldi: **una dimostrazione visiva che si spiega da sola in 10 secondi**.  
Il piano di lancio che funziona davvero nel 2026:
1. **Il Video "Money Shot" da 15 secondi (TikTok, YouTube Shorts, Reels, Reddit):**  
   *Hook nei primi 2 secondi:* `"Smetti di perdere i salvataggi GBA tra Telefono e PC"`. Mostri la sequenza completa (usando un gioco **homebrew GBA** esteticamente curato!): giochi sul telefono → inquadri il QR sul PC → premi **"Continua qui"** → la partita passa sul monitor grande e il telefono diventa il joystick!
2. **I 12–20 tester obbligatori trasformali nei tuoi primi evangelisti:** reclutali su `r/EmulationOnAndroid`, `r/SBCGaming` e Discord di retrogaming offrendo l'accesso **Pro gratis a vita** in cambio di 14 giorni di beta testing e feedback sincero.
3. **Micro-creator di Retrogaming (YouTube 5k–50k iscritti):** i grandi canali sono inaccessibili, ma 15 micro-YouTuber di handheld/Android gaming cercano ogni settimana app nuove e curiose da recensire. Manda loro una breve email con la GIF da 10 secondi e un codice promo gratuito: bastano 2 video ben riusciti per portare migliaia di installazioni organiche.
4. **ASO (App Store Optimization) impeccabile:** 5 screenshot puliti sul Play Store che raccontano i 3 pilastri (*Sync PC↔Mobile*, *Branching Time Machine*, *Telefono-Controller via QR*) con titoli leggibili a colpo d'occhio.

**Niccolò Machiavelli — *Modello di Pricing & Vantaggio Competitivo***  
Ecco la struttura di monetizzazione che allinea i tuoi interessi con quelli dell'utente — sfruttando anche la **fee ridotta al 15% di Google Play** sul primo milione di dollari annui:
- **Piano Free (0€ — Motore di crescita):** Emulatore GBA completo senza pubblicità durante il gioco + Login QR + Cloud Sync gratuito fino a **3 giochi / ultime 5 revisioni** + Modalità Joystick base.
- **Pacchetto "Pro" Una Tantum (4,99€ — incasso netto ~4,25€ prima delle tasse):** Sblocca funzioni **a costo server zero**: Handoff *"Continua qui"* + Modalità Joystick Pro (layout custom, haptics avanzati, Fast-Forward sul secondo schermo) + Branching locale illimitato + temi/skin.
- **Add-on "Cloud Time Machine+" (opzionale, 1,99€/mese o 14,99€/anno):** Solo per chi vuole giochi illimitati in cloud, cronologia/branching cloud illimitata e Quick Resume con save states. Così chi vuole solo pagare una volta è felice, e i power user che usano più spazio server ripagano l'infrastruttura e creano ricavi ricorrenti!

---

### Scontro Finale (Giro 3)

- **David Ogilvy:** *"Se metti sia il Pro una tantum (4,99€) sia l'abbonamento Cloud (1,99€/mese) dal giorno 1, confondi l'utente e abbassi le conversioni!"*
- **Charlie Munger:** *"Ma se metti solo il 4,99€ una tantum con cloud illimitato, se l'app ha successo perdi soldi ogni mese sui server!"*
- **Niccolò Machiavelli:** *"Soluzione semplice per il lancio: **parti con UNA sola offerta chiara — Freemium + Pro a 4,99€ una tantum**, includendo nel Pro un tetto generoso ma sicuro di storage cloud (es. **50MB di salvataggi `.sav`**, che bastano per centinaia di giochi GBA e ti costano frazioni di centesimo all'anno!). Introduci l'abbonamento Cloud+ solo in seguito, se e quando aggiungerai save states pesanti o multi-console."*
- **Steve Jobs:** *"Perfetto. Una sola scelta chiara, zero ansia da abbonamento per l'utente, margini protetti per te."*

---

## Piano Pratico "Da Zero a Google Play" (Sintesi Giro 3)

| Fase | Azione Concreta | Costo Stimato |
| :--- | :--- | :--- |
| **1. Compliance & Licenze** | Rispetta MPL 2.0 di `mGBA` (schermata licenze + repo modifiche core), zero ROM/BIOS, screenshot Play Store solo con **giochi homebrew**, brand senza marchi Nintendo. | 0 € |
| **2. Infrastruttura Produzione** | Backend snello + DB relazionale (es. VPS Hetzner / Supabase / Neon) + **Cloudflare R2** per file `.sav` e screenshot WebP (egress gratuito). Tetto storage sicuro per utente (es. 50MB). | 0–15 €/mese |
| **3. Account & Closed Test** | Registra account Google Play Developer (verifica identità) + recluta **18–20 beta tester** su `r/EmulationOnAndroid` e Discord (in cambio del Pro gratis a vita) per superare i **14 giorni / 12 tester attivi**. | 25 USD una tantum |
| **4. Monetizzazione v1.0** | **Free** (emulatore pulito, 3 giochi in sync, joystick base, zero ads in-game) + **Pro 4,99€ una tantum** (Handoff "Continua qui", Joystick Pro, Branching, sync fino a 50MB — fee Google Play al **15%**). *Nota: verifica la posizione fiscale/P.IVA con un commercialista prima di incassare.* | 15% fee su vendite |
| **5. Promozione a Budget Zero** | Video demo da 15s (QR → "Continua qui" → Telefono Joystick su homebrew GBA) su Reddit, TikTok, Shorts + invio a 15 micro-YouTuber di retrogaming + rilascio del sync server self-hostable su GitHub. | 0 € |
