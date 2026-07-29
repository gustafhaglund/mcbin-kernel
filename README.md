# Systemarkitektur: Automatiserad Kärnkompilering (Linux 6.1 ARM64)

## Systembeskrivning
Detta repository utgör tillverkningsmotorn för en asynkron, decentraliserad och kryptografiskt säkrad pipeline. Systemet korskompilerar Linux-kärnan (6.1.x) för ARM64 och distribuerar resultatet via GitHub Releases. Macchiatobin agerar autonom klient, verifierar integriteten och installerar uppdateringen lokalt.

## Arkitektur och Informationsflöde (Direkt Pull-Modell)

1. **Tillverkning & Validering (GitHub Actions):** Tidsstyrd cron-trigger. Systemet hämtar officiell källkod, verifierar signaturer mot `kernel.org`:s Git-nyckelring, och korskompilerar deterministiskt via `ccache`. Farliga paket (som `libc-dev` och debug) elimineras.
2. **Kryptografisk Låsning (GHA):** Resterande binärer (Image, Headers) hashas atomiskt (`sha256sums.txt`).
3. **Immutabel Lagring (GitHub Releases):** Binärer och hash publiceras som en Release i detta privata repo.
4. **Hämtning & Verifikation (SBC):** Ett root-cronjobb på enkortsdatorn frågar GitHubs API via en read-only token. Om ny release detekteras laddas filerna ner och den matematiska hashen valideras omedelbart innan systemet rörs.
5. **Atomisk Installation & Larm (SBC):** Paketen installeras direkt via `dpkg -i`. OS-flaggan `/var/run/reboot-required` (MOTD) sätts, och ett asynkront larm skickas via `s-nail` till administratören.

## Operationella Beroenden (State & Secrets)

| Miljö | Beroende / Nyckel | Funktion och Placering |
| :--- | :--- | :--- |
| **GitHub Repo** | `GITHUB_TOKEN` | Inbyggd i GHA. Kräver `permissions: contents: write` i YAML för att skapa Releases. Inga andra secrets används. |
| **SBC (Klient)** | Fine-grained PAT | Lästoken med "Contents: Read" till detta specifika repo. Lagrad lokalt i `/root/.github_token` (chmod 400). |
| **SBC (Klient)** | `s-nail` konfiguration | MTA för notifiering via `/etc/s-nail.rc`, länkad mot extern SMTP (port 587/465). |
| **SBC (Klient)** | `jq` | JSON-parser installerad (`apt install jq`) för deterministisk tolkning av GitHubs API. |

## Konfigurationshantering (Single Source of Truth)
Repositoryt styrs enbart av en konfigurationsfil. För att modifiera kärnans beteende:

1. Modifera inställningar lokalt: `make ARCH=arm64 menuconfig`.
2. Spara ett minimalt delta: `make ARCH=arm64 savedefconfig`.
3. Ersätt filen `kernel-configs/config-6.1-arm64` med din genererade `defconfig`.
4. Checka in filen. Cron/GHA kommer därefter bygga framtida kärnor med dessa flaggor.

## Återställning och Felsökning
När systemet fallerar, följ denna matris för att identifiera rot-orsaken:

| Felsymptom | Kausalt Ursprung | Korrigerande Åtgärd |
| :--- | :--- | :--- |
| **GHA: "Can't check signature"** | Nya PGP-nycklar har lags till uppströms utan att uppdatera `pgpkeys.git`, eller problem med `kernel.org`:s Git-repo. | Kontrollera GHA-loggarna. Om tillfälligt Git-fel, invänta nästa cron-jobb. |
| **SBC: Uppdatering sker ej** | Token (`.github_token`) har löpt ut eller raderats. | Kontrollera loggen (`cat /var/log/update-kernel.log`). Generera ny PAT i GitHub och uppdatera `/root/.github_token`. |
| **SBC: Installation kraschar** | Utrymmet på `/boot` (FAT32/ext4) är uttömt. | Det lokala skriptet har en Margin of Safety (>40MB krav). Rensa bort gamla oanvända kärnor manuellt om varningen triggas. |
| **SBC: Inga mejllarm** | SMTP-lösenordet i `/etc/s-nail.rc` har ändrats, eller leverantören blockerar porten. | Kör `echo "test" \| s-nail -s "Test" din@epost.se -v` för att diagnostisera SMTP-felet. |
