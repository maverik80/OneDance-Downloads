# Guida ufficiale — Installare One Dance Server su Proxmox

**Installer:** 0.6.6  
**Pacchetto:** `OneDance_Proxmox_LXC_Installer_0.6.6.zip`  
**Release:** [Pacchetti ufficiali del 25 dicembre 2026](https://github.com/maverik80/OneDance-Downloads/releases/tag/distribution-2026.12.25)

Questa guida è scritta per chi non conosce Linux o Proxmox. Segui i passaggi nell'ordine indicato e incolla il comando completo, senza modificarlo.

## 1. Prima di iniziare

Ti servono:

- Un server Proxmox VE funzionante e accessibile dal browser.
- Un account con privilegi **root** sul nodo Proxmox.
- Una connessione Internet funzionante sul nodo.
- Il dominio pubblico che vuoi usare per One Dance, se richiesto dalla procedura guidata.
- Accesso al router/DNS e a Nginx Proxy Manager solo se devi configurare per la prima volta l'accesso pubblico.

**Non serve aprire o modificare il codice su GitHub.** Non devi scaricare singoli file, creare container a mano o copiare script dentro un LXC.

## 2. Apri la Shell corretta

1. Apri Proxmox dal browser e accedi.
2. Nella colonna a sinistra seleziona il **nodo Proxmox** (il server fisico), non una macchina virtuale e non un container.
3. Apri **Shell**.
4. Controlla che il prompt termini con `root@...`. Se non sei root, interrompi e accedi con un account amministratore.

> Importante: il comando va eseguito nella Shell del nodo Proxmox. Non va eseguito nella console di un container, in Windows PowerShell, nel terminale del browser GitHub o dentro Home Assistant.

## 3. Copia il comando completo

Copia tutto il blocco qui sotto, dalla prima all'ultima riga, e incollalo nella Shell del nodo Proxmox. Premi Invio una sola volta dopo aver incollato il blocco.

```bash
bash <<'INSTALL'
set -Eeuo pipefail

URL="https://github.com/maverik80/OneDance-Downloads/releases/download/distribution-2026.12.25/OneDance_Proxmox_LXC_Installer_0.6.6.zip"
WORK="/root/onedance-install-0.6.6"

echo "=========================================="
echo "       INSTALLAZIONE SERVER ONEDANCE"
echo "=========================================="

apt-get update
apt-get install -y curl unzip

mkdir -p "$WORK"
cd "$WORK"

echo "[1/3] Download installer..."
curl -fL "$URL" -o installer.zip

# Verifica che il pacchetto ZIP sia integro:
unzip -t installer.zip

echo "[2/3] Estrazione pacchetto..."
rm -rf extracted
mkdir -p extracted
unzip -o installer.zip -d extracted

SCRIPT="$WORK/extracted/OneDance_Proxmox_LXC_Installer/install_proxmox.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "ERRORE: install_proxmox.sh non trovato."
    exit 1
fi

chmod +x "$SCRIPT"

echo "[3/3] Avvio installer interattivo..."
bash "$SCRIPT" </dev/tty
INSTALL
```

Il collegamento `</dev/tty` alla fine è **necessario**: permette alla procedura guidata di leggere le tue risposte. Non rimuoverlo e non sostituire il comando con una versione trovata in vecchie discussioni.

## 4. Segui le domande dell'installer

Dopo il download partirà la procedura guidata di One Dance.

- Leggi ogni domanda prima di rispondere.
- Quando viene proposto un valore predefinito tra parentesi quadre, premi Invio per accettarlo solo se è corretto per la tua rete.
- Quando viene richiesto il dominio pubblico, inserisci il nome host, ad esempio `radio.miodominio.it`, senza aggiungere `https://` o percorsi.
- Se devi scegliere uno storage o un bridge di rete, seleziona una voce realmente presente nel tuo Proxmox. Non inventare nomi.
- Lascia aperta la Shell fino al messaggio finale. Non chiudere la pagina e non riavviare il nodo durante l'installazione.

L'installer controlla i componenti già presenti. Se trova un'installazione funzionante di Nginx Proxy Manager, deve riutilizzarla senza crearne una seconda né ripetere la configurazione iniziale. I container esistenti non devono essere sovrascritti o cancellati. I container necessari vengono assegnati usando gli identificativi liberi individuati dalla procedura.

Se una domanda non corrisponde alla tua configurazione o non sai cosa scegliere, **fermati e chiedi assistenza prima di confermare una scelta casuale**.

## 5. Quando l'installazione termina

1. Attendi il messaggio conclusivo dell'installer.
2. Annota gli identificativi CTID e gli indirizzi IP mostrati a schermo.
3. Non cancellare o rinominare container esistenti.
4. Se l'accesso pubblico non funziona, non ricreare Nginx Proxy Manager: prima va verificato che il proxy punti all'indirizzo IP attuale del container One Dance.

Per controllare il servizio, sostituisci `ID_ONEDANCE` con il CTID di One Dance mostrato dall'installer:

```bash
pct exec ID_ONEDANCE -- systemctl status onedance --no-pager
```

Per controllare la risposta locale del server:

```bash
pct exec ID_ONEDANCE -- curl -fsS http://127.0.0.1:8765/health
```

Non digitare letteralmente `ID_ONEDANCE`: sostituiscilo con il numero reale, per esempio `104`.

## 6. Problemi comuni — cosa fare e cosa NON fare

### Compare un errore relativo a `read` o alla domanda sul dominio

Il terminale non è stato passato correttamente allo script. Riesegui il comando completo di questa guida e verifica che l'ultima riga di avvio sia esattamente:

```bash
bash "$SCRIPT" </dev/tty
```

### Il download restituisce 404

Verifica di aver copiato il comando completo senza modificarne l'indirizzo. La guida si riferisce alla release e al pacchetto 0.6.6 indicati in alto.

### L'installer segnala che un CTID è occupato o che esiste già un componente

Non eliminare il container e non cambiarne manualmente l'identificativo. L'installer deve proteggere le installazioni esistenti: interrompi la procedura e chiedi assistenza allegando il messaggio completo.

### Il server risulta installato ma il collegamento pubblico non funziona

Non reinstallare One Dance e non creare un secondo Nginx Proxy Manager. Prima controlla che il container sia avviato, che il servizio sia attivo e che Nginx Proxy Manager utilizzi l'IP attuale del container.

### La procedura si interrompe

Non ripetere più volte l'installazione e non cancellare container o cartelle. Copia il testo dell'errore e chiedi assistenza.

## 7. Dopo l'installazione: verifica

Conserva i CTID e gli indirizzi IP mostrati nel riepilogo finale. Per verificare il servizio usa i comandi della sezione 5, sostituendo il segnaposto con il CTID reale. Se il servizio risulta attivo ma il dominio non si apre, il problema può riguardare DNS, inoltro porte o proxy: non reinstallare il server.

## 8. Come chiedere assistenza senza aprire segnalazioni inutili

Prima di aprire una segnalazione su GitHub:

1. Controlla di aver seguito questa guida dall'inizio alla fine.
2. Verifica che il pacchetto sia la versione 0.6.6.
3. Riporta il modello/versione di Proxmox VE.
4. Incolla il comando eseguito e il messaggio d'errore completo.
5. Indica il passaggio esatto in cui si è fermata la procedura.

Apri una segnalazione GitHub solo per un errore riproducibile dell'installer o un problema tecnico non già spiegato qui. Per dubbi su quale opzione scegliere, configurazioni personalizzate o problemi della rete locale, chiedi prima assistenza.

**Non pubblicare mai** password, token Home Assistant, chiavi private, file di configurazione con credenziali o dati personali. Oscura gli indirizzi pubblici se non vuoi renderli visibili.

---

**Nota:** installazione e aggiornamento sono operazioni diverse. Questa procedura serve a installare il server. Non usarla come comando di aggiornamento di un server già operativo.
