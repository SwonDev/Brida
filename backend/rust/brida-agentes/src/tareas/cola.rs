//! A qué tarea le toca. Se empieza una por vuelta: la siguiente ya ve lo que ocupa la anterior.

use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet};

use super::conciliar::Visto;
use super::repaso::{PasoRepaso, Quien};
use super::{Accion, Avance, Ayuda, Cabida, Causa, Fase, Motivo, Paso, Que, Sitio, Tarea};
use crate::fallo::Fallo;
use crate::programa::Programa;

/// Lo que se reserva para los procesos de un proyecto que aún no se ha medido, en GiB.
const RESERVA_GIB: f64 = 1.5;
/// Lo que puede esperar una tarea a que acaben las del modelo encendido.
const PACIENCIA_S: u64 = 20 * 60;
/// Lo que puede esperar sitio un paso del repaso. Después se deja sin hacer y se dice.
const SITIO_S: u64 = 4 * 3_600;
/// Lo que puede estar en la cola sin sitio cuando ninguna otra se lo quita.
const ATASCO_S: u64 = 12 * 3_600;
/// Lo que vale haber pedido que empiece si entretanto Brida se cierra.
const PULSADA_S: u64 = 60;
/// Lo que ocupa una conversación al empezar: las instrucciones de OMP, sus herramientas y el encargo.
const CONTEXTO_INICIAL: u64 = 16_384;
/// Lo que el gestor aparta para la respuesta de cada petición (`MARGEN_GENERACION_KV`).
const MARGEN_RESPUESTA: u64 = 16_384;

/// Decide el motivo de cada espera y empieza la primera que puede.
pub(super) fn repartir(tareas: &mut [Tarea], visto: &Visto, ayuda: &dyn Ayuda) -> Option<Accion> {
    dependencias(tareas, visto.ahora);
    las_que_no_empiezan_solas(tareas, visto);
    // Lo que ya está hecho se acaba de comprobar antes de empezar otra cosa.
    if let Some(accion) = repasar(tareas, visto, ayuda) {
        return Some(accion);
    }
    let mut esperan: Vec<usize> = (0..tareas.len())
        .filter(|&n| lista_para_empezar(&tareas[n], visto))
        .collect();
    if esperan.is_empty() {
        return None;
    }
    let trabajan = atendidas(tareas, visto);
    let en_uso = en_uso(&trabajan);
    let sin_cuenta = cuentas_paradas(tareas);
    let cabidas = cabidas(tareas, &esperan, &en_uso, ayuda);
    let encendido = |modelo: &str| matches!(cabidas.get(modelo), Some(Cabida::Encendido(_)));
    let harta = harta(tareas, &esperan, visto);
    // A igualdad se quedan como estaban, que es como se crearon.
    esperan.sort_by_key(|&n| {
        let t = &tareas[n];
        (
            Some(n) != harta,
            !t.vuelve(),
            t.turno.unwrap_or(i64::MAX),
            Reverse(en_uso.contains(&t.modelo.as_str()) || encendido(&t.modelo)),
            t.creada,
        )
    });
    let encendiendose = en_uso.iter().copied().find(|m| !encendido(m));
    let por_ocupar = |modelo: &str| match cabidas.get(modelo) {
        Some(Cabida::Cabe(_, gib)) => *gib,
        _ => 0.0,
    };
    // Un modelo que aún no está encendido va a ocupar parte de lo que ahora se ve libre.
    let quedan = en_uso
        .iter()
        .fold(visto.libres_gib, |q, m| q - por_ocupar(m))
        - por_pedir(tareas, visto);
    let mut motivos = Vec::new();
    let mut empieza = None;
    let mut solo: Option<&str> = None;
    let mut ni_sola = None;
    for &n in &esperan {
        let t = &tareas[n];
        let de_cuenta = t.programa.es_de_cuenta();
        let estorba = !de_cuenta && solo.is_some_and(|modelo| modelo != t.modelo);
        let motivo = if !visto.empezar || empieza.is_some() || estorba {
            Some(Motivo::Turno)
        } else if visto.presion >= 2 {
            Some(Motivo::Presion)
        } else if sin_cuenta.contains(&t.programa) {
            let programa = t.programa.nombre().to_owned();
            Some(Motivo::Cuenta { programa })
        } else {
            // Lo que pidió una vez no impide que empiece sola: si no, un proyecto que se desbocó no volvería a empezar.
            let reserva = if trabajan.is_empty() {
                pico(t, visto).min(RESERVA_GIB)
            } else {
                pico(t, visto)
            };
            let quedan = if de_cuenta || en_uso.contains(&t.modelo.as_str()) {
                quedan
            } else {
                quedan - por_ocupar(&t.modelo)
            };
            if quedan < reserva {
                Some(Motivo::Procesos {
                    pide: decimas(reserva),
                    quedan: decimas(quedan.max(0.0)),
                })
            } else if de_cuenta {
                None
            } else {
                no_cabe(&t.modelo, cabidas.get(&t.modelo), &trabajan, encendiendose)
            }
        };
        if Some(n) == harta && motivo.as_ref().is_some_and(Motivo::es_del_modelo) {
            // Se le hace sitio mientras haya otras que lo ocupen. Si ya no hay ninguna y tampoco cabe, no depende de ellas.
            if en_uso.iter().any(|modelo| *modelo != t.modelo) {
                solo = Some(&t.modelo);
            } else {
                ni_sola = Some(n);
            }
        }
        if let Some(motivo) = motivo {
            motivos.push((n, motivo));
        } else {
            empieza = Some(n);
        }
    }
    if let Some(n) = ni_sola {
        tareas[n].sin_sitio = visto.ahora;
    }
    // Si trabaja otra, o va a empezar, la cola avanza: puede ser larga, y eso no es estar atascada.
    let quieta = trabajan.is_empty() && empieza.is_none() && !tareas.iter().any(|t| t.fase.gasta());
    let cola = if quieta && visto.empezar {
        Cola::Quieta
    } else {
        Cola::Avanza
    };
    for (n, motivo) in motivos {
        no_empieza(&mut tareas[n], motivo, cola, visto);
    }
    empieza.map(|n| empezar(&mut tareas[n], visto))
}

/// Las que van con la cuenta de la persona, sin su permiso para empezar solas y sin que lo acabe de pedir, la esperan a ella.
fn las_que_no_empiezan_solas(tareas: &mut [Tarea], visto: &Visto) {
    for tarea in tareas {
        let espera = matches!(&tarea.fase, Fase::EnEspera { motivo } if !matches!(motivo, Motivo::Tras { .. }));
        // Se pidió, y Brida se cerró antes de que empezara: al volver a abrirla ya es otro momento.
        if tarea.desde + PULSADA_S < visto.seguido_desde {
            tarea.pulsada = false;
        }
        if espera && tarea.sin_permiso() && !tarea.pulsada && !tarea.por_descartar {
            por_empezar(tarea, None, visto);
        }
    }
}

/// Se queda esperando por ese motivo.
fn no_empieza(tarea: &mut Tarea, motivo: Motivo, cola: Cola, visto: &Visto) {
    // Empieza una por vuelta: esperar a la siguiente es cosa de segundos.
    if tarea.sin_permiso() && motivo != Motivo::Turno {
        // Más tarde ya no sería lo que ha pedido la persona: lo vuelve a decir ella.
        por_empezar(tarea, Some(&motivo), visto);
    } else {
        esperar(tarea, motivo, cola, visto);
    }
}

/// Si cabe cada modelo de los que hacen falta, con los que ya están en uso. Los de una cuenta no ocupan este Mac.
fn cabidas(
    tareas: &[Tarea],
    esperan: &[usize],
    en_uso: &[&str],
    ayuda: &dyn Ayuda,
) -> BTreeMap<String, Cabida> {
    esperan
        .iter()
        .filter(|&&n| !tareas[n].programa.es_de_cuenta())
        .map(|&n| tareas[n].modelo.clone())
        .chain(en_uso.iter().map(|m| (*m).to_owned()))
        .collect::<BTreeSet<_>>()
        .into_iter()
        .map(|modelo| {
            let cabida = ayuda.caben(&modelo, en_uso);
            (modelo, cabida)
        })
        .collect()
}

/// Las cuentas que se han quedado sin cupo o piden que se entre: no se empieza otra tarea con ellas.
fn cuentas_paradas(tareas: &[Tarea]) -> BTreeSet<Programa> {
    let parada = |t: &&Tarea| t.fase.sin_cuenta() && t.programa.es_de_cuenta();
    tareas.iter().filter(parada).map(|t| t.programa).collect()
}

/// Espera a que la persona diga que empiece con su cuenta. `porque`: lo que lo ha impedido, si lo acababa de decir.
fn por_empezar(tarea: &mut Tarea, porque: Option<&Motivo>, visto: &Visto) {
    let que = |frase| Que::Empezar {
        programa: tarea.programa.nombre().to_owned(),
        frase,
    };
    let frase = porque.filter(|_| tarea.pulsada).map(|motivo| {
        let motivo = super::frase(motivo, "espera", visto.idioma);
        let empezar = super::frase(&que(None), "persona", visto.idioma);
        format!("{motivo} {empezar}")
    });
    let que = que(frase);
    tarea.pulsada = false;
    tarea.pasar(Fase::TeEspera { que }, visto.ahora);
}

/// Si se mueve algo en la cola.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Cola {
    Avanza,
    /// No trabaja ninguna, y tampoco ha podido empezar.
    Quieta,
}

/// Sigue en la cola con su motivo. Si lleva demasiado sin que se lo quite ninguna otra, no va a empezar sola: se para y se dice.
fn esperar(tarea: &mut Tarea, motivo: Motivo, cola: Cola, visto: &Visto) {
    if cola == Cola::Avanza {
        tarea.atascada_desde = None;
    } else if visto.lleva(*tarea.atascada_desde.get_or_insert(visto.ahora)) >= ATASCO_S {
        let dicho = super::frase(&motivo, "espera", visto.idioma);
        let frase = Fallo::nuevo("no_empieza")
            .con("motivo", dicho)
            .mensaje(visto.idioma);
        let causa = Causa::NoEmpieza { frase };
        tarea.pasar(Fase::Parada { causa }, visto.ahora);
        return;
    }
    tarea.fase = Fase::EnEspera { motivo };
}

/// Alguien a quien atiende un modelo ahora.
struct Atendida {
    modelo: String,
    /// Lo que ocupa su conversación, en tokens.
    contexto: u64,
}

fn atendidas(tareas: &[Tarea], visto: &Visto) -> Vec<Atendida> {
    tareas
        .iter()
        .filter_map(|t| {
            let (modelo, pulso) = t.atiende(visto)?;
            Some(Atendida {
                modelo: modelo.to_owned(),
                contexto: pulso.map_or(0, |p| p.contexto),
            })
        })
        .collect()
}

/// Los modelos que usa alguna, sin repetir.
fn en_uso(trabajan: &[Atendida]) -> Vec<&str> {
    let unicos: BTreeSet<&str> = trabajan.iter().map(|t| t.modelo.as_str()).collect();
    unicos.into_iter().collect()
}

/// Da paso al repaso que lleva más tiempo esperando, si hay sitio, o le pone su motivo.
fn repasar(tareas: &mut [Tarea], visto: &Visto, ayuda: &dyn Ayuda) -> Option<Accion> {
    let mut esperan: Vec<usize> = (0..tareas.len())
        .filter(|&n| {
            matches!(
                tareas[n].fase,
                Fase::Repasando {
                    paso: PasoRepaso::PorProbar { .. } | PasoRepaso::PorLeer { .. }
                }
            ) && !tareas[n].por_descartar
        })
        .collect();
    esperan.sort_by_key(|&n| (tareas[n].desde, tareas[n].creada));
    for n in esperan {
        // La hizo un programa con la cuenta de la persona, y en este Mac no hay ningún modelo que pueda leerla.
        let leer = matches!(
            tareas[n].fase,
            Fase::Repasando {
                paso: PasoRepaso::PorLeer { .. }
            }
        );
        let nadie = || tareas[n].repaso.con.is_none() && ayuda.repasadores("").is_empty();
        if leer && tareas[n].programa.es_de_cuenta() && nadie() {
            let frase = visto.dice("repaso_sin_modelo");
            tareas[n].dejar_el_paso(&frase, visto);
            continue;
        }
        let paso = match dar_paso(&tareas[n], tareas, visto, ayuda) {
            Ok(paso) => paso,
            Err(_) if visto.lleva(tareas[n].desde) >= SITIO_S => {
                let frase = visto.dice("repaso_sin_sitio");
                tareas[n].dejar_el_paso(&frase, visto);
                continue;
            }
            Err(motivo) => {
                let motivo = Some(motivo);
                if let Fase::Repasando { paso } = &mut tareas[n].fase {
                    *paso = match paso {
                        PasoRepaso::PorProbar { .. } => PasoRepaso::PorProbar { motivo },
                        _ => PasoRepaso::PorLeer { motivo },
                    };
                }
                continue;
            }
        };
        let tarea = &mut tareas[n];
        tarea.fase = Fase::Repasando { paso };
        tarea.desde = visto.ahora;
        return Some(Accion::Repasar {
            id: tarea.id.clone(),
        });
    }
    None
}

/// Lo que le toca a un repaso que espera, o por qué no puede todavía.
fn dar_paso(
    tarea: &Tarea,
    tareas: &[Tarea],
    visto: &Visto,
    ayuda: &dyn Ayuda,
) -> Result<PasoRepaso, Motivo> {
    if !visto.empezar {
        return Err(Motivo::Turno);
    }
    if visto.presion >= 2 {
        return Err(Motivo::Presion);
    }
    let quedan = visto.libres_gib - por_pedir(tareas, visto);
    if matches!(
        tarea.fase,
        Fase::Repasando {
            paso: PasoRepaso::PorProbar { .. }
        }
    ) {
        let pide = pico(tarea, visto);
        // Sola entra siempre: si no, un proyecto que se desbocó una vez no se volvería a probar.
        let pide = if tareas.iter().any(|t| t.fase.gasta()) {
            pide
        } else {
            pide.min(RESERVA_GIB)
        };
        return if quedan < pide {
            Err(Motivo::Procesos {
                pide: decimas(pide),
                quedan: decimas(quedan.max(0.0)),
            })
        } else {
            Ok(PasoRepaso::Probando)
        };
    }
    quien_lee(tarea, tareas, quedan, visto, ayuda)
}

/// Quién lee los cambios: otro modelo si cabe al lado del que hizo la tarea, y si no, ese mismo en otra conversación. Cambiar uno
/// por otro para cada repaso tendría al Mac todo el rato encendiendo modelos.
fn quien_lee(
    tarea: &Tarea,
    tareas: &[Tarea],
    quedan: f64,
    visto: &Visto,
    ayuda: &dyn Ayuda,
) -> Result<PasoRepaso, Motivo> {
    let trabajan = atendidas(tareas, visto);
    let usan = en_uso(&trabajan);
    let mut con_el_suyo = usan.clone();
    let sin_modelo = tarea.programa.es_de_cuenta();
    if !sin_modelo && !con_el_suyo.contains(&tarea.modelo.as_str()) {
        con_el_suyo.push(&tarea.modelo);
    }
    let encendiendose = usan
        .iter()
        .copied()
        .find(|m| !matches!(ayuda.caben(m, &usan), Cabida::Encendido(_)));
    let cabe = |modelo: &str, en_uso: &[&str]| {
        let cabida = ayuda.caben(modelo, en_uso);
        if let Some(motivo) = no_cabe(modelo, Some(&cabida), &trabajan, encendiendose) {
            return Err(motivo);
        }
        match cabida {
            Cabida::Cabe(_, gib) if quedan < gib => Err(Motivo::Memoria {
                modelo: modelo.to_owned(),
                pide: decimas(gib),
            }),
            otra => Ok(matches!(otra, Cabida::Encendido(_))),
        }
    };
    let leyendo = |modelo: &str| {
        PasoRepaso::Leyendo(Quien {
            modelo: modelo.to_owned(),
            mismo: modelo == tarea.modelo,
        })
    };
    // El que ha elegido la persona puede no estar ya. Pasado un rato, mejor otro que ninguno.
    if let Some(elegido) = &tarea.repaso.con {
        match cabe(elegido, &usan) {
            Ok(_) => return Ok(leyendo(elegido)),
            Err(motivo) if visto.lleva(tarea.desde) < PACIENCIA_S => return Err(motivo),
            Err(_) => {}
        }
    }
    let mut por_encender = None;
    let mut falta = Motivo::SinSaber;
    for otro in ayuda.repasadores(&tarea.modelo) {
        match cabe(&otro, &con_el_suyo) {
            Ok(true) => return Ok(leyendo(&otro)),
            Ok(false) if por_encender.is_none() => por_encender = Some(otro),
            Ok(false) => {}
            Err(motivo) => falta = motivo,
        }
    }
    if let Some(otro) = por_encender {
        return Ok(leyendo(&otro));
    }
    if sin_modelo {
        return Err(falta);
    }
    cabe(&tarea.modelo, &usan).map(|_| leyendo(&tarea.modelo))
}

/// La que más tiempo lleva de las que han esperado demasiado: pasa delante y, si lo que le falta es que acabe otro modelo, no entra
/// nadie más de los otros.
fn harta(tareas: &[Tarea], esperan: &[usize], visto: &Visto) -> Option<usize> {
    let desde = |n: usize| tareas[n].desde.max(tareas[n].sin_sitio);
    esperan
        .iter()
        .copied()
        .filter(|&n| visto.ahora.saturating_sub(desde(n)) >= PACIENCIA_S)
        .min_by_key(|&n| desde(n))
}

/// Está en la cola y no queda nada suyo abierto de antes.
fn lista_para_empezar(tarea: &Tarea, visto: &Visto) -> bool {
    !tarea.por_descartar
        && tarea.al_cerrar.is_none()
        && visto.viva(tarea) != Some(true)
        && matches!(&tarea.fase, Fase::EnEspera { motivo } if !matches!(motivo, Motivo::Tras { .. }))
}

/// Las que van después de otra esperan a que esté en la carpeta o, si siguen solas, a que haya acabado bien. Si esa se descartó, lo
/// decide la persona.
fn dependencias(tareas: &mut [Tarea], ahora: u64) {
    let buenas: BTreeSet<String> = tareas
        .iter()
        .filter(|t| t.buena())
        .map(|t| t.id.clone())
        .collect();
    let fases: BTreeMap<String, Fase> = tareas
        .iter()
        .map(|t| (t.id.clone(), t.fase.clone()))
        .collect();
    for tarea in tareas {
        match &tarea.fase {
            Fase::EnEspera { .. } => {}
            // Se ha recuperado la que se descartó: vuelve a esperarla.
            Fase::TeEspera {
                que: Que::Descartada { tarea: otra },
            } if fases
                .get(otra)
                .is_some_and(|fase| *fase != Fase::Descartada) =>
            {
                let motivo = Motivo::Turno;
                tarea.pasar(Fase::EnEspera { motivo }, ahora);
            }
            _ => continue,
        }
        let falta = tarea.tras.iter().find(|id| {
            let puede = fases.get(*id) == Some(&Fase::EnCarpeta)
                || (tarea.avance == Avance::Sola && buenas.contains(*id));
            !puede
        });
        let esperaba = matches!(
            tarea.fase,
            Fase::EnEspera {
                motivo: Motivo::Tras { .. }
            }
        );
        match falta {
            Some(id) if matches!(fases.get(id), None | Some(Fase::Descartada)) => {
                let que = Que::Descartada { tarea: id.clone() };
                tarea.pasar(Fase::TeEspera { que }, ahora);
            }
            Some(id) => {
                tarea.fase = Fase::EnEspera {
                    motivo: Motivo::Tras { tarea: id.clone() },
                };
            }
            // Hasta ahora no estaba en la cola: su paciencia empieza aquí.
            None if esperaba => {
                tarea.desde = ahora;
                // Se pidió hace rato, para cuando acabara otra.
                tarea.pulsada = false;
                tarea.fase = Fase::EnEspera {
                    motivo: Motivo::Turno,
                };
            }
            None => {}
        }
    }
}

/// Lo que reserva un proyecto: lo más que ha pedido, o una cifra de partida.
fn pico(tarea: &Tarea, visto: &Visto) -> f64 {
    visto
        .picos
        .get(&tarea.carpeta)
        .copied()
        .filter(|gib| *gib > 0.0)
        .unwrap_or(RESERVA_GIB)
}

/// Lo que aún pueden pedir los procesos de las que ya han empezado.
fn por_pedir(tareas: &[Tarea], visto: &Visto) -> f64 {
    tareas
        .iter()
        .filter(|t| t.fase.gasta())
        .map(|t| {
            let repaso = matches!(t.fase, Fase::Repasando { .. });
            let suyo = if repaso {
                visto.pulso_del_repaso(t)
            } else {
                visto.pulso(t)
            };
            let pide = suyo.filter(|p| p.vive()).map_or(0.0, |p| p.memoria_gib);
            (pico(t, visto) - pide).max(0.0)
        })
        .sum()
}

impl Motivo {
    /// Lo que le falta es sitio para su modelo.
    fn es_del_modelo(&self) -> bool {
        matches!(
            self,
            Self::Modelo { .. }
                | Self::Memoria { .. }
                | Self::Encendiendo { .. }
                | Self::OtroModelo { .. }
        )
    }
}

fn no_cabe(
    modelo: &str,
    cabida: Option<&Cabida>,
    trabajan: &[Atendida],
    encendiendose: Option<&str>,
) -> Option<Motivo> {
    let sitio = match cabida {
        Some(Cabida::Encendido(sitio) | Cabida::Cabe(sitio, _)) => sitio,
        Some(Cabida::Turno(otro)) => {
            return Some(Motivo::OtroModelo {
                modelo: otro.clone(),
            });
        }
        Some(Cabida::Espera(frase)) => {
            return Some(Motivo::Modelo {
                frase: frase.clone(),
            });
        }
        Some(Cabida::SinMemoria(gib)) => {
            return Some(Motivo::Memoria {
                modelo: modelo.to_owned(),
                pide: decimas(*gib),
            });
        }
        Some(Cabida::NoSeSabe) | None => return Some(Motivo::SinSaber),
    };
    // El que se está encendiendo aún no cuenta en la memoria, y puede apagar a otro para caber: hasta verlo, no entra nadie más.
    if let Some(otro) = encendiendose.filter(|otro| *otro != modelo) {
        return Some(Motivo::Encendiendo {
            modelo: otro.to_owned(),
        });
    }
    let suyas: Vec<&Atendida> = trabajan.iter().filter(|t| t.modelo == modelo).collect();
    lleno(modelo, *sitio, &suyas)
}

/// ¿Atiende ya a todas las que puede? Sola entra siempre: de su tamaño se ocupa OMP, que resume.
fn lleno(modelo: &str, sitio: Sitio, suyas: &[&Atendida]) -> Option<Motivo> {
    if suyas.is_empty() {
        return None;
    }
    let trabajan = u32::try_from(suyas.len()).unwrap_or(u32::MAX);
    if trabajan >= sitio.peticiones.max(1) {
        return Some(Motivo::Peticiones {
            modelo: modelo.to_owned(),
            trabajan,
        });
    }
    let usado: u64 = suyas
        .iter()
        .map(|t| t.contexto.max(CONTEXTO_INICIAL) + MARGEN_RESPUESTA)
        .sum();
    (usado + CONTEXTO_INICIAL + MARGEN_RESPUESTA > sitio.contexto).then(|| Motivo::Contexto {
        modelo: modelo.to_owned(),
    })
}

fn empezar(tarea: &mut Tarea, visto: &Visto) -> Accion {
    let paso = if visto.copia(tarea).is_some_and(|c| c.existe) {
        Paso::Programa
    } else {
        Paso::Copia
    };
    tarea.pasar(Fase::Preparando { paso }, visto.ahora);
    tarea.ha_trabajado = false;
    tarea.pulsada = false;
    tarea.hablado.a_mano = false;
    let id = tarea.id.clone();
    match paso {
        Paso::Copia => Accion::Preparar { id },
        Paso::Programa => tarea.abrir(visto),
    }
}

#[expect(
    clippy::as_conversions,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    reason = "son gigas de un Mac, ya sin signo: caben de sobra"
)]
fn decimas(gib: f64) -> u64 {
    (gib * 10.0).round() as u64
}
