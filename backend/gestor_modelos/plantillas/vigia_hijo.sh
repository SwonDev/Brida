# Para el proceso $1 cuando muere quien lo arrancó. macOS no ata la vida de un proceso a la de su padre, y un motor huérfano son
# decenas de GB que nadie devuelve. Quien lo arranca tiene abierta la entrada de este guion: se cierra sola al morir, aunque sea con
# `kill -9`. Lo usan `atado.py`, `servidor/atado.rs` y el servicio del chat.
# En UTC: con la hora local, un cambio de zona haría pasar por otro al mismo proceso.
export PATH=/usr/bin:/bin LC_ALL=C TZ=UTC0

# Quién es: «PID hora de inicio». Con la hora, un número de proceso reutilizado no se confunde con el suyo.
n=0
while [ -z "${suyos:=$(ps -p "$1" -o pid=,lstart= | awk '{ $1 = $1; print }')}" ]; do
    n=$((n+1))
    [ "$n" -lt 20 ] && kill -0 "$1" 2>/dev/null || exit 0
    sleep 0.25
done

# Ya sé a quién vigilo: aviso a quien me arrancó (`atado.py` lee esta línea) para que no dependa de un reloj.
printf 'listo\n'

# Los que siguen en pie de `$suyos` y su familia, uno por línea: los hijos que siguen en su mismo grupo y, si uno encabeza el suyo, el
# grupo entero. Es lo que alcanza el cierre normal: el que se fue a otra sesión tiene vida propia. Falla si no hay tabla que mirar.
familia() {
    { printf '%s\n--\n' "$suyos"; ps -axo stat=,ppid=,pgid=,pid=,lstart=; } | awk '
        $0 == "--" { tabla = 1; next }
        !tabla { conocidos[$0]; next }
        { filas++ }
        $1 !~ /^Z/ { pid = $4; padre[pid] = $2; grupo[pid] = $3; $1 = $2 = $3 = ""; sub(/^ +/, ""); quien[pid] = $0 }
        END {
            for (p in quien) if (quien[p] in conocidos) { suyo[p]; suyos[grupo[p]]; if (grupo[p] == p) entero[p] }
            do {
                antes = total; total = 0
                for (p in quien) {
                    if (grupo[p] in entero || (padre[p] in suyo && grupo[p] in suyos)) suyo[p]
                    total += p in suyo
                }
            } while (total != antes)
            for (p in suyo) print quien[p]
            exit !filas
        }'
}

while read -r _; do :; done

# TERM a todos y, a los diez segundos, KILL a los que queden.
senal=TERM n=0
while [ "$n" -lt 80 ]; do
    [ "$n" -ne 40 ] || senal=KILL
    if quedan=$(familia); then
        [ -n "$quedan" ] || exit 0
        suyos=$quedan
        [ -z "$senal" ] || printf '%s\n' "$suyos" | while read -r pid _; do kill -"$senal" "$pid" 2>/dev/null; done
        [ "$senal" = KILL ] || senal=
    fi
    n=$((n+1))
    sleep 0.25
done
