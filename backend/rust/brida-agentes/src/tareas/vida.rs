//! Qué le pasa a una tarea que ya ha empezado, según lo que cuentan su programa y su cuidador.

use super::conciliar::{Senal, Visto};
use super::recado::Recado;
use super::repaso::PasoRepaso;
use super::{Accion, Causa, Fase, Motivo, Paso, Que, Tarea};
use crate::canal::Canal;
use crate::pulso::Pulso;

/// Lo que se espera a que un programa dé señales de vida tras tocarle.
const ABRIR_S: u64 = 180;
/// Lo que pasa hasta pedirlo otra vez, si no hay ninguna sesión suya abriéndose.
const REPETIR_S: u64 = 10;
/// Lo que puede estar sin hacer nada antes de decirlo.
const QUIETA_S: u64 = 600;
/// Lo que puede estar sin hacer nada antes de cerrarlo: la primera vez se abre otra vez, y la segunda se para.
const COLGADA_S: u64 = 2 * 3_600;
/// Lo que puede durar un turno, aunque no pare de hacer cosas.
const TURNO_S: u64 = 24 * 3_600;
/// Lo que se da a hacer una copia.
const COPIAR_S: u64 = 2 * 3_600;
/// Lo que se espera a que se cierre del todo un programa antes de decir que no se ha podido.
const CERRAR_S: u64 = 600;
/// Lo que puede llevar un paso del repaso, con sus intentos. Cada uno tiene además su plazo.
const PASO_S: u64 = 4 * 3_600;

/// Pone al día una tarea. Lo que está en la cola o acabado no cambia aquí.
pub(super) fn seguir(tarea: &mut Tarea, visto: &Visto) -> Option<Accion> {
    let viva = visto.viva(tarea);
    // En la cola no puede quedar abierto el de antes: hasta que se cierre no le toca.
    let por_empezar = Que::es_por_empezar(&tarea.fase);
    let estorba =
        viva == Some(true) && (matches!(tarea.fase, Fase::EnEspera { .. }) || por_empezar);
    if tarea.por_descartar || tarea.al_cerrar.is_some() || estorba {
        dejar_de_cerrar(tarea, visto);
    } else {
        tarea.cerrando_desde = None;
    }
    if tarea.por_descartar || tarea.fase.acabada() {
        return (viva == Some(true)).then(|| cerrar(tarea));
    }
    match tarea.fase {
        Fase::Preparando { paso } => preparar(tarea, paso, viva, visto),
        // Tampoco la que espera a que la persona diga que empiece, aunque puede quedar abierto el de antes.
        _ if por_empezar => (viva == Some(true)).then(|| cerrar(tarea)),
        // La que espera por otra descartada no ha empezado: no hay programa que echar de menos.
        Fase::EnCarpeta
        | Fase::Descartada
        | Fase::TeEspera {
            que: Que::Descartada { .. },
        } => None,
        Fase::Trabajando | Fase::TeEspera { .. } | Fase::Lista { .. } => {
            let accion = match viva {
                Some(true) => escuchar(tarea, visto),
                Some(false) => {
                    acabar(tarea, visto);
                    None
                }
                None => None,
            };
            accion
                .or_else(|| colgada(tarea, viva, visto))
                .or_else(|| guardar(tarea, visto))
        }
        Fase::Repasando { .. } => repasar(tarea, viva, visto),
        // Al pedir que siga o que pare puede quedar abierto el de antes.
        Fase::EnEspera { .. }
        | Fase::Parada {
            causa:
                Causa::Pedida
                | Causa::Modelo
                | Causa::Servicio { .. }
                | Causa::Colgada
                | Causa::NoAcaba
                | Causa::SinCerrar,
        } => (viva == Some(true)).then(|| cerrar(tarea)),
        Fase::Parada { .. } => {
            reanimar(tarea, viva, visto);
            None
        }
    }
}

fn cerrar(tarea: &Tarea) -> Accion {
    Accion::Cerrar {
        id: tarea.id.clone(),
    }
}

/// Lleva demasiado cerrándose, para descartarla, para cambiar su copia o para volver a empezar: se deja de intentar y se dice.
fn dejar_de_cerrar(tarea: &mut Tarea, visto: &Visto) {
    let desde = *tarea.cerrando_desde.get_or_insert(visto.ahora);
    if visto.lleva(desde) < CERRAR_S {
        return;
    }
    tarea.por_descartar = false;
    tarea.al_cerrar = None;
    let causa = Causa::SinCerrar;
    tarea.pasar(Fase::Parada { causa }, visto.ahora);
}

/// Lo que trabaja sin fin no deja sitio a las demás ni se lo dice a nadie.
fn colgada(tarea: &mut Tarea, viva: Option<bool>, visto: &Visto) -> Option<Accion> {
    if tarea.fase != Fase::Trabajando {
        return None;
    }
    let activa = visto.pulso(tarea).map_or(0, |p| p.ultima_actividad);
    let causa = if visto.lleva(tarea.desde) >= TURNO_S {
        Causa::NoAcaba
    } else if visto.lleva(tarea.desde.max(activa)) < COLGADA_S {
        return None;
    } else if !tarea.reintentos.programa {
        tarea.reintentos.programa = true;
        let motivo = Motivo::Turno;
        tarea.pasar(Fase::EnEspera { motivo }, visto.ahora);
        return (viva == Some(true)).then(|| cerrar(tarea));
    } else {
        Causa::Colgada
    };
    tarea.quieta_desde = None;
    tarea.pasar(Fase::Parada { causa }, visto.ahora);
    (viva == Some(true)).then(|| cerrar(tarea))
}

/// Ha acabado y no se repasa: se guarda igual, para poder volver ahí. Lo hace quien da los pasos del repaso.
fn guardar(tarea: &mut Tarea, visto: &Visto) -> Option<Accion> {
    if !tarea.toca_guardar() {
        return None;
    }
    if visto.lleva(tarea.desde) >= PASO_S {
        tarea.sin_guardar(visto.no_acaba("guardado_sin_acabar"), visto.ahora);
        return None;
    }
    let ocupada = visto.copia(tarea).is_some_and(|c| c.repasando);
    (!ocupada).then(|| Accion::Repasar {
        id: tarea.id.clone(),
    })
}

fn preparar(tarea: &mut Tarea, paso: Paso, viva: Option<bool>, visto: &Visto) -> Option<Accion> {
    if paso == Paso::Copia {
        if !visto.copia(tarea).is_some_and(|c| c.existe) {
            if visto.lleva(tarea.desde) >= COPIAR_S {
                let causa = visto.no_acaba("copia_sin_acabar");
                tarea.pasar(Fase::Parada { causa }, visto.ahora);
                return None;
            }
            return Some(Accion::Preparar {
                id: tarea.id.clone(),
            });
        }
        tarea.fase = Fase::Preparando {
            paso: Paso::Programa,
        };
        tarea.desde = visto.ahora;
        return Some(tarea.abrir(visto));
    }
    // Su sesión cuenta como viva desde que se empieza a abrir. Hasta que su cuidador no da señales, no está trabajando: si se diera
    // por hecho, al llegar a abrirse ya no le tocaría.
    if visto.pulso(tarea).is_some_and(Pulso::vive) {
        tarea.pasar(Fase::Trabajando, visto.ahora);
        return escuchar(tarea, visto);
    }
    // Se abrió y acabó antes de que nadie mirara.
    let acabo = visto
        .pulso(tarea)
        .is_some_and(|p| p.salida.is_some() && p.nacio != tarea.pedida.antes);
    if acabo && viva != Some(true) {
        acabar(tarea, visto);
        return None;
    }
    if visto
        .ahora
        .saturating_sub(tarea.desde.max(visto.seguido_desde))
        > ABRIR_S
    {
        let causa = Causa::NoAbre { frase: None };
        tarea.pasar(Fase::Parada { causa }, visto.ahora);
        return (viva == Some(true)).then(|| cerrar(tarea));
    }
    let hace = visto.ahora.saturating_sub(tarea.pedida.cuando);
    (viva == Some(false) && hace >= REPETIR_S).then(|| tarea.abrir(visto))
}

/// Lo que dice el programa mientras vive.
fn escuchar(tarea: &mut Tarea, visto: &Visto) -> Option<Accion> {
    let senal = visto.senal(tarea);
    let ahora = visto.ahora;
    let espera = |que| Fase::TeEspera { que };
    let programa = tarea.programa.nombre().to_owned();
    // Con el turno acabado, el agente ya no espera esa conexión: era de algo que dejó en marcha.
    let acabado = match senal {
        Some(Senal::Terminado) => true,
        Some(Senal::Libre) => tarea.ha_trabajado,
        _ => false,
    };
    if !acabado && visto.copia(tarea).is_some_and(|c| c.pregunta) {
        tarea.pasar(espera(Que::Internet), ahora);
        return None;
    }
    match senal {
        Some(Senal::Trabajando) => {
            if matches!(tarea.fase, Fase::Lista { .. }) || contestando(tarea, visto) {
                seguir_a_mano(tarea);
            }
            tarea.ha_trabajado = true;
            tarea.pasar(Fase::Trabajando, ahora);
        }
        Some(Senal::EsperaPermiso) => tarea.pasar(espera(Que::Permiso), ahora),
        Some(Senal::EsperaPregunta) => tarea.pasar(espera(Que::Pregunta), ahora),
        Some(Senal::EsperaCuenta) => tarea.pasar(espera(Que::Cuenta), ahora),
        Some(Senal::SinCupo) => {
            tarea.pasar(espera(Que::Cupo { programa }), ahora);
        }
        Some(Senal::Callado) => {
            tarea.pasar(espera(Que::Arranque { programa }), ahora);
        }
        // La ha cortado la persona, que lo tiene delante: ella dirá.
        Some(Senal::Interrumpido) => {
            seguir_a_mano(tarea);
            acabar_turno(tarea, visto);
        }
        Some(Senal::Terminado) => acabar_turno(tarea, visto),
        // Acaba de abrirse y aún no ha leído el encargo, o ya ha contestado.
        Some(Senal::Libre) if tarea.ha_trabajado => acabar_turno(tarea, visto),
        Some(Senal::Error) => return Some(fallar_modelo(tarea, ahora)),
        Some(Senal::Libre) | None => {
            // Contestó la persona, o el programa no cuenta qué hace.
            let contestado = matches!(
                tarea.fase,
                Fase::TeEspera {
                    que: Que::Internet | Que::Arranque { .. }
                }
            );
            if contestado {
                tarea.pasar(Fase::Trabajando, ahora);
            }
        }
    }
    tarea.quieta_desde = visto
        .pulso(tarea)
        .filter(|_| tarea.fase == Fase::Trabajando)
        .map(|p| p.ultima_actividad.max(tarea.desde).max(visto.seguido_desde))
        .filter(|ultima| ahora.saturating_sub(*ultima) >= QUIETA_S);
    None
}

/// Ha acabado y otro lo comprueba. Si su programa vuelve a trabajar, porque la persona le escribe en el terminal o porque ha acabado algo
/// que dejó en marcha, lo que se compruebe ya no vale: se empieza otra vez al acabar ese turno.
fn repasar(tarea: &mut Tarea, viva: Option<bool>, visto: &Visto) -> Option<Accion> {
    let senal = visto.senal(tarea);
    if viva == Some(true) && senal == Some(Senal::Trabajando) {
        // Lo que dijo de haber acabado sigue en pie.
        tarea.hablado.veces = tarea.hablado.veces.saturating_sub(1);
        tarea.ha_trabajado = true;
        tarea.pasar(Fase::Trabajando, visto.ahora);
        return None;
    }
    let toca = matches!(
        tarea.fase,
        Fase::Repasando {
            paso: PasoRepaso::Probando | PasoRepaso::Leyendo(_)
        }
    );
    if toca && visto.lleva(tarea.desde) >= PASO_S {
        tarea.dejar_el_paso(&visto.dice("repaso_sin_acabar"), visto);
        return None;
    }
    (toca && !visto.copia(tarea).is_some_and(|c| c.repasando)).then(|| Accion::Repasar {
        id: tarea.id.clone(),
    })
}

/// Espera la respuesta a una pregunta hecha por el canal.
fn contestando(tarea: &Tarea, visto: &Visto) -> bool {
    tarea.fase == Fase::TeEspera { que: Que::Pregunta } && !visto.preguntas(tarea).is_empty()
}

/// Vuelve a trabajar sin que se lo haya pedido la cola: casi siempre es la persona, que le escribe en el terminal. Puede ser también
/// algo que dejó en marcha y ha acabado, así que una pregunta sin contestar lo sigue estando, y las veces que ha vuelto solo no se
/// empiezan a contar otra vez.
fn seguir_a_mano(tarea: &mut Tarea) {
    tarea.hablado.a_mano = true;
}

/// Las preguntas que ya no hay que contestar: las de turnos anteriores, si en este pregunta otra cosa o dice que ha acabado. Lo que
/// pregunta en el mismo turno en el que acaba lo sigue queriendo saber. Va una vez por turno: con ella quedan vistas todas.
fn dejar_atras(tarea: &mut Tarea, visto: &Visto) {
    let Some(canal) = visto.copia(tarea).map(|c| &c.canal) else {
        return;
    };
    let acabo = canal.veces > tarea.hablado.veces && canal.acabo_despues;
    // Contestó en el terminal y el agente pregunta otra cosa.
    let otra = tarea.hablado.a_mano && canal.ultima > tarea.hablado.vistas;
    if acabo || otra {
        tarea.hablado.contestadas = tarea.hablado.contestadas.max(tarea.hablado.vistas);
    }
    tarea.hablado.vistas = canal.ultima;
}

/// Acaba de contestar. El silencio no cuenta como haber acabado: si no lo dice, se le pregunta una vez.
fn acabar_turno(tarea: &mut Tarea, visto: &Visto) {
    if matches!(tarea.fase, Fase::Lista { .. }) || contestando(tarea, visto) {
        return;
    }
    dejar_atras(tarea, visto);
    tras_el_turno(tarea, visto);
}

fn tras_el_turno(tarea: &mut Tarea, visto: &Visto) {
    tarea.quieta_desde = None;
    tarea.recados.leidos();
    tarea.repaso.olvidar();
    tarea.hablado.terminado = None;
    let tope = pasada_de_tope(tarea, visto).map(|causa| Fase::Parada { causa });
    let fase = if tarea.recados.hay() {
        // La persona se lo ha dicho mientras trabajaba en otra cosa.
        tope.unwrap_or(Fase::EnEspera {
            motivo: Motivo::Turno,
        })
    } else if !visto.preguntas(tarea).is_empty() {
        Fase::TeEspera { que: Que::Pregunta }
    } else if ha_terminado(tarea, visto) {
        tarea.fase_al_acabar()
    } else if let Some(parada) = tope {
        parada
    } else if tarea.recados.hay_mensajes() && !tarea.sin_permiso() {
        // Lo que le ha dicho otra tarea le llega al empezar su turno siguiente.
        Fase::EnEspera {
            motivo: Motivo::Turno,
        }
    } else if tarea.hablado.a_mano || tarea.hablado.preguntado || tarea.sin_permiso() {
        // Preguntarle si ha acabado es otro turno, y sin permiso no se gasta.
        tarea.lista_sin_repasar()
    } else {
        tarea.decir(Recado::HasAcabado, visto.ahora);
        tarea.hablado.preguntado = true;
        return;
    };
    tarea.pasar(fase, visto.ahora);
}

/// Si ha dicho que ha acabado desde la última vez que se miró. Queda atendido.
fn ha_terminado(tarea: &mut Tarea, visto: &Visto) -> bool {
    let Some(Canal {
        veces, terminado, ..
    }) = visto.copia(tarea).map(|c| &c.canal)
    else {
        return false;
    };
    if *veces <= tarea.hablado.veces {
        return false;
    }
    tarea.hablado.veces = *veces;
    tarea.hablado.terminado.clone_from(terminado);
    true
}

/// Se ha pasado de lo que puede hacer sin preguntar: no sigue hasta que la persona lo diga.
pub(super) fn pasada_de_tope(tarea: &Tarea, visto: &Visto) -> Option<Causa> {
    let pulso = visto.pulso(tarea)?;
    tarea.topes.pasados(pulso, visto.ahora)
}

/// El modelo se apagó o su gestor se reinició: la tarea vuelve a la cola, que lo enciende si cabe, y retoma la conversación.
fn fallar_modelo(tarea: &mut Tarea, ahora: u64) -> Accion {
    let fase = if tarea.reintentos.modelo {
        let programa = tarea.programa.nombre().to_owned();
        Fase::Parada {
            causa: if tarea.programa.es_de_cuenta() {
                Causa::Servicio { programa }
            } else {
                Causa::Modelo
            },
        }
    } else {
        tarea.reintentos.modelo = true;
        Fase::EnEspera {
            motivo: Motivo::Turno,
        }
    };
    tarea.pasar(fase, ahora);
    cerrar(tarea)
}

/// Su programa ya no está. La primera vez vuelve a la cola, que lo abre enseguida si hay sitio: puede haberlo cerrado macOS por
/// falta de memoria, y tras reiniciar el Mac se abrirían todos a la vez.
fn acabar(tarea: &mut Tarea, visto: &Visto) {
    tarea.quieta_desde = None;
    if matches!(tarea.fase, Fase::Lista { .. }) || contestando(tarea, visto) {
        return;
    }
    // Puede cerrarse justo después de decir algo: eso cuenta igual que si hubiera acabado el turno.
    dejar_atras(tarea, visto);
    let dicho = visto.copia(tarea).map_or(0, |c| c.canal.veces) > tarea.hablado.veces;
    if dicho || !visto.preguntas(tarea).is_empty() {
        return tras_el_turno(tarea, visto);
    }
    let salida = visto.pulso(tarea).and_then(|p| p.salida).map(|s| s.codigo);
    if salida != Some(0) && !tarea.reintentos.programa {
        tarea.reintentos.programa = true;
        let motivo = Motivo::Turno;
        tarea.pasar(Fase::EnEspera { motivo }, visto.ahora);
        return;
    }
    let causa = if salida == Some(0) {
        Causa::Cerrada
    } else {
        Causa::Programa { salida }
    };
    tarea.pasar(Fase::Parada { causa }, visto.ahora);
}

impl Que {
    /// Espera a que la persona diga que puede usar su cuenta.
    fn es_por_empezar(fase: &Fase) -> bool {
        matches!(
            fase,
            Fase::TeEspera {
                que: Self::Empezar { .. }
            }
        )
    }
}

/// Una parada con su programa abierto: si la persona sigue la conversación en el terminal, vuelve a estar trabajando.
/// Su sesión también está viva mientras se cierra la orden que no ha podido abrirlo: sin cuidador no hay programa, y tomarla por él
/// cambiaría el motivo de la parada.
fn reanimar(tarea: &mut Tarea, viva: Option<bool>, visto: &Visto) {
    let senal = visto.senal(tarea);
    let abierto = viva == Some(true) && visto.pulso(tarea).is_some_and(Pulso::vive);
    if abierto && senal == Some(Senal::Trabajando) {
        tarea.ha_trabajado = true;
        tarea.pasar(Fase::Trabajando, visto.ahora);
    }
}
