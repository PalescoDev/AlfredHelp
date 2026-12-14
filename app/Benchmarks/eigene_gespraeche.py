#!/usr/bin/env python3
"""Macht aus eigenen Gesprächsprotokollen einen privaten Testsatz.

    python3 Benchmarks/eigene_gespraeche.py <Protokollordner> [--anzahl 60]

Zeigt Äußerungen der Gegenseite und fragt nach dem Urteil. Alles bleibt auf
diesem Rechner: kein Netz, und geschrieben wird nur die Datei in ZIEL, also
außerhalb des Repos. Die Auswahl ist zufällig, aber mit festem Startwert, und
sie richtet sich NICHT danach, was die App für eine Frage hält – sonst prüfte
der Satz nur, was die App schon findet. Abbrechen und später weitermachen geht.

Messen:
    ALFREDHELP_LLM_BENCH=1 ALFREDHELP_EIGENER_SATZ=1 \\
        swift test --filter FullPathBenchmarkTests/fullPathPrivate
"""
import argparse, json, random, sys
from pathlib import Path

ZIEL = Path.home() / ".alfredhelp-testdaten" / "eigene-gespraeche.json"
TASTEN = {"f": "frage", "n": "keine", "u": "unvollstaendig"}


def sammle(ordner):
    faelle = []
    for datei in sorted(Path(ordner).rglob("*.json")):
        try:
            protokoll = json.loads(datei.read_text(encoding="utf-8"))
            eintraege = protokoll["entries"]
        except (OSError, ValueError, KeyError, TypeError):
            continue
        for nummer, eintrag in enumerate(eintraege):
            text = eintrag.get("original", "").strip()
            if eintrag.get("speaker") != "Gegenüber" or not text:
                continue
            davor = [e.get("original", "").strip() for e in eintraege[max(0, nummer - 1):nummer]]
            faelle.append({"text": text, "kontext": " ".join(davor),
                           "lang": protokoll.get("sourceLanguage", "de")[:2],
                           "kategorie": "eigenes-gespraech"})
    return faelle


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("ordner")
    p.add_argument("--anzahl", type=int, default=60)
    p.add_argument("--ziel", type=Path, default=ZIEL)
    a = p.parse_args()

    fertig = json.loads(a.ziel.read_text(encoding="utf-8"))["beispiele"] if a.ziel.exists() else []
    bekannt = {(b["kontext"], b["text"]) for b in fertig}
    faelle = sammle(a.ordner)
    random.Random(20261212).shuffle(faelle)
    offen = [f for f in faelle if (f["kontext"], f["text"]) not in bekannt][:max(0, a.anzahl - len(fertig))]
    if not offen:
        sys.exit(f"Nichts zu beurteilen ({len(fertig)} fertig, {len(faelle)} Äußerungen gefunden).")

    print("f = Frage oder Bitte um Auskunft, n = keine Frage, u = abgebrochener Satz, "
          "x = überspringen, q = aufhören\n")
    a.ziel.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    for nummer, fall in enumerate(offen, 1):
        print(f"[{nummer}/{len(offen)}]  davor: {fall['kontext'] or '–'}\n   >>> {fall['text']}")
        taste = ""
        while taste not in (*TASTEN, "x", "q"):
            try:
                taste = input("   f/n/u/x/q: ").strip().lower()
            except (EOFError, KeyboardInterrupt):
                taste = "q"
        if taste == "q":
            break
        if taste == "x":
            continue
        fertig.append({**fall, "label": TASTEN[taste]})
        a.ziel.write_text(json.dumps({"beispiele": fertig}, ensure_ascii=False, indent=1), encoding="utf-8")
        a.ziel.chmod(0o600)
    print(f"\n{len(fertig)} Beispiele in {a.ziel}")


if __name__ == "__main__":
    main()
