# Entwurf: Nachricht an den Maintainer von openccu-lite und Homematic Manager

Status: Entwurf, nicht versendet. Quelle: `../notes/rooms-investigation.md`.

---

Hallo Sebastian,

nach dem Import meines OpenCCU-Backups in openccu-lite 3.0.2 (occulited 4f0a0cd, Homematic Manager 4.0.1) sind mir zwei
Dinge aufgefallen, die meiner Meinung nach zusammenhängen. Ich teste das in einem Container, aber die betroffenen Stellen
sind unverändert aus occulited und dem Manager; nach dem Code sollte es auf der Appliance genauso sein.

**1. Geräte fehlen in "Bedienung".**
Der Import legt im Metadaten-Speicher nur Objekte an, die in der CCU einen eigenen Namen haben oder einem Raum bzw. Gewerk
zugeordnet sind (`regaimport.go`, um Zeile 324 und 375). "Bedienung" baut seine Kacheln nur aus diesen Objekten, auch
"Nicht zugeordnete Kanäle" (`AppPage.svelte`, um Zeile 335). Ein Gerät, das in der CCU nie umbenannt wurde und in keinem Raum
ist, taucht deshalb nirgends in "Bedienung" auf, auch nicht unter den nicht zugeordneten Kanälen. Bei mir betrifft das z. B.
HmIP-FWI, HmIP-FSI16, HmIP-FALMOT-C12 und HmIP-SMO230. Im Homematic Manager sind sie alle vorhanden.
Vorschlag (eins davon würde reichen): für jeden bedienbaren Kanal ein Objekt mit der Adresse als Namen anlegen, wie es für
zugeordnete Kanäle schon passiert; oder in der Ansicht "Nicht zugeordnete Kanäle" auch Kanäle aus `listDevices` zeigen; oder
im Import-Bericht wenigstens angeben, wie viele Geräte deshalb nicht angezeigt werden.

**2. Ein Raum am Gerät erscheint nicht in "Bedienung".**
Wenn ich im Manager bei einer Geräte-Zeile einen Raum zuweise, landet der Raum mit dem openccu-lite-Provider nur am Gerät
(`BidCos-RF.<Adresse>`), nicht an seinen Kanälen. Mit dem ReGa-Provider werden Geräte durch ihre Kanäle ersetzt
(`channelsOfDevices` in `meta/service.js`, `assign()`), beim openccu-lite-Provider nicht. "Bedienung" zeigt aber nur Kanäle
(`isChannel` in `AppPage.svelte`), deshalb bleibt der Raum dort leer. Beim Entfernen eines Raums geht der Manager übrigens
auch über die Kanäle; nur das Hinzufügen erreicht sie nicht.
Nachstellen: Raum anlegen, im Manager eine Geräte-Zeile wählen, Raum zuweisen, in "Bedienung" den Raum öffnen: die Kanäle
fehlen; im Metadaten-Speicher steht der Raum am Gerät, nicht an den Kanälen.
Vorschlag: `channelsOfDevices` für beide Provider verwenden. Alternativ könnte "Bedienung" die Kanäle eines Geräts zeigen,
das selbst in einem Raum ist, oder die API eine Zuordnung am Gerät ablehnen.

Ich kann gern Details nachliefern oder etwas testen.

Viele Grüße
Rainer
