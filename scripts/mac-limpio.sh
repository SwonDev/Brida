#!/bin/sh
# Ejecuta órdenes de una Brida.app como si el Mac acabara de instalarse: carpeta personal vacía, PATH mínimo y sin
# acceso a Homebrew, a las herramientas de Xcode ni a los datos de quien desarrolla. No toca servicios ni el llavero.
#
#   scripts/mac-limpio.sh                          comprobación completa con la app instalada
#   scripts/mac-limpio.sh <Brida.app>              la misma con otra copia
#   scripts/mac-limpio.sh <Brida.app> capacidades  solo la puesta en marcha, de un Mac vacío a un resultado de cada capacidad
#   scripts/mac-limpio.sh <Brida.app> recomendados  solo que Recomendados se llene y se renueve sin que nadie lo pida
#   scripts/mac-limpio.sh <Brida.app> recorrido    solo el camino de la biblioteca a la primera respuesta
#   scripts/mac-limpio.sh <Brida.app> averias      solo lo que pasa al romper algo a propósito
#   scripts/mac-limpio.sh <Brida.app> actualizacion  solo que se actualice sola, y que nunca se quede sin Brida
#   scripts/mac-limpio.sh <Brida.app> <orden…>     una orden suelta, relativa a Contents/Resources
#
# Las partes van de una en una: a la vez, sus motores de mentira se quitan los puertos.
#
# La comprobación completa se hace sin red y dos veces: con la app en una ruta corriente y en otra con espacios.
# Después recorre lo que hace una persona nueva hasta su primera respuesta, con una descarga y un motor simulados, y la
# puesta en marcha entera, con un servidor de modelos y unos motores de mentira (`mac-limpio-capacidades.py`).
set -eu
guion=$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")
app=${1:-$HOME/Applications/Brida.app}
[ $# -gt 0 ] && shift
[ -d "$app/Contents/Resources" ] || { echo "mac-limpio: no encuentro $app" >&2; exit 2; }
app=$(cd "$app" && pwd -P)
casa_real=$(cd "$HOME" && pwd -P)
base=$(mktemp -d /private/tmp/brida-mac-limpio.XXXXXX)
# Las tareas que registra el recorrido completo corren de verdad: se paran antes de borrar su carpeta.
terminar() {
    perfil=$base/perfil.sb   # el del recorrido solo deja parar lo que se lanzó en la misma orden
    for montado in $disco; do hdiutil detach "$montado" -force > /dev/null 2>&1 || true; done
    [ ! -x "$casa/.local/bin/launchctl" ] || limpio "$casa/.local/bin/launchctl" terminar-todo || true
    parar "$base/"
    rm -rf "$base" 2>/dev/null || { sleep 1; rm -rf "$base"; }
}
# Para por su PID los servicios que sigan encendidos con un programa de la carpeta `$1`.
parar() {
    for pid in $(ps -axo pid=,command= | carpeta=$1 awk 'index($0, ENVIRON["carpeta"]) { print $1 }'); do
        kill "$pid" 2>/dev/null || true
    done
}
casa=$base
disco=
guiones=$base/guiones
trap terminar EXIT
trap 'exit 1' INT TERM
cat > "$base/perfil.sb" <<P
(version 1)
(allow default)
(deny file-read* file-write* process-exec
  (subpath "$casa_real") (subpath "/opt/homebrew") (subpath "/usr/local")
  (subpath "/Library/Developer") (subpath "/Applications/Xcode.app") (regex #"^/Volumes/[^/]"))
(deny process-exec (literal "/usr/bin/python3") (regex #"/Python\.framework/.*/python3[^/]*$"))
(deny process-exec (literal "/usr/bin/git") (literal "/usr/bin/cc") (literal "/usr/bin/c++") (literal "/usr/bin/clang")
  (literal "/usr/bin/clang++") (literal "/usr/bin/gcc") (literal "/usr/bin/g++") (literal "/usr/bin/make")
  (literal "/usr/bin/swift") (literal "/usr/bin/swiftc") (literal "/usr/bin/xcrun") (literal "/usr/bin/xcodebuild"))
(deny process-exec (literal "/bin/launchctl") (literal "/usr/bin/security") (literal "/usr/bin/osascript"))
(deny mach-lookup (global-name "com.apple.SecurityServer"))
P
{ cat "$base/perfil.sb"; echo '(deny network-outbound (remote ip))(allow network-outbound (remote ip "localhost:*"))'; } \
    > "$base/perfil-sin-red.sb"
perfil=$base/perfil.sb
mkdir "$guiones" "$base/centinelas"
# En un Mac sin herramientas de Xcode estos programas existen, pero solo abren el aviso que ofrece instalarlas: Brida no puede
# ni rozarlos. El perfil los veta y estos apuntan quién los pide.
for programa in git cc c++ clang clang++ gcc g++ make swift swiftc xcrun xcodebuild; do
    printf '#!/bin/sh\necho "%s $* (desde $PWD)" >> "%s"\nexit 1\n' "$programa" "$base/pedidos-a-xcode" > "$base/centinelas/$programa"
done
chmod +x "$base/centinelas/"*
cp "$(dirname "$guion")"/mac-limpio-*.py "$(dirname "$guion")"/mac_limpio_*.py "$guiones/"
# Deja lista una copia de la app en `$1` con su propia carpeta personal vacía. La app se copia para que el veto a la
# carpeta personal real pueda ser completo.
preparar() {
    instalada=$1/Brida.app; casa=$1/casa
    mkdir -p "$casa/tmp" "$casa/Library"
    cp -Rc "$app" "$instalada" 2>/dev/null || cp -R "$app" "$instalada"
    recursos=$instalada/Contents/Resources
}
# Lo mismo, con una copia que se puede cambiar: deja de estar firmada como la que se publica.
preparar_editable() {
    preparar "$1"
    chmod -R u+w "$instalada"
}
# La lleva a Aplicaciones, donde registra sus tareas.
en_aplicaciones() {
    mkdir -p "$casa/Applications"
    mv "$instalada" "$casa/Applications/Brida.app"
    instalada=$casa/Applications/Brida.app; recursos=$instalada/Contents/Resources
}
limpio() {
    (cd / && sandbox-exec -f "$perfil" env -i HOME="$casa" TMPDIR="$casa/tmp" \
        PATH="$base/centinelas:/usr/bin:/bin:/usr/sbin:/sbin" LANG=es_ES.UTF-8 USER=persona LOGNAME=persona "$@")
}
parte=${1:-todo}
case "$parte" in
    todo|capacidades|recorrido|averias|recomendados|actualizacion) ;;
    *)  preparar "$base"
        shift
        limpio "$recursos/$parte" "$@"
        exit $? ;;
esac
fallos=0
resultado() { # $1 0 si va bien, $2 nombre, $3 detalle del fallo
    if [ "$1" = 0 ]; then echo "bien   $2"; else echo "FALLA  $2: $3"; fallos=$((fallos + 1)); fi
}
# comprobar <nombre> <texto que debe aparecer en la salida, o vacío> <orden…>; la entrada estándar pasa a la orden
comprobar() {
    nombre=$1 esperado=$2; shift 2
    rc=0; limpio "$@" > "$base/salida" 2> "$base/error" || rc=$?
    [ "$rc" != 0 ] || /usr/bin/grep -qF -- "$esperado" "$base/salida" || rc="0, sin «$esperado»"
    resultado "$rc" "$nombre" "rc=$rc $(tail -c 600 "$base/error" | tr '\n' ' ')"
}
comprobar_app() {
    b=$recursos/backend/bin
    python=$recursos/python/bin/python3
    rc=1; limpio /bin/sh -c 'python3 -c 1' > /dev/null 2>&1 || rc=0
    resultado "$rc" "el Mac no tiene otro Python" "python3 del sistema responde"
    comprobar "estado de la app" '"modelos"' "$b/modelos-control" estado-app --json
    comprobar "catálogo de operaciones" '"operaciones"' "$b/modelos-control" operaciones --json
    echo '{}' | comprobar "primera ejecución" '"version_contrato"' "$b/modelos-control" primera-ejecucion detectar --json-stdin
    comprobar "diagnóstico" '"diagnosticos"' "$b/modelos-control" diagnosticar --json
    comprobar "piezas de base" '"python-app"' "$b/modelos-control" base estado --json
    comprobar "catálogo de modelos" '' "$b/mcode-catalogo"
    comprobar "sincronización de modelos" 'sin modelos que catalogar' "$b/modelos-sincronizar"
    # Las bibliotecas que la persona instale para su propio Python no pueden tapar las de la app.
    ajenas=$casa/.local/lib/python$(limpio "$python" -c 'import sys; print("%d.%d" % sys.version_info[:2])')/site-packages
    mkdir -p "$ajenas"
    for biblioteca in huggingface_hub yaml PIL; do echo 'raise SystemExit("biblioteca ajena")' > "$ajenas/$biblioteca.py"; done
    comprobar "bibliotecas del intérprete" 'bien' "$python" -c 'import huggingface_hub, PIL.Image, pypdfium2, yaml; print("bien")'
    comprobar "el intérprete de la app descarga los modelos" 'bien' "$python" -c 'import sys; sys.path.insert(0, sys.argv[1])
from gestor_modelos import hf
print("bien" if hf._python_hf() == sys.executable else hf._python_hf())' "$recursos/backend"
    echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"mac-limpio","version":"1"}}}' |
        comprobar "servidor MCP" '"serverInfo"' /bin/sh -c 'cd "$1" && exec python/bin/python3 -B -m brida_mcp' sh "$recursos"
    # La persona elige guardar sus modelos en este Mac, como en la primera pantalla.
    comprobar "la biblioteca en este Mac queda lista" 'conectada' "$python" -c 'import json, os, subprocess, sys
sys.path.insert(0, sys.argv[1])
def pedir(verbo, datos):
    orden = [os.path.join(sys.argv[1], "bin", "modelos-control"), "primera-ejecucion", verbo, "--json-stdin"]
    return json.loads(subprocess.run(orden, input=json.dumps(datos), capture_output=True, text=True).stdout)
biblioteca = os.path.join(os.environ["HOME"], "Brida", "AI")
raices = pedir("detectar", {"biblioteca": biblioteca})["raices"]["propuesta"]
salida = pedir("guardar", {"confirmado": True, "raices": {raiz["clave"]: raiz["ruta"] for raiz in raices}})
from gestor_modelos import almacenamiento_config, rutas
print("conectada" if rutas.NVME == biblioteca and almacenamiento_config.almacen_conectado(biblioteca) else salida)' \
        "$recursos/backend"
    # Al guardar se instala «Acceso almacenamiento», que trabaja siempre en la carpeta de la cuenta: aquí, la de quien prueba.
    rm -rf "$casa/Applications/Acceso almacenamiento.app"
    # Se añade una descarga por el mismo camino que la app. Sin red termina en fallo, pero solo si el trabajador arrancó.
    comprobar "descarga en la cola" 'encolada' "$python" -c 'import sys; sys.path.insert(0, sys.argv[1])
from gestor_modelos import descargas, hf
descargas.encolar(hf.parsear_entrada("org/modelo-de-prueba"))
descargas.lanzar_trabajador(); print("encolada")' "$recursos/backend"
    intentos=0
    until limpio "$b/modelos-control" descargas > "$base/cola" 2>/dev/null && /usr/bin/grep -q '"estado": *"fallido"' "$base/cola"; do
        intentos=$((intentos + 1)); [ "$intentos" -lt 30 ] || break
        sleep 1
    done
    [ "$intentos" -lt 30 ] && rc=0 || rc=1
    resultado "$rc" "el trabajador de descargas atiende la cola" "$(head -c 300 "$base/cola")"
    # Lo que falta en este Mac se cuenta con su nombre, para que la app ofrezca instalarlo.
    comprobar "herramientas que faltan" '"id": "ffmpeg", "instalada": false' "$b/modelos-control" base piezas --json
    comprobar "un motor de Python se instala sin Homebrew" 'motor instalado' "$python" -B "$guiones/mac-limpio-motor.py" "$recursos/backend"
    restos=$(find "$instalada/Contents" -type f -exec /usr/bin/awk 'FNR == 1 { if (/^#!.*\/(opt\/homebrew|usr\/local)\//) print FILENAME; nextfile }' {} + 2>/dev/null || true)
    [ -z "$restos" ] && rc=0 || rc=1
    resultado "$rc" "ningún programa fija un intérprete de Homebrew" "$restos"
    rc=0; codesign --verify --deep --strict "$instalada" 2> "$base/error" || rc=$?
    resultado "$rc" "la firma sigue intacta tras usarla" "$(head -c 200 "$base/error")"
}
# La misma app firmada sin certificado y fuera de Aplicaciones, como la deja quien la compila en su Mac.
comprobar_sin_certificado() {
    preparar_editable "$base/sin certificado"
    plist=$instalada/Contents/Info.plist
    /usr/libexec/PlistBuddy -c 'Set :BridaIdentidadFirma:tipo adhoc' -c 'Set :BridaIdentidadFirma:valor ' "$plist"
    codesign --force --sign - "$instalada" 2> "$base/error"
    comprobar "sin certificado, sus confirmaciones firmadas valen" 'confirmaciones aceptadas' \
        "$recursos/python/bin/python3" -B "$guiones/mac-limpio-firma.py" "$recursos/backend"
}
# Sin red, y sin poder parar ningún proceso de este Mac ni hablar con sus gestores, que son de otra persona. El veto va por puertos y nombres
# porque en un mismo perfil macOS no combina «solo localhost» con «localhost menos estos puertos».
perfil_apartado() {
    { cat "$base/perfil.sb"
      for puerto in 80 443 8790 8791 8792 8793 8794 8795 8796 8797 8798 8799 8800 8801; do
          echo "(deny network-outbound (remote ip \"*:$puerto\"))"
      done
      echo '(deny network-outbound (literal "/private/var/run/mDNSResponder"))'
      echo '(deny signal)(allow signal (target self) (target same-sandbox))'; }
}
# Todo lo que hace una persona hasta su primera respuesta: elegir dónde guardar los modelos, descargar uno, verlo en el
# catálogo y preguntarle desde otro programa y desde el Asistente. La app está en Aplicaciones, donde registra sus tareas.
comprobar_recorrido() {
    preparar_editable "$base/recorrido"
    en_aplicaciones
    mkdir -p "$casa/.local/bin"
    printf '#!/bin/sh\nexec "%s" -B "%s" "%s" "$@"\n' "$recursos/python/bin/python3" "$guiones/mac-limpio-launchd.py" \
        "$base/tareas" > "$casa/.local/bin/launchctl"
    chmod +x "$casa/.local/bin/launchctl"
    perfil_apartado > "$base/perfil-recorrido.sb"
    perfil=$base/perfil-recorrido.sb
    comprobar "de la primera pantalla a la primera respuesta" 'recorrido completo' \
        "$recursos/python/bin/python3" -B "$guiones/mac-limpio-recorrido.py" "$recursos/backend"
    sed 's/^/       · /' "$base/salida"
}
# Todo lo que se elige en la puesta en marcha, instalado y usado una vez. Cambia el catálogo por uno de pesos diminutos: usa
# su propia copia de la app.
comprobar_capacidades() {
    preparar_editable "$base/capacidades"
    # `ps` es de root y no arranca aislado; el recorrido solo enseña a Brida los procesos de esta copia.
    { cat "$base/perfil-sin-red.sb"; echo '(allow process-exec (literal "/bin/ps") (with no-sandbox))'; } > "$base/perfil-capacidades.sb"
    perfil=$base/perfil-capacidades.sb
    comprobar "de un Mac vacío a un resultado de cada capacidad" 'cada capacidad da un resultado' \
        "$recursos/python/bin/python3" -B "$guiones/mac-limpio-capacidades.py" "$recursos/backend"
    cat "$base/salida"
    parar "$base/capacidades/"
}
# Nadie abre Recomendados ni pulsa nada: la lista tiene que aparecer y renovarse por su cuenta.
comprobar_recomendados() {
    preparar "$base/recomendados"
    mkdir -p "$casa/.local/bin"
    printf '#!/bin/sh\nexit 0\n' > "$casa/.local/bin/launchctl"
    chmod +x "$casa/.local/bin/launchctl"
    { cat "$base/perfil-sin-red.sb"; echo '(allow process-exec (literal "/bin/ps") (with no-sandbox))'; } > "$base/perfil-recomendados.sb"
    perfil=$base/perfil-recomendados.sb
    comprobar "Recomendados se llena y se renueva solo" 'recomendados al día' \
        "$recursos/python/bin/python3" -B "$guiones/mac-limpio-recomendados.py" "$recursos/backend"
    cat "$base/salida"
}
# Lo que pasa al borrar un motor o una tarea, dañar un modelo, ocupar el puerto o desconectar el disco de los modelos, que es
# una imagen propia y se quita al terminar.
comprobar_averias() {
    preparar_editable "$base/averias"
    en_aplicaciones
    disco=/Volumes/$(basename "$base" | tr . -)
    hdiutil create -quiet -size 60g -type SPARSE -fs APFS -volname "$(basename "$disco")" "$base/disco.sparseimage"
    hdiutil attach -quiet "$base/disco.sparseimage" -nobrowse
    { perfil_apartado
      echo "(allow file-read* file-write* process-exec (subpath \"$disco\"))"
      echo '(allow process-exec (literal "/bin/ps") (literal "/usr/bin/hdiutil") (with no-sandbox))'; } > "$base/perfil-averias.sb"
    perfil=$base/perfil-averias.sb
    comprobar "lo que se rompe a propósito se detecta, se explica y se repara" 'todo lo roto se ha reparado' \
        "$recursos/python/bin/python3" -B "$guiones/mac-limpio-averias.py" "$recursos/backend" "$disco" "$base/disco.sparseimage"
    cat "$base/salida"
    parar "$base/averias/"
}
# De la 0.1.0 a la 0.1.1 con paquetes hechos como los que se publican y un servidor de este Mac que hace de repositorio. La
# ventana de Brida se abre de verdad: sale unos segundos en la pantalla de quien prueba.
comprobar_actualizacion() {
    paquetes=$base/actualizacion; app_del_repositorio=$(dirname "$guion")/../App
    mkdir -p "$paquetes/personas" "$paquetes/Library/Preferences"
    repositorio=$(/usr/bin/python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
    rc=0; "$app/Contents/Resources/python/bin/python3" -B "$guiones/mac-limpio-paquetes.py" "$app" "$paquetes" \
        "$app_del_repositorio" "$repositorio" > "$base/salida" 2> "$base/error" || rc=$?
    resultado "$rc" "los paquetes de la 0.1.0 y la 0.1.1 se hacen y se sellan como los publicados" "$(tail -c 900 "$base/error")"
    [ "$rc" = 0 ] || return 0
    pequeno=/Volumes/$(basename "$base" | tr . -)-pequeno
    disco="$pequeno $pequeno-dmg"
    hdiutil create -quiet -size 6g -type SPARSE -fs APFS -volname "$(basename "$pequeno")" "$base/pequeno.sparseimage"
    hdiutil attach -quiet "$base/pequeno.sparseimage" -nobrowse
    # El dmg de la 0.1.1 monta otra Brida; para «abierta desde el dmg» hace falta el de la que ya se tiene.
    hdiutil create -quiet -fs APFS -format UDRO -srcfolder "$paquetes/instalada" -volname "$(basename "$pequeno")-dmg" "$base/abierta.dmg"
    hdiutil attach -quiet "$base/abierta.dmg" -nobrowse -readonly
    casa=$paquetes; recursos=$paquetes/instalada/Brida.app/Contents/Resources
    { perfil_apartado
      echo "(allow file-read* file-write* process-exec (subpath \"$pequeno\") (subpath \"$pequeno-dmg\"))"
      echo '(allow process-exec (literal "/bin/ps") (with no-sandbox))'; } > "$base/perfil-actualizacion.sb"
    perfil=$base/perfil-actualizacion.sb
    comprobar "Brida se actualiza sola y, si algo falla, sigue la que había" 'nunca se queda sin Brida' \
        "$recursos/python/bin/python3" -B "$guiones/mac-limpio-actualizacion.py" "$paquetes" "$repositorio" "$pequeno" "$@"
    cat "$base/salida"
    parar "${paquetes#/private}/"   # la que abre el relevo lleva la ruta sin «/private»
    parar "$pequeno/"
    for montado in $disco; do hdiutil detach "$montado" -force > /dev/null 2>&1 || true; done
    disco=""
    # macOS guarda en la cuenta de quien prueba dónde estaba la ventana de estas copias, con su identificador propio.
    defaults delete dev.swon.brida.actualizacion > /dev/null 2>&1 || true
    rm -f "$casa_real/Library/Preferences/dev.swon.brida.actualizacion.plist"
}
toca() { [ "$parte" = todo ] || [ "$parte" = "$1" ]; }
if [ "$parte" = todo ]; then
    perfil=$base/perfil-sin-red.sb
    for lugar in "$base/corriente" "$base/con espacios"; do
        echo "== app en «$(basename "$lugar")»"
        preparar "$lugar"
        comprobar_app
    done
    echo "== app sin certificado"
    comprobar_sin_certificado
fi
if toca recomendados; then
    echo "== recomendados"
    comprobar_recomendados
fi
if toca capacidades; then
    echo "== puesta en marcha"
    comprobar_capacidades
fi
if toca actualizacion; then
    echo "== se actualiza sola"
    [ $# -gt 0 ] && shift
    comprobar_actualizacion "$@"
fi
if toca averias; then
    echo "== se rompe a propósito"
    comprobar_averias
fi
# El último, porque sus tareas siguen en marcha hasta que termina el guion.
if toca recorrido; then
    echo "== de la biblioteca a la primera respuesta"
    comprobar_recorrido
fi
[ -s "$base/pedidos-a-xcode" ] && rc=1 || rc=0
resultado "$rc" "nada pide las herramientas de Xcode" "$(sort "$base/pedidos-a-xcode" 2>/dev/null | uniq -c | head -8)"
[ "$fallos" = 0 ] && echo "mac-limpio: todo en verde" || echo "mac-limpio: $fallos fallos"
[ "$fallos" = 0 ]
