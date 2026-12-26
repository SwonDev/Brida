#!/bin/sh
# Genera las variantes del icono de Brida por tema en marca/icono-final/variantes/<tema>/
set -eu
HERR="${TMPDIR:-/tmp}/brida-recolorear"; swiftc -O "$(cd "$(dirname "$0")" && pwd)/recolorear.swift" -o "$HERR"
MARCA="$(cd "$(dirname "$0")/.." && pwd)"
MAESTRO="$MARCA/Brida-icono-final.png"
# tema  tono(°)  saturación HSL del acento claro del tema
for linea in "grafito 210 0.13" "ambar 32 1.0" "coral 5 0.60" "violeta 263 0.43" "bosque 142 0.47" "brida 0 0"; do
  set -- $linea; tema=$1
  dir="$MARCA/variantes/$tema"; mkdir -p "$dir"
  if [ "$tema" = brida ]; then cp "$MAESTRO" "$dir/Brida-$tema.png"; else "$HERR" "$MAESTRO" "$dir/Brida-$tema.png" "$2" "$3"; fi
  sips -z 512 512 "$dir/Brida-$tema.png" --out "$dir/Brida-$tema-512.png" >/dev/null
  set_dir="$(mktemp -d)/Brida-$tema.iconset"; mkdir -p "$set_dir"
  for t in 16 32 128 256 512; do
    sips -z $t $t "$dir/Brida-$tema.png" --out "$set_dir/icon_${t}x${t}.png" >/dev/null
    d=$((t*2)); sips -z $d $d "$dir/Brida-$tema.png" --out "$set_dir/icon_${t}x${t}@2x.png" >/dev/null
  done
  iconutil -c icns "$set_dir" -o "$dir/Brida-$tema.icns"
  rm -rf "$(dirname "$set_dir")"
done
