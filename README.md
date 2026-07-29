# Systemarkitektur: Automatiserad Kärnkompilering (Linux 6.1 ARM64)

## Systembeskrivning
Detta repository utgör tillverkningsmotorn ("Infrastructure as Code") för en asynkron, decentraliserad och kryptografiskt säkrad pipeline. Systemet korskompilerar Linux-kärnan (6.1.x) för ARM64 och distribuerar den via ett privat APT-repo hostat på en extern Azure-VM.

All arkitektur bygger på principen om asymmetrisk risksanering: GitHub förvarar inga externa lösenord, Azure-VM exponerar inga inkommande management-portar, och byggmiljön isoleras strikt från driftsmiljön.

## Arkitektur och Informationsflöde
Systemet exekverar enligt en strikt pull-modell.

1. **Observation & Tillverkning (GitHub Actions):** Ett cron-jobb bevakar `kernel.org`. Vid en ny 6.1.x-release verifieras uppströmskällans PGP-signaturer, koden korskompileras med `ccache` och `.deb`-paket genereras.
2. **Immutabel Lagring (GitHub Releases):** GHA publicerar de paketerade binärerna som tillgångar (Assets) under en release-tagg i detta privata repository.
3. **Asynkron Logistik (Azure VM):** Ett lokalt cron-jobb på Azure-VM pollar GitHubs API. Vid ny release laddas tillgångarna ner (autentiserat via en read-only PAT).
4. **Distribution (Azure VM / Podman):** Azure-VM rullar upp en ephemeral Debian-container för att skanna katalogen och GPG-signera APT-metadata. Resultatet serveras statiskt via Caddy/Nginx.
5. **Konsumtion (Enkortsdator):** Klienten (SBC) ansluter över HTTPS till Azure-VM, validerar APT-repot via en lokalt lagrad publik GPG-nyckel, och installerar uppdateringen.

## Operationella Beroenden (State & Secrets)
Systemets tillstånd och behörigheter vilar på följande komponenter:

| Miljö | Beroende / Nyckel | Funktion och Placering |
| :--- | :--- | :--- |
| **GitHub Repo** | `GITHUB_TOKEN` | Inbyggd i GHA. Kräver `permissions: contents: write` i YAML-filen för att få lov att skapa Releases. Inga andra secrets används. |
| **Azure VM** | Fine-grained PAT (`.github_token`) | Read-only åtkomst till repositoryts "Contents". Lagrad i `/opt/apt-repo/.github_token` med filrättighet `400`. |
| **Azure VM** | GPG-nyckel | Genererad utan lösenord för obevakad signering av APT `Release`-filer. Kopplad till den användare som kör synkroniseringsskriptet. |
| **Azure VM** | Caddy / Podman | `docker-compose.yml` definierar en Nginx-container som läser från `/opt/apt-repo` och proxas via Caddy. |
| **Enkortsdator** | `azure-kernel-repo.gpg` | Den publika nyckeln från Azure-VM. Måste existera i `/usr/share/keyrings/`. |

## Konfigurationshantering
Repositoryt styrs enbart av en singulär "källa till sanning". För att modifiera kärnans beteende:

1. Utför ändringar lokalt (`make ARCH=arm64 menuconfig`).
2. Tvinga fram en minimalistisk delta-konfiguration: `make ARCH=arm64 savedefconfig`.
3. Ersätt filen `kernel-configs/config-6.1-arm64` med den genererade `defconfig`-filen.
4. Committa filen. Detta triggar ingen automatisk byggnation (cron sköter detta), men du kan manuellt aktivera bygget i fliken *Actions*.

## Återställning och Felsökning (Inversion Analysis)
Inversion dikterar att systemet kommer att misslyckas. När det gör det, följ denna diagnostiska kedja:

| Felsymptom | Kausalt Ursprung | Korrigerande Åtgärd |
| :--- | :--- | :--- |
| **Inga nya byggen uppstår** | `kernel.org` har roterat Linus Torvalds eller Greg K-H:s PGP-nycklar, och GHA vägrar extrahera källkoden. | Verifiera WKD/PGP-logiken i `.github/workflows/kernel-builder.yml`. |
| **VM laddar inte ner releaser** | `404 Not Found` i `/var/log/sync-apt-repo.log`. GitHub PAT har antingen löpt ut eller blivit raderad. | Generera en ny Fine-grained PAT (Endast Read-access på Contents), ersätt `.github_token` på VM:en. |
| **Klienten klagar på signaturen** | GPG-nyckeln på Azure-VM har återskapats, eller filen `Release.gpg` genererades aldrig på grund av rättighetsfel i Podman. | Ladda ner den publika nyckeln från VM:en igen och placera i klientens `/usr/share/keyrings/`. |
| **GHA Timeout / OOM** | Kärnan sväller i storlek, ccache-missar är totala, eller gratis-runners på GitHub orkar inte med. | Inspektera ccache-hitrate i GHA-loggarna. Om ihållande, överväg Self-Hosted Runner på Azure-VM (pull-baserad). |
