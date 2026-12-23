# DokkTwin

Két külön monitor egy MacBookon, egyetlen USB-C kábellel, a ThinkPad USB-C Dock Gen2 (40AS) dokkolón át.

**Kísérleti.** Ezen a dokkolótípuson még senki nem igazolta, hogy működik.

## Hogyan működik

1. A program a dokkoló videochipjét osztott módba kapcsolja (egy bájt a chip memóriájában).
2. A Mac egyetlen 3840×1200-as képet küld, a chip ezt kettévágja a két monitorra.
3. A program két virtuális monitort hoz létre, így a macOS két külön asztalt kezel.

A dokkoló firmware-ét nem módosítja. A tápkábel kihúzása mindent visszaállít.

## Fordítás és telepítés (Macen)

1. A GitHubon: **Code → Download ZIP**. A Safari a Letöltések mappába csomagolja ki.
2. A Terminálban: `bash ~/Downloads/DokkTwin-main/build.sh`
   Ha hiányzik az Apple fordítója, a felugró ablakban telepítsd, majd futtasd újra a parancsot.
3. Nyisd meg a `build/DokkTwin.dmg` fájlt, és húzd a programot az Alkalmazások mappába.

Újrafordítás után a képernyőfelvételi engedélyt újra meg kell adni.

## Használat

1. A menüsori ikonnál válaszd a **Dokkoló ellenőrzése…** pontot. Ez csak olvas.
2. Válaszd a **Két külön asztal** pontot, és kövesd az utasítást.

Ha a laptopot lehúzod a dokkolóról, a chip visszaáll, ezért újracsatlakozás után a 2. lépést meg kell ismételni.

## Korlátok

- Két azonos időzítésű monitor kell (a NEC EA245WMi-2 és az EIZO EV2456 megfelel), 60 Hz-en.
- „Két külön asztal” módban a másolásvédett videó (például Netflix) fekete. „Egy széles asztal” módban nem.
- Nem nyilvános macOS-funkciókra épül, egy rendszerfrissítés elronthatja.
- **Ne frissítsd a dokkoló firmware-ét**: az újabb kiadásból hiányozhat a képosztás.
