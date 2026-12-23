# Collegamento sicuro dei pacchetti privati

Per copiare gli installer dal repository privato al Centro Download pubblico, GitHub Actions deve poter leggere il repository privato. Lo stesso collegamento serve anche a compilare il server Proxmox in formato binario senza pubblicare i file Python.

## Configurazione richiesta una sola volta

1. Apri GitHub → **Settings** del tuo account → **Developer settings** → **Personal access tokens** → **Fine-grained tokens**.
2. Crea un token con accesso esclusivo al repository **onedance-windows-player**.
3. Concedi il permesso repository **Contents: Read-only**. Non servono permessi di scrittura sul repository sorgente.
4. Copia il token appena creato.
5. Apri il repository pubblico **OneDance-Downloads** → **Settings → Secrets and variables → Actions**.
6. Premi **New repository secret** e inserisci:
   - Name: `WINDOWS_ARTIFACT_TOKEN`
   - Secret: il token appena creato.
7. Salva. Non inviare il token in chat e non inserirlo nei file del repository.

## Cosa abilita

- **Windows:** scarica l'installer dalla release privata e ne calcola il checksum SHA-256 prima di copiarlo nel Centro Download.
- **Proxmox:** recupera il server 0.5.2 dal repository privato, lo compila come eseguibile Linux e inserisce nel pacchetto soltanto il binario, non il sorgente Python.

Dopo aver salvato il secret, apri **Actions** in OneDance-Downloads e avvia:
- **Publish Windows installer**
- **Build private-source Proxmox binary package**

Il sito abiliterà i download solo quando i rispettivi file saranno presenti e verificati.
