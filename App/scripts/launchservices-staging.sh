#!/bin/sh
#
# launchservices-staging.sh — baja de LaunchServices la app de staging del empaquetado.
#
# LaunchServices registra cada .app que aparece en disco. El staging
# .brida-promocion.* se borra después; sin darlo de baja, el registro queda
# huérfano y Finder muestra «… ya no está abierta» en pruebas posteriores.
# Sourcing: no ejecuta nada al cargarse; empaquetar.sh llama a dar_de_baja_staging.

BRIDA_LSREGISTER="${BRIDA_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"

# dar_de_baja_staging <carpeta_staging> [app_de_staging]
# Solo da de baja rutas que son .app hijos directos de la carpeta de staging: la app
# final promovida está fuera de esa carpeta y nunca debe darse de baja aquí. Una
# ruta de staging ya borrada sí se da de baja (lsregister -u acepta rutas inexistentes).
# Es limpieza no fatal: si lsregister falla, el borrado del staging sigue adelante.
dar_de_baja_staging() {
    [ -n "$1" ] || return 0
    if [ -n "${2:-}" ] && [ "$(dirname -- "$2")" = "$1" ]; then
        case "$2" in
            *.app) "$BRIDA_LSREGISTER" -u "$2" >/dev/null 2>&1 || true ;;
        esac
    fi
    if [ -d "$1" ]; then
        for app in "$1"/*.app; do
            [ -e "$app" ] || continue
            "$BRIDA_LSREGISTER" -u "$app" >/dev/null 2>&1 || true
        done
    fi
}
