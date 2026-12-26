#!/bin/sh
# identificador.sh — identificador base de Brida: de él salen el de la app, sus copias y el App Group.
#
# El del proyecto es neutro. Para conservar el de una instalación que ya tiene permisos de macOS, empaqueta con
# BUNDLE_ID=<el suyo>; para que las ranuras de pruebas cuelguen de otro, exporta BRIDA_IDENTIFICADOR.
# `empaquetar.sh` sella el base en el Info.plist (`BridaIdentificador`) y de ahí lo leen la app y el backend.

IDENTIFICADOR_DEL_PROYECTO="dev.swon.brida"
BRIDA_IDENTIFICADOR="${BRIDA_IDENTIFICADOR:-$IDENTIFICADOR_DEL_PROYECTO}"

# identificador_valido <id> — cierto si es un bundle id: componentes de letras, números y guiones separados por puntos.
identificador_valido() {
    printf '%s' "${1:-}" | LC_ALL=C /usr/bin/grep -Eqx '[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+'
}

# identificador_base <bundle id> — el de la app instalada a la que corresponde esa copia de pruebas o de capturas.
identificador_base() {
    case "${1:-}" in
        *.pruebas) printf '%s' "${1%.pruebas}" ;;
        *.pruebas.[1-9]|*.pruebas.1[0-2]) printf '%s' "${1%.pruebas.*}" ;;
        *.capturas-?*) printf '%s' "${1%.capturas-*}" ;;
        *.smoke.?*) printf '%s' "${1%.smoke.*}" ;;
        *) printf '%s' "${1:-}" ;;
    esac
}

# identificador_de_pruebas <bundle id> — cierto para la familia de ranuras: «<base>.pruebas» y «<base>.pruebas.1…12».
identificador_de_pruebas() {
    case "${1:-}" in
        "$BRIDA_IDENTIFICADOR.pruebas"|"$BRIDA_IDENTIFICADOR.pruebas".[1-9]|"$BRIDA_IDENTIFICADOR.pruebas".1[0-2]) return 0 ;;
    esac
    return 1
}
