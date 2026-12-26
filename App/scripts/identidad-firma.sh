#!/bin/sh
# identidad-firma.sh — identidad de firma de Brida y su requisito designado.
#
# TCC ancla los permisos de una app (entre ellos el acceso a un volumen
# extraíble) a su requisito designado. Con firma estable ese requisito es
#   identifier "…" and certificate leaf = H"…"
# y se conserva entre compilaciones mientras el llavero y su certificado sean
# los mismos. Con firma ad hoc es `cdhash H"…"`: cambia con cada binario y macOS
# vuelve a pedir el permiso. Estas funciones leen el requisito y deciden si dos
# compilaciones son la misma app para TCC; no firman nada salvo
# `identidad_hoja`, que usa una copia desechable de /usr/bin/true.

# identidad_requisito <app> — requisito designado que macOS evalúa para TCC, o
# vacío si la app no tiene firma legible.
identidad_requisito() {
    [ -n "${1:-}" ] || return 1
    /usr/bin/codesign -d -r- "$1" 2>&1 |
        /usr/bin/sed -n 's/^#\{0,1\} *designated => //p' |
        /usr/bin/head -1
}

# identidad_estable <requisito> — cierto si el requisito ancla en el certificado
# y no en el cdhash. `cdhash H"…"` (firma ad hoc) no identifica la app entre
# compilaciones, así que no hay permiso que conservar.
identidad_estable() {
    case "${1:-}" in
        *'certificate leaf'*) return 0 ;;
    esac
    return 1
}

# identidad_compatible <anterior> <nuevo> — cierto si la app nueva conserva la
# identidad de la anterior. Sin identidad anterior estable no se pierde nada:
# cualquier firma estable es compatible con una app ad hoc o sin requisito.
identidad_compatible() {
    identidad_estable "${1:-}" || return 0
    [ "${1:-}" = "${2:-}" ]
}

# identidad_esperada <identificador> <hoja> — requisito canónico que se incrusta
# al firmar: anclado al certificado y al identificador, nunca al cdhash.
identidad_esperada() {
    printf 'identifier "%s" and certificate leaf = H"%s"\n' "${1:-}" "${2:-}"
}

# identidad_esperada_distribucion <identificador> <equipo> — requisito de una app
# publicada: cualquier Developer ID vigente de ese equipo, con la cadena de Apple.
identidad_esperada_distribucion() {
    printf 'identifier "%s" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = %s\n' \
        "${1:-}" "${2:-}"
}

# identidad_requisito_sellado <identificador> <tipo> <valor> — requisito que cumple una app firmada con la identidad
# que declara en `BridaIdentidadFirma` de su Info.plist. Es el mismo que construye el backend (`firmas_registro._requisito_firma`).
identidad_requisito_sellado() {
    case "${2:-}" in
        equipo) printf 'identifier "%s" and anchor apple generic and certificate leaf[subject.OU] = "%s"\n' "$1" "$3" ;;
        certificado|proyecto) printf 'identifier "%s" and certificate leaf = H"%s"\n' "$1" "$3" ;;
        adhoc) printf 'identifier "%s"\n' "$1" ;;
        *) return 1 ;;
    esac
}

# identidad_guardar_requisito <requisito> <fichero> — escribe el
# fichero que `codesign --requirements` incrusta. El prefijo `designated =>` es
# obligatorio: sin él codesign rechaza el requisito («unexpected token»).
identidad_guardar_requisito() {
    printf 'designated => %s\n' "${1:?falta el requisito}" > "${2:?falta el fichero de requisitos}"
}

# identidad_firmar_sonda <identidad> <llavero> — firma una copia desechable de
# /usr/bin/true con esa identidad y escribe en la salida su directorio. El
# llamador lo borra. Es el único sitio que firma para medir una identidad.
identidad_firmar_sonda() {
    _brida_dir="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/brida-identidad.XXXXXX")" || return 1
    if ! /bin/cp /usr/bin/true "$_brida_dir/sonda" 2>/dev/null; then
        /bin/rm -rf "$_brida_dir"
        return 1
    fi
    if ! _brida_salida="$(/usr/bin/codesign --force --sign "${1:-}" --keychain "${2:-}" \
            --timestamp=none "$_brida_dir/sonda" 2>&1)"; then
        printf 'identidad_firmar_sonda: codesign no pudo firmar con «%s»: %s\n' \
            "${1:-}" "$_brida_salida" >&2
        /bin/rm -rf "$_brida_dir"
        return 1
    fi
    printf '%s\n' "$_brida_dir"
}

# identidad_hoja <identidad> <llavero> — SHA-1 del certificado con el que firma
# codesign para esa identidad. Se mide firmando una copia desechable: el nombre
# del certificado no basta para saber cuál elige la herramienta.
identidad_hoja() {
    _brida_dir="$(identidad_firmar_sonda "${1:-}" "${2:-}")" || return 1
    _brida_requisito="$(identidad_requisito "$_brida_dir/sonda")"
    /bin/rm -rf "$_brida_dir"
    printf '%s\n' "$_brida_requisito" |
        /usr/bin/sed -n 's/.*certificate leaf = H"\([0-9a-f]*\)".*/\1/p'
}

# identidad_team_id <identidad> <llavero> — TeamIdentifier con el que firma esa
# identidad, o «not set» si no tiene equipo (certificado local «Brida local» o
# firma ad hoc). Se mide en la copia desechable firmada con esa identidad.
identidad_team_id() {
    _brida_dir="$(identidad_firmar_sonda "${1:-}" "${2:-}")" || return 1
    if ! _brida_info="$(/usr/bin/codesign -dv "$_brida_dir/sonda" 2>&1)"; then
        printf 'identidad_team_id: codesign no pudo leer la copia firmada con «%s»: %s\n' \
            "${1:-}" "$_brida_info" >&2
        /bin/rm -rf "$_brida_dir"
        return 1
    fi
    _brida_equipo="$(printf '%s\n' "$_brida_info" | /usr/bin/sed -n 's/^TeamIdentifier=//p' | /usr/bin/head -1)"
    /bin/rm -rf "$_brida_dir"
    if [ -z "$_brida_equipo" ]; then
        printf 'identidad_team_id: codesign no informó TeamIdentifier para «%s»\n' "${1:-}" >&2
        return 1
    fi
    printf '%s\n' "$_brida_equipo"
}

# identidad_equipo_valido <equipo> — cierto si tiene el formato de un Team ID de
# Apple: diez caracteres alfanuméricos en mayúsculas o dígitos. «not set», vacío
# o cualquier otro valor no lo cumplen.
identidad_equipo_valido() {
    case "${1:-}" in
        [A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]) return 0 ;;
    esac
    return 1
}

# metadatos_intents_incluir <equipo> — cierto si el bundle debe llevar
# Metadata.appintents. Decisión por TeamIdentifier real, no por bundle ID: en
# las trazas del sistema los rechazos de linkd aparecen sin Team ID con o sin
# metadatos, así que sin equipo no se incrustan.
metadatos_intents_incluir() {
    identidad_equipo_valido "${1:-}"
}

# identidad_errores_compatibilidad <anterior> <nuevo> — mensaje de error para
# una identidad que cambiaría el permiso de TCC, o vacío si son compatibles.
identidad_errores_compatibilidad() {
    identidad_compatible "${1:-}" "${2:-}" && return 0
    printf 'la app nueva no conserva la identidad de firma de la instalada\n'
    printf '  antes: %s\n' "${1:-}"
    printf '  ahora: %s\n' "${2:-}"
    printf 'TCC ancla el permiso del volumen extraíble a ese requisito: al cambiarlo,\n'
    printf 'macOS volverá a pedirlo. Conserva el llavero de firma y su certificado.\n'
}
