# One Dance Server — Proxmox VE

## Installazione guidata

Dalla shell del nodo Proxmox come **root**, esegui questo comando:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/maverik80/OneDance-Downloads/main/proxmox-package/install.sh)"
```

L'installer verifica il pacchetto con SHA-256 prima di avviarlo. Il codice sorgente resta nel repository privato; il pacchetto pubblico contiene il server eseguibile.

### Cosa configura

- Rileva automaticamente i CTID disponibili. Se entrambi i container sono nuovi assegna due ID liberi consecutivi: prima One Dance, poi Nginx Proxy Manager.
- Crea due LXC separati, entrambi con rete DHCP, oppure riutilizza Nginx Proxy Manager se ne trova già uno.
- Riconosce Nginx Proxy Manager e One Dance tramite firme tecniche (immagini/container Docker, configurazioni e unità di servizio), non tramite hostname o CTID; controlla anche i filesystem dei CT spenti.
- Applica la regola installa-solo-il-mancante: se entrambi esistono termina senza modifiche; se ne manca uno installa soltanto quello; se mancano entrambi installa entrambi. Se un CT è spento, ambiguo o non ispezionabile, si ferma invece di creare duplicati.
- Riutilizza un server One Dance già installato senza reinstallare o rigenerare chiavi e database.
- Configura il Proxy Host tramite API ufficiale Nginx Proxy Manager, con upstream HTTP sulla porta 8765 e WebSocket abilitato.
- Controlla periodicamente l'IP DHCP di One Dance e aggiorna l'upstream NPM quando cambia.
- Richiede il certificato Let's Encrypt solo quando il DNS IPv4/IPv6 coincide con l'IP pubblico rilevato e verifica il risultato HTTPS senza ignorare gli errori del certificato.
- Non elimina automaticamente i container se un passaggio fallisce; registra il comando e la riga dell'errore nel log.

### Prova della versione 0.6.1 prima della pubblicazione

Il pacchetto di test viene generato da GitHub Actions sul branch di lavoro e allegato alla relativa esecuzione come **OneDance-Proxmox-0.6.1-test**. Scarica lo ZIP e il file SHA-256 dagli artefatti della build; non usare il link `latest` della release pubblica finché la prova non è stata approvata. Il branch di test non pubblica né sostituisce gli asset Windows e Android.

Per verificare il contenuto sul nodo Proxmox senza toccare i container esistenti, prima estrai il pacchetto in una cartella temporanea e controlla il checksum; l'installer mostra un riepilogo e chiede conferma prima di creare nuovi LXC.

### Unico passaggio iniziale di Nginx Proxy Manager

Se NPM viene creato da zero, al primo avvio apri il pannello indicato dallo script (porta 81) e crea l'account amministratore dalla schermata iniziale. Poi torna al terminale e inserisci email e password per autorizzare la configurazione API. Se NPM esiste già, inserisci le credenziali del suo amministratore.

Le credenziali vengono conservate sul nodo Proxmox in `/etc/onedance-proxmox/`, accessibili solo a root (permessi 0600), perché il controllo periodico DHCP deve poter autenticarsi nuovamente alle API NPM.

### Requisiti di rete per HTTPS

Il dominio deve avere un record DNS A aggiornato all'IP pubblico della connessione. Sul router devono essere inoltrate le porte TCP:

- **80 → IP del container Nginx Proxy Manager, porta 80**
- **443 → IP del container Nginx Proxy Manager, porta 443**

La porta 81 è per il pannello amministrativo: non inoltrarla su Internet. Riserva sul router l'indirizzo DHCP del container Nginx Proxy Manager, così le regole 80/443 continuano a puntare allo stesso IP. Se il router è sotto CGNAT, oppure il provider blocca le porte, il certificato e l'HTTPS pubblico non possono essere completati da questo installer. In quel caso lo script lo segnala e non dichiara l'installazione pubblica verificata.

### Informazioni

- Installer Proxmox: **0.6.1**
- Server One Dance: **0.5.2**
- Porta interna: **8765**
- Rete LXC: DHCP
- Chiave amministratore One Dance: `/root/onedance-credentials.txt` (permessi 0600)
- Log: `/var/log/onedance-lxc-installer.log`
- Backup server: `pct exec ID_CT_ONEDANCE -- onedance-backup`

L'installer è progettato per essere rieseguito in sicurezza: rileva i container One Dance/NPM già presenti, evita duplicati e non modifica un Proxy Host esistente se il dominio risulta assegnato a un servizio diverso.
