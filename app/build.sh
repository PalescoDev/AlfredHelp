#!/bin/bash
# Baut AlfredHelp.app – ein fertiges, startfähiges macOS-Bundle.
#
#   ./build.sh            Release-Build
#   ./build.sh debug      Debug-Build
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
CONFIG="${1:-release}"
APP="$ROOT/dist/AlfredHelp.app"
BINARY_NAME="AlfredHelp"

cd "$ROOT"

echo "▸ Kompiliere ($CONFIG) …"
swift build -c "$CONFIG" --product "$BINARY_NAME"
BIN_PATH="$(swift build -c "$CONFIG" --product "$BINARY_NAME" --show-bin-path)/$BINARY_NAME"

echo "▸ Baue Bundle …"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_PATH" "$APP/Contents/MacOS/$BINARY_NAME"
# Die Debug-Einträge der Symboltabelle nennen die vollen Pfade des Baurechners
# samt Benutzername. In einer weitergegebenen App haben sie nichts verloren.
if [ "$CONFIG" = "release" ]; then
  strip -S "$APP/Contents/MacOS/$BINARY_NAME"
fi
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE.txt"
if [ -n "${APP_VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" \
    "$APP/Contents/Info.plist"
fi
if [ -n "${APP_BUILD:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $APP_BUILD" \
    "$APP/Contents/Info.plist"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Symbol erzeugen (schlägt lautlos fehl, falls kein Fenster-Server verfügbar ist).
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
if swift "$ROOT/Resources/MakeIcon.swift" "$ICONSET" >/dev/null 2>&1; then
  if iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null; then
    echo "  Symbol erzeugt"
  fi
fi

echo "▸ Signiere …"
# Ohne Entwicklerzertifikat wird ad-hoc signiert. Nach einem Neubau kann macOS
# die Freigabe verwerfen. AlfredHelp fragt nicht erneut, sondern führt bei
# Bedarf in die Systemeinstellungen.
# Die Signatur bestimmt die TCC-Identität der App. Bei ad-hoc-Signatur ändert
# sich der cdhash mit jedem Build – macOS wirft dann alle erteilten
# Berechtigungen weg und liefert stattdessen stumme Audiopuffer.
IDENTITY="${CODESIGN_IDENTITY:-}"
ADHOC=0
if [ -z "$IDENTITY" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
    IDENTITY="$(security find-identity -v -p codesigning | grep "Developer ID Application" | head -1 | sed -E 's/.*"(.*)"/\1/')"
  else
    # Selbstsignierte Identitäten listet `-v` nicht auf – ihnen fehlt eine
    # vertrauenswürdige Wurzel. Für unseren Zweck ist das gleichgültig: die
    # Anforderung lautet dann `certificate root = H"…"` statt `cdhash`, und
    # genau das lässt die Freigabe einen Neubau überleben. Deshalb wird nach
    # dem Fingerabdruck gesucht statt nach Gültigkeit.
    # `|| true` ist hier nicht Bequemlichkeit, sondern nötig: Das Skript läuft
    # unter `set -euo pipefail`, und findet `grep` keine solche Identität,
    # bricht die Zuweisung den ganzen Bau ab – ausgerechnet auf jedem Rechner,
    # der die Identität nicht hat und deshalb den Ad-hoc-Weg unten nehmen
    # sollte. Genau daran scheiterte der Bau auf einem frischen Klon.
    FINGERPRINT="$(security find-identity 2>/dev/null \
      | grep "AlfredHelp Local Signing" | head -1 | awk '{print $2}' || true)"
    if [ -n "$FINGERPRINT" ]; then
      IDENTITY="$FINGERPRINT"
      echo "  Signaturidentität: AlfredHelp Local Signing ($FINGERPRINT)"
    elif security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then
      # Dritte Stufe, zwischen der lokalen Identität und Ad-hoc. Ohne sie fiel
      # das Skript auf einem Rechner mit Xcode-Entwicklerzertifikat, aber ohne
      # „AlfredHelp Local Signing", direkt auf Ad-hoc – und dort stirbt die
      # Freigabe für die Systemtonaufnahme bei jedem Neubau, weil macOS sie an
      # den cdhash bindet. Ein Zertifikat ist in dieser Hinsicht besser als
      # keines: die Anforderung lautet dann nicht mehr `cdhash`, und die
      # Freigabe übersteht einen Neubau.
      IDENTITY="$(security find-identity -v -p codesigning \
        | grep "Apple Development" | head -1 | sed -E 's/.*"(.*)"/\1/')"
      echo "  Signaturidentität: $IDENTITY"
      echo "  Hinweis: Die TCC-Freigabe hängt damit am Zertifikat, nicht an der"
      echo "  Prüfsumme – sie übersteht einen Neubau, ist aber an dieses"
      echo "  Entwicklerzertifikat gebunden und mit seinem Ablauf weg."
    else
      IDENTITY="-"
      ADHOC=1
    fi
  fi
fi

TIMESTAMP_ARG="--timestamp=none"
if [ "${CODE_SIGN_TIMESTAMP:-0}" = "1" ]; then
  TIMESTAMP_ARG="--timestamp"
fi

# Ein Bau darf bei einem Fehler nicht auf eine schwächere Signatur
# zurückfallen. Früher stand hier `… 2>/dev/null || codesign … ` ohne
# `--options runtime`: das verschluckte jede Begründung (gesperrter
# Schlüsselbund, nicht zugreifbare Identität, abgelaufenes Zertifikat) und
# erzeugte still ein Bündel ohne Hardened Runtime – während das Skript
# „Fertig" meldete. Beim Release wäre das zusätzlich eine abgelehnte
# Notarisierung. `--options runtime` ist deshalb unverhandelbar: schlägt das
# Signieren fehl, bricht der Bau ab, und zwar mit der echten `codesign`-Ausgabe.
codesign --force --deep \
  --sign "$IDENTITY" \
  --entitlements "$ROOT/Resources/AlfredHelp.entitlements" \
  --options runtime \
  "$TIMESTAMP_ARG" \
  "$APP"

echo "▸ Prüfe …"
codesign --verify --verbose=1 "$APP" 2>&1 | sed 's/^/  /'

# `--verify` bestätigt nur eine heile Signatur, nicht die verlangten Optionen –
# genau daran fiel der stille Ausweichaufruf oben nicht auf. Gelesen wird
# deshalb das Flags-Feld: Hardened Runtime ist Bit 0x10000, und `codesign`
# schreibt es als `flags=0x10000(runtime)` auf die `CodeDirectory`-Zeile –
# nicht auf eine eigene Zeile, weshalb hier nach `CodeDirectory` gesucht wird.
RUNTIME_FLAGS="$(codesign --display --verbose=2 "$APP" 2>&1 \
  | grep -E '^CodeDirectory ' | sed -E 's/.*(flags=[^ ]*).*/\1/' || true)"
echo "  $RUNTIME_FLAGS"
if ! printf '%s' "$RUNTIME_FLAGS" | grep -q "runtime"; then
  echo "✗ Die Signatur hat kein Hardened-Runtime-Bit: ${RUNTIME_FLAGS:-kein flags-Feld}" >&2
  echo "  Erwartet wird ein 'runtime' in den Flags. Ohne Hardened Runtime laufen" >&2
  echo "  die Rechte aus AlfredHelp.entitlements nicht, und eine Notarisierung" >&2
  echo "  würde Apple ablehnen." >&2
  exit 1
fi

if [ "$ADHOC" = "1" ]; then
  cat <<'WARN'

┌─ Hinweis zur Signatur ───────────────────────────────────────────────┐
│ Ohne Zertifikat wird ad-hoc signiert. macOS bindet die Freigabe für  │
│ die Systemtonaufnahme an die Prüfsumme des Programms – nach jedem    │
│ Neubau ist sie deshalb weg, und die Aufnahme liefert nur noch Stille.│
│                                                                      │
│ Einmalig eine dauerhafte Identität anlegen:                          │
│   Schlüsselbundverwaltung öffnen                                     │
│   → Menü „Zertifikatsassistent“ → „Zertifikat erstellen …“           │
│   → Name: AlfredHelp Local Signing                                     │
│   → Identitätstyp: Selbstsigniertes Stammzertifikat                  │
│   → Zertifikatstyp: Codesignatur                                     │
│ build.sh benutzt sie danach automatisch, und die Freigabe bleibt.    │
└──────────────────────────────────────────────────────────────────────┘
WARN
fi

echo "▸ Lege Unterlagen bei …"
# Die Unterlagen kommen aus dem Quellbaum, damit sie nie veralten.
for doc in LIESMICH.md Fehlersuche.md Messwerte.md; do
  cp "$ROOT/Resources/dist/$doc" "$ROOT/dist/$doc"
  echo "  $doc"
done
# Nach `GitHub/Bereitstellen.command` ist README.md die kurze Startseite des
# Repositorys, und die technische Dokumentation liegt unter docs/. Vorher ist
# README.md selbst die Dokumentation. Beigelegt wird immer die ausführliche.
if [ -f "$ROOT/docs/Technische-Dokumentation.md" ]; then
  cp "$ROOT/docs/Technische-Dokumentation.md" "$ROOT/dist/Technische-Dokumentation.md"
else
  cp "$ROOT/README.md" "$ROOT/dist/Technische-Dokumentation.md"
fi
echo "  Technische-Dokumentation.md"

# Selbsttest zum Doppelklicken – erspart das Tippen des langen Pfades.
cat > "$ROOT/dist/Selbsttest.command" <<'SELFTEST'
#!/bin/bash
# AlfredHelp – Selbsttest. PalescoDev
cd "$(dirname "$0")"
if [ -d "/Applications/AlfredHelp.app" ]; then
  APP="/Applications/AlfredHelp.app"
else
  APP="$(pwd)/AlfredHelp.app"
fi
"$APP/Contents/MacOS/AlfredHelp" --selftest
echo
echo "Fenster kann geschlossen werden."
SELFTEST
chmod +x "$ROOT/dist/Selbsttest.command"
echo "  Selbsttest.command"

echo
echo "Fertig: $APP"
echo "Starten mit:  open \"$APP\""
