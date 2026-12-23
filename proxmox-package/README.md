# One Dance Server — Proxmox VE

> **Stato: pacchetto in ricostruzione.** Non eseguire ancora il comando qui sotto: sarà attivato dopo la compilazione del server binario e la pubblicazione del nuovo ZIP.\n\n## Installazione guidata

Apri la shell del nodo Proxmox come root e incolla questo unico comando:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/maverik80/OneDance-Downloads/main/proxmox-package/install.sh)"
```

L'installer scarica il pacchetto ufficiale, verifica che contenga il server binario e avvia una procedura guidata. Crea un nuovo container LXC e non modifica container già esistenti.

- Server One Dance: **0.5.2**
- Rete: DHCP predefinito, configurazione statica opzionale
- URL pubblico predefinito: https://onedance.duckdns.org
- Porta server: 8765
- Il codice sorgente resta nel repository privato; il pacchetto distribuito contiene il server eseguibile.

**Attenzione:** scegli un CTID libero. Il container 103 già presente non viene modificato.
