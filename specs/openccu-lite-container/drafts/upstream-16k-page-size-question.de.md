# Entwurf: Frage an den openccu-lite-Autor zur Seitengröße (arm64)

Status: Entwurf, nicht versendet.

---

Hallo,

ich baue ein Container-Image auf Basis des openccu-lite-Release-Rootfs (aarch64, `rpi4`, Version 3.0.2).
Auf einem Raspberry Pi 5 mit dem Standard-Kernel (`6.18.65+rpt-rpi-2712`, 16-KiB-Seiten) startet es
nicht. Schon `/bin/sh -c "echo hi"` endet mit einem Segfault (Exit-Code 139). Auf amd64 und in den
statischen Prüfungen für arm64 läuft alles.

Was ich gefunden habe:

* Die Binaries aus dem Release-Rootfs haben ELF-`LOAD`-Segmente mit Ausrichtung `0x1000` (4 KiB), zum
  Beispiel `busybox`, `ld-linux-aarch64.so.1`, `libc.so.6`, `lighttpd`. Ein Kernel mit 16-KiB-Seiten kann
  sie nicht laden. Im Image sind es 621 von 810 ELF-Dateien.
* Das gilt auch für die eQ-3-Komponenten: `rfd`, `multimacd`, `hs485d`, `crypttool`, `eq3configcmd`,
  `libhsscomm.so`, `libxmlparser.so`, `libelvutils.so`, `libUnifiedLanComm.so`, `libLanDeviceUtils.so`.
* Das OpenCCU-Image (`ghcr.io/openccu/openccu`) läuft auf demselben Pi 5. Dort haben dieselben Dateien
  (`rfd`, `multimacd`, `crypttool`, `libhsscomm.so`, `busybox`, `ld-linux-aarch64.so.1`) eine Ausrichtung von
  `0x10000` (64 KiB).
* Das Release 3.0.2 enthält für arm64 nur `rpi3` und `rpi4`, keinen Build für den Pi 5.

Meine Fragen:

1. Ist die 4-KiB-Ausrichtung bewusst gewählt, oder ergibt sie sich aus einer Build-Einstellung
   (zum Beispiel der Seitengröße des Kernels in Buildroot)?
2. Könntest du das Userland mit `-Wl,-z,max-page-size=65536` (oder mindestens 16 KiB) linken? Solche
   Binaries laufen auch auf den 4-KiB-Kerneln von Pi 3 und Pi 4, es bliebe also bei einem Build pro Board.
   Spricht aus deiner Sicht etwas dagegen, etwa Speicherbedarf oder Bibliotheken, die die Seitengröße beim
   Bauen fest einbauen?
3. Woher kommen die eQ-3-Binaries (`rfd`, `multimacd`, `crypttool`, ...) in openccu-lite? Bei OpenCCU sind sie
   64-KiB-ausgerichtet. Werden sie bei dir neu gebaut oder nachbearbeitet, und lassen sie sich mit größerer
   Ausrichtung bereitstellen?
4. Ist ein Pi-5-Build (`rpi5`) geplant? Falls ja, mit 16-KiB-Kernel oder mit dem 4-KiB-Kernel
   (`kernel8.img`)?

Ich kann bei Bedarf die vollständige Liste der Dateien mit ihrer Ausrichtung schicken.

Viele Grüße
Rainer
