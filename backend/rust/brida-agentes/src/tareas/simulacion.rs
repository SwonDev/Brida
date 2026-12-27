//! Un Mac de mentira para la cola: un gestor que enciende modelos, programas que se abren y se cierran, y un reloj.

use std::cell::RefCell;
use std::collections::BTreeMap;
use std::path::Path;

use super::al_cerrar::AlCerrar;
use super::conciliar::{Senal, Sesion, Visto, conciliar};
use super::cuantas::cuantas;
use super::recado::{Conversacion, Recado};
use super::repaso::{EstadoPruebas, Gravedad, Lectura, PasoRepaso, Pega, Pruebas, Quien};
use super::{Accion, Avance, Ayuda, Cabida, Causa, Fase, Motivo, Paso, Que, Sitio, Tarea};
use crate::programa::Programa;
use crate::pulso::{Pulso, Salida, marca};
use crate::senales::{EnQue, Senales};

/// Un gestor con los modelos que hay encendidos y cuántos caben a la vez.
struct Gestor {
    encendidos: RefCell<Vec<String>>,
    a_la_vez: usize,
    sitio: Sitio,
    /// Lo que ocupa un modelo encendido, en GiB.
    ocupa: f64,
    /// Las veces que ha encendido uno.
    cambios: RefCell<usize>,
    /// Los demás modelos instalados.
    otros: Vec<String>,
}

impl Ayuda for Gestor {
    fn caben(&self, modelo: &str, en_uso: &[&str]) -> Cabida {
        if self.encendidos.borrow().iter().any(|m| m == modelo) {
            return Cabida::Encendido(self.sitio);
        }
        // Los que no usa nadie se apagan para hacerle sitio.
        if en_uso.iter().filter(|m| **m != modelo).count() < self.a_la_vez {
            Cabida::Cabe(self.sitio, self.ocupa)
        } else {
            Cabida::Turno(en_uso.first().copied().unwrap_or_default().to_owned())
        }
    }

    fn limites(&self, _casa: &Path, _idioma: &str) -> Vec<(&'static str, String)> {
        Vec::new()
    }

    fn repasadores(&self, modelo: &str) -> Vec<String> {
        let otros = self.otros.iter().filter(|m| *m != modelo);
        otros.cloned().collect()
    }
}

struct Mac {
    tareas: Vec<Tarea>,
    gestor: Gestor,
    visto: Visto,
    /// Programas abiertos por copia: nunca más de uno.
    abiertos: BTreeMap<String, u32>,
    aperturas: BTreeMap<String, u32>,
    /// Los recados que han recibido los programas, por orden.
    dicho: Vec<Recado>,
}

impl Mac {
    fn nuevo(a_la_vez: usize, peticiones: u32) -> Self {
        Self {
            tareas: Vec::new(),
            gestor: Gestor {
                encendidos: RefCell::default(),
                a_la_vez,
                ocupa: 0.0,
                sitio: Sitio {
                    peticiones,
                    contexto: 1 << 20,
                },
                cambios: RefCell::default(),
                otros: Vec::new(),
            },
            visto: Visto {
                se_sabe: true,
                empezar: true,
                presion: 1,
                libres_gib: 64.0,
                ahora: 1_000,
                ..Visto::default()
            },
            abiertos: BTreeMap::new(),
            aperturas: BTreeMap::new(),
            dicho: Vec::new(),
        }
    }

    fn pedir(&mut self, id: &str, modelo: &str) {
        self.pedir_tras(id, modelo, &[]);
    }

    fn pedir_tras(&mut self, id: &str, modelo: &str, tras: &[&str]) {
        let n = u64::try_from(self.tareas.len()).expect("pocas");
        let (id, carpeta, modelo) = (id.to_owned(), "/web".to_owned(), modelo.to_owned());
        let mut tarea = Tarea {
            titulo: id.clone(),
            encargo: "algo".to_owned(),
            copia: format!("copia-{id}"),
            tras: tras.iter().map(|t| (*t).to_owned()).collect(),
            creada: n,
            ..Tarea::nueva(id, carpeta, modelo, self.visto.ahora)
        };
        // Se repasan las que lo digan.
        tarea.repaso.quiere = false;
        self.tareas.push(tarea);
    }

    /// Acaba el turno diciendo que ha acabado.
    fn acabar(&mut self, id: &str) {
        let ahora = self.visto.ahora;
        let copia = self.tarea(id).copia.clone();
        let canal = &mut self.visto.copias.entry(copia).or_default().canal;
        canal.terminar("Hecho", None, ahora);
        self.decir(id, Senal::Terminado);
    }

    fn preguntar(&mut self, id: &str, que: &str) {
        let copia = self.tarea(id).copia.clone();
        let canal = &mut self.visto.copias.entry(copia).or_default().canal;
        canal.preguntar(que, []);
    }

    fn cambiar(&mut self, id: &str) -> &mut Tarea {
        let tarea = self.tareas.iter_mut().find(|t| t.id == id);
        tarea.expect("tarea")
    }

    /// Hace el paso del repaso en el que está, con lo que dé.
    fn repasar(&mut self, id: &str, gravedad: Gravedad) {
        let ahora = self.visto.ahora;
        let tarea = self.cambiar(id);
        tarea.repaso.guardado = Some(tarea.repaso.vueltas + 1);
        match tarea.fase.clone() {
            Fase::Repasando {
                paso: PasoRepaso::Probando,
            } => tarea.tras_las_pruebas(Pruebas::nuevas(EstadoPruebas::Pasan), ahora),
            Fase::Repasando {
                paso: PasoRepaso::Leyendo(quien),
            } => {
                let pega = Pega {
                    archivo: "a.txt".to_owned(),
                    linea: 1,
                    que: "Falla".to_owned(),
                    gravedad,
                };
                let lectura = Lectura::hecha(quien, "Ya".to_owned(), vec![pega]);
                tarea.tras_la_lectura(Some(lectura), None, ahora);
            }
            otra => panic!("no se está repasando: {otra:?}"),
        }
    }

    fn mirar(&mut self) -> Vec<Accion> {
        conciliar(&mut self.tareas, &self.visto, &self.gestor)
    }

    /// Una vuelta entera: mira y hace lo que toca.
    fn vuelta(&mut self) -> Vec<Accion> {
        let acciones = self.mirar();
        for accion in &acciones {
            self.hacer(accion);
        }
        self.visto.ahora += 3;
        acciones
    }

    fn vueltas(&mut self, n: usize) {
        for _ in 0..n {
            self.vuelta();
        }
    }

    fn hacer(&mut self, accion: &Accion) {
        match accion {
            Accion::Preparar { id } => {
                let copia = self.tarea(id).copia.clone();
                self.visto.copias.entry(copia).or_default().existe = true;
            }
            Accion::Abrir { id } => self.abrir(id),
            Accion::Cerrar { id } => self.salir(id, 143),
            // El repaso lo hace cada prueba, con lo que quiera que salga.
            Accion::Repasar { id } => {
                let tarea = self.cambiar(id);
                if tarea.toca_guardar() {
                    tarea.repaso.por_guardar = false;
                }
            }
        }
    }

    /// Lo que hace la sesión del terminal: si ya hay una con ese nombre, no abre otra.
    fn abrir(&mut self, id: &str) {
        let tarea = self.tarea(id).clone();
        let abiertos = self.abiertos.entry(tarea.copia.clone()).or_default();
        if *abiertos > 0 {
            return;
        }
        *abiertos += 1;
        *self.aperturas.entry(id.to_owned()).or_default() += 1;
        // Lo que se le dice al abrirse, le llega.
        let antes = self.pulso_de(id).map_or(0, |p| p.peticiones);
        let recados = self.cambiar(id).recados.dar(antes, Conversacion::Guardada);
        self.dicho.extend(recados);
        if !tarea.programa.es_de_cuenta() {
            self.encender(&tarea.modelo);
        }
        let yo = std::process::id();
        let copia = self.visto.copias.entry(tarea.copia).or_default();
        copia.pulso = Some(Pulso {
            pid: yo,
            nacio: marca(yo).expect("este proceso existe"),
            abierto: self.visto.ahora,
            ultima_actividad: self.visto.ahora,
            peticiones: antes + 1,
            ..Pulso::default()
        });
        self.decir(id, Senal::Trabajando);
    }

    fn pulso_de(&self, id: &str) -> Option<&Pulso> {
        self.visto.pulso(self.tarea(id))
    }

    /// Como el gestor: los que no usa nadie se apagan para hacerle sitio.
    fn encender(&self, modelo: &str) {
        let mut encendidos = self.gestor.encendidos.borrow_mut();
        if encendidos.iter().any(|m| m == modelo) {
            return;
        }
        *self.gestor.cambios.borrow_mut() += 1;
        encendidos.retain(|m| self.tareas.iter().any(|t| t.fase.ocupa() && t.modelo == *m));
        encendidos.push(modelo.to_owned());
    }

    fn salir(&mut self, id: &str, codigo: u8) {
        let copia = self.tarea(id).copia.clone();
        self.abiertos.insert(copia.clone(), 0);
        self.visto.sesiones.remove(id);
        let cuando = self.visto.ahora;
        if let Some(pulso) = self.visto.copias.entry(copia).or_default().pulso.as_mut() {
            pulso.salida = Some(Salida { codigo, cuando });
        }
    }

    fn decir(&mut self, id: &str, senal: Senal) {
        self.visto.sesiones.insert(
            id.to_owned(),
            Sesion {
                viva: true,
                senal: Some(senal),
            },
        );
    }

    fn pulso(&mut self, id: &str) -> &mut Pulso {
        let copia = self.tarea(id).copia.clone();
        let copia = self.visto.copias.get_mut(&copia).expect("copia");
        copia.pulso.as_mut().expect("pulso")
    }

    fn tarea(&self, id: &str) -> &Tarea {
        self.tareas.iter().find(|t| t.id == id).expect("tarea")
    }

    fn fase(&self, id: &str) -> &Fase {
        &self.tarea(id).fase
    }

    fn poner(&mut self, id: &str, fase: Fase) {
        let ahora = self.visto.ahora;
        let tarea = self.tareas.iter_mut().find(|t| t.id == id);
        tarea.expect("tarea").pasar(fase, ahora);
    }

    fn trabajan(&self) -> Vec<&str> {
        self.tareas
            .iter()
            .filter(|t| t.fase == Fase::Trabajando)
            .map(|t| t.id.as_str())
            .collect()
    }
}

const LISTA: Fase = Fase::Lista { confirmada: false };

#[test]
fn trabajan_las_que_el_modelo_atiende_a_la_vez_y_la_siguiente_dice_por_que_no() {
    let mut mac = Mac::nuevo(1, 3);
    for id in ["a", "b", "c", "d"] {
        mac.pedir(id, "qwen");
    }
    mac.vueltas(12);
    assert_eq!(mac.trabajan(), ["a", "b", "c"]);
    let motivo = Motivo::Peticiones {
        modelo: "qwen".to_owned(),
        trabajan: 3,
    };
    assert_eq!(mac.fase("d"), &Fase::EnEspera { motivo });
    mac.acabar("b");
    mac.vueltas(4);
    assert_eq!(mac.fase("b"), &LISTA);
    assert_eq!(mac.trabajan(), ["a", "c", "d"]);
}

#[test]
fn las_conversaciones_largas_tambien_llenan_un_modelo() {
    let mut mac = Mac::nuevo(1, 8);
    mac.gestor.sitio.contexto = 131_072;
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.pulso("a").contexto = 90_000;
    mac.pedir("b", "qwen");
    mac.vueltas(3);
    let motivo = Motivo::Contexto {
        modelo: "qwen".to_owned(),
    };
    assert_eq!(mac.fase("b"), &Fase::EnEspera { motivo });
}

/// Diez alternas de dos modelos que no caben juntos: se hacen las de uno y luego las del otro.
#[test]
fn no_se_cambia_de_modelo_a_cada_tarea() {
    let mut mac = Mac::nuevo(1, 1);
    for n in 0..10 {
        mac.pedir(
            &format!("t{n}"),
            if n % 2 == 0 { "qwen" } else { "mistral" },
        );
    }
    let mut hechas = Vec::new();
    for _ in 0..100 {
        mac.vuelta();
        let trabajan: Vec<String> = mac.trabajan().iter().map(|t| (*t).to_owned()).collect();
        assert!(trabajan.len() <= 1, "{trabajan:?}");
        for id in trabajan {
            mac.acabar(&id);
            hechas.push(id);
        }
    }
    assert_eq!(hechas.len(), 10, "{hechas:?}");
    assert_eq!(*mac.gestor.cambios.borrow(), 2);
}

#[test]
fn ninguna_espera_mas_de_veinte_minutos_a_que_acaben_las_de_otro_modelo() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.pedir("otro", "mistral");
    mac.pedir("b", "qwen");
    mac.vueltas(3);
    assert_eq!(
        mac.trabajan(),
        ["a", "b"],
        "mientras cabe, siguen las del encendido"
    );
    mac.visto.ahora += 21 * 60;
    let ahora = mac.visto.ahora;
    mac.pulso("a").ultima_actividad = ahora;
    mac.pulso("a").ultima_peticion = ahora;
    mac.pedir("c", "qwen");
    mac.acabar("b");
    mac.vueltas(4);
    assert_eq!(mac.trabajan(), ["a"], "ya no entra ninguna más de qwen");
    mac.acabar("a");
    mac.vueltas(4);
    assert_eq!(mac.trabajan(), ["otro"]);
}

#[test]
fn manda_el_orden_que_pone_la_persona() {
    let mut mac = Mac::nuevo(1, 1);
    for id in ["a", "b", "c"] {
        mac.pedir(id, "qwen");
    }
    mac.tareas[2].turno = Some(0);
    mac.vueltas(3);
    assert_eq!(mac.trabajan(), ["c"]);
}

/// Con un proyecto que pide 6 GB al compilar y 8 libres empieza una, no dos.
#[test]
fn los_procesos_de_cada_proyecto_tambien_cuentan() {
    let mut mac = Mac::nuevo(1, 8);
    mac.visto.libres_gib = 8.0;
    mac.visto.picos.insert("/web".to_owned(), 6.0);
    mac.pedir("a", "qwen");
    mac.pedir("b", "qwen");
    mac.vueltas(5);
    assert_eq!(mac.trabajan(), ["a"]);
    let motivo = Motivo::Procesos {
        pide: 60,
        quedan: 20,
    };
    assert_eq!(mac.fase("b"), &Fase::EnEspera { motivo });
}

#[test]
fn con_el_mac_justo_no_empieza_nada_y_al_bajar_no_arranca_todo_a_la_vez() {
    let mut mac = Mac::nuevo(1, 8);
    for id in ["a", "b", "c"] {
        mac.pedir(id, "qwen");
    }
    for presion in [2, 4] {
        mac.visto.presion = presion;
        assert_eq!(mac.vuelta(), []);
        let motivo = Motivo::Presion;
        assert_eq!(mac.fase("a"), &Fase::EnEspera { motivo });
    }
    mac.visto.presion = 1;
    assert_eq!(mac.vuelta().len(), 1);
}

#[test]
fn si_no_se_puede_calcular_no_se_empieza_a_ciegas() {
    struct NoSabe;
    impl Ayuda for NoSabe {
        fn caben(&self, _: &str, _: &[&str]) -> Cabida {
            Cabida::NoSeSabe
        }
        fn limites(&self, _: &Path, _: &str) -> Vec<(&'static str, String)> {
            Vec::new()
        }
        fn repasadores(&self, _: &str) -> Vec<String> {
            Vec::new()
        }
    }
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    assert_eq!(conciliar(&mut mac.tareas, &mac.visto, &NoSabe), []);
    let motivo = Motivo::SinSaber;
    assert_eq!(mac.fase("a"), &Fase::EnEspera { motivo });
}

#[test]
fn la_segunda_espera_a_que_la_primera_este_en_la_carpeta() {
    let mut mac = Mac::nuevo(1, 4);
    mac.pedir("a", "qwen");
    mac.pedir_tras("b", "qwen", &["a"]);
    mac.vueltas(3);
    mac.acabar("a");
    mac.vueltas(3);
    assert_eq!(mac.fase("a"), &LISTA, "lista no es llevada");
    let motivo = Motivo::Tras {
        tarea: "a".to_owned(),
    };
    assert_eq!(mac.fase("b"), &Fase::EnEspera { motivo });
    assert!(
        !mac.visto.copias.contains_key("copia-b"),
        "la copia se hace después"
    );
    mac.poner("a", Fase::EnCarpeta);
    mac.vueltas(3);
    assert_eq!(mac.trabajan(), ["b"]);
}

#[test]
fn si_se_descarta_la_primera_la_segunda_pregunta() {
    let mut mac = Mac::nuevo(1, 4);
    mac.pedir("a", "qwen");
    mac.pedir_tras("b", "qwen", &["a"]);
    mac.poner("a", Fase::Descartada);
    mac.vueltas(2);
    let que = Que::Descartada {
        tarea: "a".to_owned(),
    };
    assert_eq!(mac.fase("b"), &Fase::TeEspera { que });
}

#[test]
fn si_el_programa_se_cierra_se_reabre_una_vez_y_despues_se_para() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.salir("a", 139);
    mac.vueltas(3);
    assert_eq!(mac.trabajan(), ["a"], "sigue donde estaba");
    assert_eq!(mac.aperturas["a"], 2);
    mac.salir("a", 139);
    mac.vueltas(3);
    let causa = Causa::Programa { salida: Some(139) };
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
    assert_eq!(mac.aperturas["a"], 2, "no lo intenta sin fin");
}

#[test]
fn si_lo_cierra_alguien_no_se_reabre() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.salir("a", 0);
    mac.vueltas(3);
    let causa = Causa::Cerrada;
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
}

#[test]
fn si_falla_el_modelo_vuelve_a_la_cola_una_vez() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.decir("a", Senal::Error);
    mac.vueltas(4);
    assert_eq!(mac.trabajan(), ["a"], "se enciende y sigue");
    mac.decir("a", Senal::Error);
    mac.vueltas(4);
    let causa = Causa::Modelo;
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
    assert_eq!(
        mac.abiertos["copia-a"], 0,
        "queda abierto un programa que no sigue"
    );
}

#[test]
fn diez_minutos_sin_hacer_nada_se_dicen_y_no_se_corta_nada() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.visto.ahora += 601;
    assert_eq!(mac.vuelta(), []);
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    assert!(mac.tarea("a").quieta_desde.is_some());
    let ahora = mac.visto.ahora;
    mac.pulso("a").ultima_actividad = ahora;
    mac.vuelta();
    assert_eq!(mac.tarea("a").quieta_desde, None);
}

#[test]
fn el_tope_no_corta_a_mitad_sino_al_acabar_el_turno() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.tareas[0].topes.minutos = Some(5);
    mac.vueltas(3);
    mac.visto.ahora += 400;
    mac.vuelta();
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    mac.decir("a", Senal::Terminado);
    mac.vuelta();
    let causa = Causa::Minutos;
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
}

#[test]
fn lo_que_espera_de_la_persona_se_ve_y_al_contestar_sigue() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    for (senal, que) in [
        (Senal::EsperaPermiso, Que::Permiso),
        (Senal::EsperaPregunta, Que::Pregunta),
        (Senal::EsperaCuenta, Que::Cuenta),
    ] {
        mac.decir("a", senal);
        mac.vuelta();
        assert_eq!(mac.fase("a"), &Fase::TeEspera { que });
        mac.decir("a", Senal::Trabajando);
        mac.vuelta();
        assert_eq!(mac.fase("a"), &Fase::Trabajando);
    }
    mac.visto.copias.get_mut("copia-a").expect("copia").pregunta = true;
    mac.vuelta();
    let que = Que::Internet;
    assert_eq!(mac.fase("a"), &Fase::TeEspera { que });
}

/// Recién abierto, OMP está libre un momento antes de leer el encargo: eso no es haber acabado.
#[test]
fn estar_libre_al_abrirse_no_es_haber_acabado() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(2);
    mac.tareas[0].ha_trabajado = false;
    mac.decir("a", Senal::Libre);
    mac.vuelta();
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
}

#[test]
fn con_brida_cerrada_no_empieza_nada_y_al_volver_sigue_donde_iba() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.pedir("b", "qwen");
    mac.vueltas(3);
    // Sin Brida nadie mira. Mientras tanto, la primera acaba y su sesión se cierra.
    mac.salir("a", 0);
    mac.visto.ahora += 3600;
    mac.vueltas(4);
    assert!(matches!(mac.fase("a"), Fase::Parada { .. }));
    assert_eq!(mac.trabajan(), ["b"]);
}

/// Brida se puede cortar tras apuntar algo y antes de hacerlo, o tras hacerlo y antes de saberlo. Se corta en cada vuelta, de las
/// dos formas, y al final están todas hechas, sin ninguna abierta dos veces ni perdida.
#[test]
fn un_corte_en_cualquier_vuelta_no_repite_ni_pierde_ninguna() {
    for corte in 0..24 {
        for a_medias in [0, 1] {
            let mut mac = Mac::nuevo(1, 2);
            for id in ["a", "b", "c"] {
                mac.pedir(id, "qwen");
            }
            for n in 0..40 {
                if n == corte {
                    let acciones = mac.mirar();
                    for accion in acciones.iter().take(a_medias) {
                        mac.hacer(accion);
                    }
                    // Lo que había en memoria se pierde; lo guardado, no.
                    let guardado = serde_json::to_string(&mac.tareas).expect("se guarda");
                    mac.tareas = serde_json::from_str(&guardado).expect("se lee");
                    mac.visto.ahora += 3600;
                    mac.visto.seguido_desde = mac.visto.ahora;
                } else {
                    mac.vuelta();
                }
                assert!(mac.abiertos.values().all(|n| *n <= 1), "corte {corte}");
                let trabajan: Vec<String> =
                    mac.trabajan().iter().map(|t| (*t).to_owned()).collect();
                if n % 5 == 4 {
                    for id in trabajan {
                        mac.acabar(&id);
                    }
                }
            }
            for tarea in &mac.tareas {
                assert_eq!(tarea.fase, LISTA, "corte {corte}: {}", tarea.id);
                assert_eq!(mac.aperturas[&tarea.id], 1, "corte {corte}: {}", tarea.id);
            }
        }
    }
}

#[test]
fn si_no_llega_a_abrirse_se_dice_y_no_se_insiste_sin_fin() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vuelta();
    mac.vuelta();
    mac.salir("a", 143);
    mac.poner(
        "a",
        Fase::Preparando {
            paso: Paso::Programa,
        },
    );
    mac.visto.copias.get_mut("copia-a").expect("copia").pulso = None;
    mac.visto.ahora += 200;
    assert_eq!(mac.mirar(), []);
    let causa = Causa::NoAbre { frase: None };
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
}

#[test]
fn la_orden_que_no_ha_podido_abrirlo_no_reanima_la_parada_al_cerrarse() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vuelta();
    assert!(matches!(mac.mirar()[..], [Accion::Abrir { .. }]));
    let causa = Causa::NoAbre { frase: None };
    mac.poner(
        "a",
        Fase::Parada {
            causa: causa.clone(),
        },
    );
    // La sesión sigue viva mientras la orden se cierra, pero no hay cuidador ni, por tanto, programa.
    let cerrandose = Sesion {
        viva: true,
        senal: Some(Senal::Trabajando),
    };
    mac.visto.sesiones.insert("a".to_owned(), cerrandose);
    mac.visto.ahora += 1;
    assert_eq!(mac.mirar(), []);
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
}

#[test]
fn mientras_se_abre_no_esta_trabajando_ni_se_pide_otra_vez() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vuelta();
    assert!(matches!(mac.mirar()[..], [Accion::Abrir { .. }]));
    // La app ya tiene su sesión, pero el Mac va lento y el cuidador todavía no ha empezado.
    let abriendo = Sesion {
        viva: true,
        senal: None,
    };
    mac.visto.sesiones.insert("a".to_owned(), abriendo);
    mac.visto.ahora += 30;
    assert_eq!(mac.mirar(), []);
    let paso = Paso::Programa;
    assert_eq!(mac.fase("a"), &Fase::Preparando { paso });
    // Si la sesión se pierde, se pide otra vez, sin insistir en cada vuelta.
    mac.visto.sesiones.clear();
    assert_eq!(mac.mirar().len(), 1);
    assert_eq!(mac.mirar(), []);
}

#[test]
fn lo_que_dejo_dicho_el_anterior_no_cuenta_para_el_nuevo() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vuelta();
    mac.vuelta();
    mac.mirar();
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    // Se abre, se cierra y se vuelve a pedir en el mismo segundo.
    mac.visto.ahora = mac.visto.copias["copia-a"]
        .pulso
        .as_ref()
        .expect("pulso")
        .abierto;
    mac.salir("a", 3);
    assert_eq!(mac.mirar().len(), 1, "se reabre una vez");
    assert_eq!(mac.mirar(), []);
    let paso = Paso::Programa;
    assert_eq!(mac.fase("a"), &Fase::Preparando { paso });
}

#[test]
fn dice_cuantas_mas_caben_y_por_que_no_entra_la_siguiente() {
    let mut mac = Mac::nuevo(1, 3);
    let caben = |mac: &Mac, modelo: &str| cuantas(&mac.tareas, modelo, &mac.visto, &mac.gestor);
    assert_eq!(caben(&mac, "qwen").mas, Some(3));
    mac.pedir("a", "qwen");
    mac.vuelta();
    mac.pedir("b", "qwen");
    let c = caben(&mac, "qwen");
    assert_eq!((c.trabajan, c.mas), (1, Some(2)));
    assert!(matches!(c.motivo, Some(Motivo::Peticiones { .. })));
    assert_eq!(caben(&mac, "otro").mas, Some(0));
    mac.tareas.clear();
    mac.visto.libres_gib = 3.0;
    let c = caben(&mac, "qwen");
    assert_eq!(c.mas, Some(2));
    assert!(matches!(c.motivo, Some(Motivo::Procesos { .. })));
    // Apagado, lo que va a ocupar se quita de lo libre una sola vez.
    mac.gestor.encendidos.borrow_mut().clear();
    mac.gestor.ocupa = 30.0;
    mac.visto.libres_gib = 33.0;
    assert_eq!(caben(&mac, "qwen").mas, Some(2));
    mac.visto.libres_gib = 31.0;
    assert_eq!(caben(&mac, "qwen").mas, Some(0));
}

/// Un programa colgado no pide nada: ni su sitio ni su modelo pueden dejar paradas a las demás toda la noche.
#[test]
fn una_atascada_no_para_la_cola() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.pedir("b", "mistral");
    mac.pedir("c", "qwen");
    mac.vueltas(3);
    assert_eq!(mac.trabajan(), ["a"]);
    // Se cuelga, y a los diez minutos el gestor apaga su modelo.
    mac.visto.ahora += 21 * 60;
    mac.gestor.encendidos.borrow_mut().clear();
    for _ in 0..2 {
        mac.vueltas(4);
        assert_eq!(mac.trabajan().len(), 2, "{:?}", mac.trabajan());
        assert!(mac.tarea("a").quieta_desde.is_some(), "se sigue diciendo");
        let otra = if mac.trabajan().contains(&"b") {
            "b"
        } else {
            "c"
        };
        mac.acabar(otra);
    }
    mac.vueltas(4);
    assert_eq!((mac.fase("b"), mac.fase("c")), (&LISTA, &LISTA));
}

/// Un servidor de pruebas que no acaba nunca gasta procesador, así que no está quieta, pero tampoco usa el modelo.
#[test]
fn la_que_ya_no_usa_el_modelo_tampoco_la_para() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.pedir("b", "mistral");
    mac.visto.ahora += 11 * 60;
    mac.gestor.encendidos.borrow_mut().clear();
    let ahora = mac.visto.ahora;
    mac.pulso("a").ultima_actividad = ahora;
    mac.vueltas(3);
    assert_eq!(mac.tarea("a").quieta_desde, None);
    assert_eq!(mac.trabajan(), ["a", "b"]);
}

/// La que espera a un modelo que tarda sí lo está usando.
#[test]
fn la_que_espera_respuesta_conserva_su_sitio() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.pedir("b", "qwen");
    mac.pulso("a").pidiendo = true;
    mac.visto.ahora += 21 * 60;
    mac.vueltas(3);
    assert!(mac.tarea("a").quieta_desde.is_some());
    assert_eq!(mac.trabajan(), ["a"]);
}

/// Contestada o no, vuelve sola en menos de un minuto: si dejara su sitio, después trabajarían más de las que caben.
#[test]
fn preguntar_por_internet_no_deja_libre_el_sitio() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.pedir("b", "qwen");
    mac.vueltas(3);
    mac.visto.copias.get_mut("copia-a").expect("copia").pregunta = true;
    mac.vueltas(3);
    assert!(matches!(mac.fase("b"), Fase::EnEspera { .. }));
}

/// macOS cierra programas cuando falta memoria: abrirlos otra vez en ese momento lo empeora.
#[test]
fn la_que_se_cae_espera_a_que_haya_sitio_para_volver() {
    let mut mac = Mac::nuevo(1, 3);
    for id in ["a", "b"] {
        mac.pedir(id, "qwen");
    }
    mac.vueltas(4);
    mac.pedir("c", "qwen");
    // Aunque se pidiera antes, no había empezado.
    for (tarea, creada) in mac.tareas.iter_mut().zip([1, 2, 0]) {
        tarea.creada = creada;
    }
    mac.visto.presion = 4;
    mac.salir("a", 137);
    mac.salir("b", 137);
    assert_eq!(mac.vuelta(), []);
    let motivo = Motivo::Presion;
    assert_eq!(mac.fase("a"), &Fase::EnEspera { motivo });
    mac.visto.presion = 1;
    assert_eq!(mac.vuelta().len(), 1, "de una en una");
    mac.vueltas(2);
    assert_eq!(
        mac.trabajan(),
        ["a", "b"],
        "antes que las que no han empezado"
    );
    assert_eq!((mac.aperturas["a"], mac.aperturas["b"]), (2, 2));
}

/// Un modelo que no cabe ni con el Mac libre espera, pero no se lleva por delante a las demás.
#[test]
fn la_que_no_cabe_ni_sola_no_para_a_las_demas() {
    struct Grande<'a>(&'a Gestor);
    impl Ayuda for Grande<'_> {
        fn caben(&self, modelo: &str, en_uso: &[&str]) -> Cabida {
            if modelo == "enorme" {
                Cabida::Espera("No cabe.".to_owned())
            } else {
                self.0.caben(modelo, en_uso)
            }
        }
        fn limites(&self, _: &Path, _: &str) -> Vec<(&'static str, String)> {
            Vec::new()
        }
        fn repasadores(&self, _: &str) -> Vec<String> {
            Vec::new()
        }
    }
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("enorme", "enorme");
    for id in ["a", "b", "c", "d"] {
        mac.pedir(id, "qwen");
    }
    let mut hechas = 0;
    // Una noche: cada una tarda diez minutos.
    for _ in 0..48 {
        for _ in 0..3 {
            let acciones = conciliar(&mut mac.tareas, &mac.visto, &Grande(&mac.gestor));
            for accion in &acciones {
                mac.hacer(accion);
            }
            mac.visto.ahora += 3;
        }
        mac.visto.ahora += 590;
        let trabajan: Vec<String> = mac.trabajan().iter().map(|t| (*t).to_owned()).collect();
        for id in trabajan {
            mac.acabar(&id);
            hechas += 1;
        }
    }
    assert_eq!(hechas, 4);
    assert!(matches!(
        mac.fase("enorme"),
        Fase::EnEspera {
            motivo: Motivo::Modelo { .. }
        }
    ));
}

/// Un proyecto que una vez pidió más de lo que hay no se queda sin empezar nunca.
#[test]
fn un_pico_que_no_cabe_no_impide_empezar_sola() {
    let mut mac = Mac::nuevo(1, 2);
    mac.visto.libres_gib = 20.0;
    mac.visto.picos.insert("/web".to_owned(), 40.0);
    mac.pedir("a", "qwen");
    mac.pedir("b", "qwen");
    mac.vueltas(5);
    assert_eq!(mac.trabajan(), ["a"], "sola sí, dos no");
}

#[test]
fn si_se_recupera_la_primera_la_segunda_vuelve_a_esperarla() {
    let mut mac = Mac::nuevo(1, 4);
    mac.pedir("a", "qwen");
    mac.pedir_tras("b", "qwen", &["a"]);
    mac.poner("a", Fase::Descartada);
    mac.vuelta();
    mac.poner("a", LISTA);
    mac.vuelta();
    let motivo = Motivo::Tras {
        tarea: "a".to_owned(),
    };
    assert_eq!(mac.fase("b"), &Fase::EnEspera { motivo });
}

/// Una que se repasa, trabajando.
fn una_que_se_repasa() -> Mac {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.cambiar("a").repaso.quiere = true;
    mac.vueltas(3);
    mac
}

#[test]
fn callar_no_es_haber_acabado_se_le_pregunta_una_vez() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.decir("a", Senal::Terminado);
    mac.vueltas(4);
    assert_eq!(mac.dicho, [Recado::HasAcabado]);
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    mac.decir("a", Senal::Terminado);
    mac.vueltas(4);
    assert_eq!(mac.fase("a"), &LISTA, "sin confirmar");
    assert!(mac.tarea("a").hablado.terminado.is_none());
    assert_eq!((mac.dicho.len(), mac.aperturas["a"]), (1, 2));
}

#[test]
fn lo_que_dijo_de_haber_acabado_no_vale_para_lo_que_se_le_pide_despues() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.acabar("a");
    mac.vueltas(2);
    assert!(mac.tarea("a").hablado.terminado.is_some());
    let ahora = mac.visto.ahora;
    let arreglos = Recado::Arreglos {
        texto: "Otra cosa".to_owned(),
        comentarios: Vec::new(),
    };
    mac.cambiar("a").decir(arreglos.clone(), ahora);
    mac.vueltas(4);
    assert_eq!(mac.dicho, [arreglos]);
    // Esta vez no lo dice: el de antes no cuenta.
    mac.decir("a", Senal::Terminado);
    mac.vuelta();
    assert!(mac.tarea("a").hablado.terminado.is_none());
    mac.vueltas(3);
    assert_eq!(mac.dicho.last(), Some(&Recado::HasAcabado));
}

#[test]
fn vale_aunque_su_programa_se_cierre_nada_mas_decirlo() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.acabar("a");
    mac.salir("a", 1);
    mac.vueltas(3);
    assert_eq!(mac.fase("a"), &LISTA);
    assert_eq!(mac.aperturas["a"], 1, "no se vuelve a abrir");
}

#[test]
fn una_pregunta_espera_a_la_persona_sin_ocupar_el_modelo() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.pedir("b", "qwen");
    mac.vueltas(3);
    mac.preguntar("a", "¿Rojo?");
    mac.vuelta();
    assert_eq!(
        mac.fase("a"),
        &Fase::Trabajando,
        "aún no ha acabado el turno"
    );
    mac.decir("a", Senal::Terminado);
    mac.vueltas(4);
    let espera = Fase::TeEspera { que: Que::Pregunta };
    assert_eq!(mac.fase("a"), &espera);
    assert_eq!(mac.trabajan(), ["b"]);
    // Aunque se cierre su programa, la pregunta sigue ahí.
    mac.salir("a", 137);
    mac.vueltas(3);
    assert_eq!(mac.fase("a"), &espera);
    let ahora = mac.visto.ahora;
    let respuesta = Recado::Respuesta {
        pregunta: "¿Rojo?".to_owned(),
        respuesta: "Azul".to_owned(),
    };
    let tarea = mac.cambiar("a");
    tarea.hablado.contestadas = 1;
    tarea.decir(respuesta.clone(), ahora);
    mac.acabar("b");
    mac.vueltas(4);
    assert_eq!(mac.trabajan(), ["a"]);
    assert_eq!(mac.dicho, [respuesta]);
}

#[test]
fn si_la_persona_sigue_en_el_terminal_no_se_le_pregunta_nada_al_agente() {
    let mut mac = una_que_se_repasa();
    mac.acabar("a");
    mac.vueltas(2);
    assert!(matches!(mac.fase("a"), Fase::Repasando { .. }));
    mac.decir("a", Senal::Trabajando);
    mac.vuelta();
    assert_eq!(mac.fase("a"), &Fase::Trabajando, "deja el repaso");
    mac.decir("a", Senal::Terminado);
    mac.vuelta();
    // No se pierde: se comprueba otra vez, con lo que haya ahora.
    assert!(
        matches!(mac.fase("a"), Fase::Repasando { .. }),
        "{:?}",
        mac.fase("a")
    );
    mac.repasar("a", Gravedad::Leve);
    mac.vuelta();
    mac.repasar("a", Gravedad::Leve);
    mac.vuelta();
    assert_eq!(mac.fase("a"), &LISTA);
    // Ya lista, lo que siga a mano lo ve ella.
    mac.decir("a", Senal::Trabajando);
    mac.vuelta();
    mac.decir("a", Senal::Terminado);
    mac.vueltas(3);
    assert_eq!(mac.fase("a"), &LISTA);
    assert_eq!(mac.dicho, []);
}

/// Puede volver a trabajar porque acaba algo que dejó en marcha, y eso no contesta a nada.
#[test]
fn una_pregunta_sigue_en_pie_aunque_su_programa_se_mueva_solo() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    let espera = Fase::TeEspera { que: Que::Pregunta };
    let turno = |mac: &mut Mac| {
        mac.decir("a", Senal::Trabajando);
        mac.vuelta();
        mac.decir("a", Senal::Terminado);
        mac.vuelta();
    };
    mac.preguntar("a", "¿Rojo?");
    mac.decir("a", Senal::Terminado);
    mac.vuelta();
    turno(&mut mac);
    assert_eq!(mac.fase("a"), &espera);
    assert_eq!(mac.visto.preguntas(mac.tarea("a")).len(), 1);
    // Le contesta en el terminal, y pregunta otra cosa: la primera ya no espera.
    mac.preguntar("a", "¿Claro u oscuro?");
    turno(&mut mac);
    assert_eq!(mac.fase("a"), &espera);
    let quedan = mac.visto.preguntas(mac.tarea("a"));
    assert_eq!(quedan.iter().map(|p| p.id).collect::<Vec<_>>(), [2]);
    // Y si dice que ha acabado, ninguna.
    mac.decir("a", Senal::Trabajando);
    mac.vuelta();
    mac.acabar("a");
    mac.vuelta();
    assert_eq!(mac.fase("a"), &LISTA);
}

/// Un modelo que siempre pone pegas no puede tener al agente dando vueltas toda la noche.
#[test]
fn lo_que_esta_mal_vuelve_dos_veces_y_a_la_tercera_decide_la_persona() {
    let mut mac = una_que_se_repasa();
    for vuelta in 1..=3 {
        mac.acabar("a");
        mac.vueltas(2);
        mac.repasar("a", Gravedad::Grave);
        mac.vueltas(2);
        mac.repasar("a", Gravedad::Grave);
        // Que se corte Brida entre medias no da una vuelta de más.
        let guardadas = serde_json::to_string(&mac.tareas).expect("se guarda");
        mac.tareas = serde_json::from_str(&guardadas).expect("se lee");
        mac.vueltas(4);
        if vuelta < 3 {
            assert_eq!(mac.fase("a"), &Fase::Trabajando, "vuelta {vuelta}");
        }
    }
    assert_eq!(mac.fase("a"), &LISTA);
    assert_eq!((mac.dicho.len(), mac.aperturas["a"]), (2, 3));
    assert!(mac.tarea("a").repaso.mal(), "lo que queda se ve");
}

#[test]
fn las_pegas_leves_no_vuelven() {
    let mut mac = una_que_se_repasa();
    mac.acabar("a");
    mac.vueltas(2);
    mac.repasar("a", Gravedad::Leve);
    mac.vueltas(2);
    mac.repasar("a", Gravedad::Leve);
    mac.vueltas(3);
    assert_eq!(mac.fase("a"), &LISTA);
    assert_eq!(mac.dicho, []);
}

fn quien_lee(mac: &Mac) -> (String, bool) {
    match mac.fase("a") {
        Fase::Repasando {
            paso: PasoRepaso::Leyendo(quien),
        } => (quien.modelo.clone(), quien.mismo),
        otra => panic!("no lee nadie: {otra:?}"),
    }
}

#[test]
fn repasa_otro_modelo_si_cabe_al_lado_y_si_no_el_mismo() {
    for (a_la_vez, encendido, elegido, esperado) in [
        (2, None, None, ("mistral", false)),
        (3, Some("glimmer"), None, ("glimmer", false)),
        (1, None, None, ("qwen", true)),
        (3, None, Some("glimmer"), ("glimmer", false)),
    ] {
        let mut mac = Mac::nuevo(a_la_vez, 2);
        mac.gestor.otros = vec!["mistral".to_owned(), "glimmer".to_owned()];
        mac.pedir("a", "qwen");
        let repaso = &mut mac.cambiar("a").repaso;
        repaso.quiere = true;
        repaso.con = elegido.map(str::to_owned);
        mac.vueltas(3);
        if let Some(otro) = encendido {
            mac.gestor.encendidos.borrow_mut().push(otro.to_owned());
        }
        mac.acabar("a");
        mac.vueltas(2);
        mac.repasar("a", Gravedad::Leve);
        mac.vueltas(2);
        let (modelo, mismo) = quien_lee(&mac);
        assert_eq!((modelo.as_str(), mismo), esperado);
    }
}

#[test]
fn quien_repasa_ocupa_su_sitio_en_el_modelo_y_va_antes_que_las_que_esperan() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.pedir("b", "qwen");
    mac.cambiar("a").repaso.quiere = true;
    mac.vueltas(3);
    mac.acabar("a");
    mac.vueltas(4);
    // Mientras se pasan las pruebas no usa el modelo: entra la otra.
    assert_eq!(mac.trabajan(), ["b"]);
    mac.repasar("a", Gravedad::Leve);
    mac.pedir("c", "qwen");
    mac.vueltas(2);
    assert!(
        matches!(
            mac.fase("a"),
            Fase::Repasando {
                paso: PasoRepaso::PorLeer {
                    motivo: Some(Motivo::Peticiones { .. })
                }
            }
        ),
        "{:?}",
        mac.fase("a")
    );
    mac.acabar("b");
    mac.vueltas(2);
    assert_eq!(quien_lee(&mac), ("qwen".to_owned(), true));
    mac.vueltas(3);
    assert!(mac.trabajan().is_empty(), "el sitio es de quien lee");
    mac.repasar("a", Gravedad::Leve);
    mac.vueltas(3);
    assert_eq!(mac.trabajan(), ["c"]);
}

#[test]
fn con_el_mac_sin_memoria_tampoco_se_pasan_pruebas() {
    let mut mac = una_que_se_repasa();
    mac.acabar("a");
    mac.visto.presion = 4;
    mac.vueltas(3);
    let paso = PasoRepaso::PorProbar {
        motivo: Some(Motivo::Presion),
    };
    assert_eq!(mac.fase("a"), &Fase::Repasando { paso });
    mac.visto.presion = 1;
    mac.vuelta();
    assert!(matches!(
        mac.fase("a"),
        Fase::Repasando {
            paso: PasoRepaso::Probando
        }
    ));
}

/// Lo que se deja encargado por la noche llega al final solo, y se para donde haga falta la persona.
#[test]
fn la_que_sigue_sola_empieza_cuando_la_anterior_acaba_bien_sin_tocar_la_carpeta() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.pedir_tras("b", "qwen", &["a"]);
    mac.pedir_tras("c", "qwen", &["a"]);
    mac.cambiar("b").avance = Avance::Sola;
    mac.vueltas(3);
    mac.acabar("a");
    mac.vueltas(4);
    assert_eq!(mac.fase("a"), &LISTA);
    assert_eq!(
        mac.trabajan(),
        ["b"],
        "la otra espera a verla en la carpeta"
    );

    // Si se queda con algo grave, o no llega a decir que ha acabado, espera a la persona.
    for con_pegas in [true, false] {
        let mut mac = Mac::nuevo(1, 2);
        mac.pedir("a", "qwen");
        mac.pedir_tras("b", "qwen", &["a"]);
        mac.cambiar("b").avance = Avance::Sola;
        mac.vueltas(3);
        if con_pegas {
            let repaso = &mut mac.cambiar("a").repaso;
            repaso.quiere = true;
            repaso.vueltas = 2;
            mac.acabar("a");
            for _ in 0..2 {
                mac.vueltas(2);
                mac.repasar("a", Gravedad::Grave);
            }
        } else {
            mac.cambiar("a").hablado.preguntado = true;
            mac.decir("a", Senal::Terminado);
        }
        mac.vueltas(4);
        assert_eq!(mac.fase("a"), &LISTA);
        assert!(mac.trabajan().is_empty(), "con pegas: {con_pegas}");
        // La persona la da por buena.
        mac.cambiar("a").fase = Fase::Lista { confirmada: true };
        mac.vueltas(4);
        assert_eq!(mac.trabajan(), ["b"]);
    }
}

#[test]
fn una_pregunta_de_internet_no_retiene_a_la_que_ya_ha_acabado() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    let copia = mac.tarea("a").copia.clone();
    mac.visto.copias.entry(copia).or_default().pregunta = true;
    mac.vuelta();
    let que = Que::Internet;
    assert_eq!(mac.fase("a"), &Fase::TeEspera { que });
    mac.acabar("a");
    mac.vuelta();
    assert_eq!(mac.fase("a"), &LISTA);
}

/// Preguntar y decir que se ha acabado en el mismo turno no retira la pregunta. Tampoco si después se cierra su programa.
#[test]
fn lo_que_pregunta_a_la_vez_que_acaba_espera_respuesta() {
    for se_cierra in [false, true] {
        let mut mac = una_que_se_repasa();
        mac.preguntar("a", "¿Rojo?");
        mac.acabar("a");
        if se_cierra {
            mac.salir("a", 0);
        }
        mac.vueltas(3);
        let espera = Fase::TeEspera { que: Que::Pregunta };
        assert_eq!(mac.fase("a"), &espera, "se cierra: {se_cierra}");
        assert_eq!(mac.visto.preguntas(mac.tarea("a")).len(), 1);
    }
}

/// Algo que dejó en marcha acaba cuando la tarea ya está lista: no es la persona, y no vuelve a empezar la cuenta.
#[test]
fn lo_que_acaba_solo_no_da_mas_vueltas() {
    let mut mac = una_que_se_repasa();
    mac.cambiar("a").repaso.vueltas = 2;
    mac.acabar("a");
    for _ in 0..2 {
        mac.vueltas(2);
        mac.repasar("a", Gravedad::Grave);
    }
    mac.vuelta();
    assert_eq!(mac.fase("a"), &LISTA);
    mac.decir("a", Senal::Trabajando);
    mac.vuelta();
    mac.acabar("a");
    for _ in 0..2 {
        mac.vueltas(2);
        mac.repasar("a", Gravedad::Grave);
    }
    mac.vueltas(3);
    assert_eq!(mac.fase("a"), &LISTA, "decide la persona");
    assert_eq!(mac.dicho, []);
}

#[test]
fn si_el_que_se_eligio_para_repasar_ya_no_esta_lo_lee_otro_y_se_dice() {
    struct SinEl<'a>(&'a Gestor);
    impl Ayuda for SinEl<'_> {
        fn caben(&self, modelo: &str, en_uso: &[&str]) -> Cabida {
            if modelo == "borrado" {
                return Cabida::NoSeSabe;
            }
            self.0.caben(modelo, en_uso)
        }
        fn limites(&self, _: &Path, _: &str) -> Vec<(&'static str, String)> {
            Vec::new()
        }
        fn repasadores(&self, modelo: &str) -> Vec<String> {
            self.0.repasadores(modelo)
        }
    }
    let mut mac = una_que_se_repasa();
    mac.cambiar("a").repaso.con = Some("borrado".to_owned());
    mac.acabar("a");
    mac.vuelta();
    // Las pruebas han durado media hora: ese rato no cuenta para quien lee.
    mac.visto.ahora += 1_800;
    mac.repasar("a", Gravedad::Leve);
    conciliar(&mut mac.tareas, &mac.visto, &SinEl(&mac.gestor));
    let motivo = Some(Motivo::SinSaber);
    let espera = PasoRepaso::PorLeer { motivo };
    assert_eq!(mac.fase("a"), &Fase::Repasando { paso: espera });
    mac.visto.ahora += 21 * 60;
    conciliar(&mut mac.tareas, &mac.visto, &SinEl(&mac.gestor));
    assert_eq!(quien_lee(&mac), ("qwen".to_owned(), true));
    mac.repasar("a", Gravedad::Leve);
    let repaso = mac.tarea("a").repaso.json("es").expect("se ha mirado");
    assert_eq!(
        repaso["lectura"]["frase"],
        "No se ha podido usar «borrado», el que elegiste."
    );
}

#[test]
fn la_que_no_se_repasa_se_guarda_antes_de_que_otra_siga_desde_ella() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.acabar("a");
    let guardar = Accion::Repasar { id: "a".to_owned() };
    assert_eq!(mac.mirar(), std::slice::from_ref(&guardar));
    assert_eq!(mac.fase("a"), &LISTA);
    assert!(!mac.tarea("a").buena(), "aún no está guardada");
    assert_eq!(mac.vuelta(), [guardar]);
    assert_eq!(mac.vuelta(), []);
    assert!(mac.tarea("a").buena());
}

/// Quién saca a una tarea del estado en el que está. Sin caso por omisión: uno nuevo no compila hasta decirlo aquí.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Sale {
    /// Está quieta hasta que la persona diga algo, sin quitarle el sitio a ninguna otra.
    Persona,
    /// Se resuelve sola, y si no puede, tiene un plazo o unos intentos.
    Sola,
    /// Lo que le pase a la que va delante.
    LaDeDelante,
}

fn quien_la_saca(fase: &Fase) -> Sale {
    let por = |motivo: &Motivo| match motivo {
        // La que se ha quedado sin cuenta la arregla la persona en la otra tarea.
        Motivo::Tras { .. } | Motivo::Cuenta { .. } => Sale::LaDeDelante,
        Motivo::Turno
        | Motivo::Peticiones { .. }
        | Motivo::Contexto { .. }
        | Motivo::Encendiendo { .. }
        | Motivo::OtroModelo { .. }
        | Motivo::Modelo { .. }
        | Motivo::Memoria { .. }
        | Motivo::Procesos { .. }
        | Motivo::Presion
        | Motivo::SinSaber => Sale::Sola,
    };
    match fase {
        Fase::EnEspera { motivo } => por(motivo),
        Fase::Preparando {
            paso: Paso::Copia | Paso::Programa,
        }
        | Fase::Trabajando
        | Fase::Repasando {
            paso:
                PasoRepaso::PorProbar { .. }
                | PasoRepaso::Probando
                | PasoRepaso::PorLeer { .. }
                | PasoRepaso::Leyendo(_),
        } => Sale::Sola,
        Fase::TeEspera {
            que:
                Que::Permiso
                | Que::Pregunta
                | Que::Cuenta
                | Que::Cupo { .. }
                | Que::Arranque { .. }
                | Que::Empezar { .. }
                | Que::Internet
                | Que::Descartada { .. },
        }
        | Fase::Lista { .. }
        | Fase::EnCarpeta
        | Fase::Descartada
        | Fase::Parada {
            causa:
                Causa::Pedida
                | Causa::Cerrada
                | Causa::Programa { .. }
                | Causa::NoAbre { .. }
                | Causa::Copia { .. }
                | Causa::Modelo
                | Causa::Servicio { .. }
                | Causa::Colgada
                | Causa::NoAcaba
                | Causa::NoEmpieza { .. }
                | Causa::SinCerrar
                | Causa::Minutos
                | Causa::Tokens,
        } => Sale::Persona,
    }
}

/// Una tarea en cada estado del que no la saca la persona, y las que podrían quedarse a medias de algo.
fn las_que_se_mueven_solas() -> Vec<Fase> {
    let espera = |motivo| Fase::EnEspera { motivo };
    let modelo = || "qwen".to_owned();
    let repasa = |paso| Fase::Repasando { paso };
    let quien = Quien {
        modelo: modelo(),
        mismo: true,
    };
    vec![
        espera(Motivo::Turno),
        espera(Motivo::Peticiones {
            modelo: modelo(),
            trabajan: 1,
        }),
        espera(Motivo::Contexto { modelo: modelo() }),
        espera(Motivo::Encendiendo { modelo: modelo() }),
        espera(Motivo::OtroModelo { modelo: modelo() }),
        espera(Motivo::Modelo {
            frase: String::new(),
        }),
        espera(Motivo::Memoria {
            modelo: modelo(),
            pide: 1,
        }),
        espera(Motivo::Procesos { pide: 1, quedan: 0 }),
        espera(Motivo::Presion),
        espera(Motivo::SinSaber),
        Fase::Preparando { paso: Paso::Copia },
        Fase::Preparando {
            paso: Paso::Programa,
        },
        Fase::Trabajando,
        repasa(PasoRepaso::PorProbar { motivo: None }),
        repasa(PasoRepaso::Probando),
        repasa(PasoRepaso::PorLeer { motivo: None }),
        repasa(PasoRepaso::Leyendo(quien)),
        Fase::TeEspera { que: Que::Internet },
        LISTA,
    ]
}

/// Con el Mac de todas las maneras en que puede quedarse atascado y sin que nadie haga nada de lo que se pide, cada estado acaba
/// en uno que la persona ve y puede resolver.
#[test]
fn ningun_estado_dura_para_siempre() {
    /// Un gestor que nunca sabe nada, o uno que siempre tiene sitio.
    struct Fijo(Cabida);
    impl Ayuda for Fijo {
        fn caben(&self, _: &str, _: &[&str]) -> Cabida {
            self.0.clone()
        }
        fn limites(&self, _: &Path, _: &str) -> Vec<(&'static str, String)> {
            Vec::new()
        }
        fn repasadores(&self, _: &str) -> Vec<String> {
            vec!["mistral".to_owned()]
        }
    }
    let fases = las_que_se_mueven_solas();
    let sitio = Sitio {
        peticiones: 1,
        contexto: 1 << 20,
    };
    let gestores = [
        Cabida::NoSeSabe,
        Cabida::Encendido(sitio),
        Cabida::Turno("otro".to_owned()),
        Cabida::Espera("No cabe".to_owned()),
        Cabida::SinMemoria(90.0),
    ];
    let senales = [
        None,
        Some((true, None)),
        Some((true, Some(Senal::Libre))),
        Some((true, Some(Senal::Trabajando))),
        Some((false, None)),
    ];
    // Lo que se le puede estar haciendo además: nada, descartarla, cambiar su copia o guardarla.
    let encargos: [fn(&mut Tarea); 4] = [
        |_| {},
        |t| t.por_descartar = true,
        |t| t.al_cerrar = Some(AlCerrar::Resolver),
        |t| t.repaso.por_guardar = true,
    ];
    for fase in &fases {
        for cabida in &gestores {
            for (n, (sesion, presion, ocupada, encargo)) in senales
                .iter()
                .flat_map(|s| [1, 4].map(|p| (s, p)))
                .flat_map(|(s, p)| [false, true].map(|o| (s, p, o)))
                .flat_map(|(s, p, o)| encargos.map(|e| (s, p, o, e)))
                .enumerate()
            {
                let mut mac = Mac::nuevo(1, 1);
                mac.pedir("a", "qwen");
                let copia = mac.tarea("a").copia.clone();
                mac.visto.presion = presion;
                let suya = mac.visto.copias.entry(copia).or_default();
                suya.repasando = ocupada;
                suya.pregunta = matches!(fase, Fase::TeEspera { .. });
                if let Some((viva, senal)) = *sesion {
                    mac.visto
                        .sesiones
                        .insert("a".to_owned(), Sesion { viva, senal });
                }
                mac.cambiar("a").fase = fase.clone();
                encargo(mac.cambiar("a"));
                let ayuda = Fijo(cabida.clone());
                // Dos días de vueltas en las que no se hace nada de lo que se pide.
                let quieta = (0..2 * 24 * 60).any(|_| {
                    conciliar(&mut mac.tareas, &mac.visto, &ayuda);
                    mac.visto.ahora += 60;
                    let t = mac.tarea("a");
                    let pendiente = t.por_descartar || t.al_cerrar.is_some() || t.toca_guardar();
                    quien_la_saca(&t.fase) == Sale::Persona
                        && !pendiente
                        && t.atiende(&mac.visto).is_none()
                });
                assert!(
                    quieta,
                    "{fase:?} con {cabida:?} ({n}): {:?}",
                    mac.tarea("a")
                );
            }
        }
    }
}

/// Un agente que no para de dar vueltas a lo mismo también se acaba, y uno colgado se abre otra vez antes de darlo por perdido.
#[test]
fn un_turno_que_no_acaba_se_para_y_uno_colgado_se_reabre_una_vez() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    for _ in 0..23 {
        mac.visto.ahora += 3_600;
        let ahora = mac.visto.ahora;
        mac.pulso("a").ultima_actividad = ahora;
        mac.vuelta();
        assert_eq!(mac.fase("a"), &Fase::Trabajando);
    }
    mac.visto.ahora += 3_700;
    let ahora = mac.visto.ahora;
    mac.pulso("a").ultima_actividad = ahora;
    mac.vueltas(3);
    let causa = Causa::NoAcaba;
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
    assert_eq!(mac.aperturas["a"], 1);

    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.visto.ahora += 2 * 3_600;
    mac.vueltas(5);
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    assert_eq!(mac.aperturas["a"], 2);
    mac.visto.ahora += 2 * 3_600;
    mac.vueltas(5);
    let causa = Causa::Colgada;
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
}

/// Las de una noche larga esperan lo que haga falta: su plazo solo corre cuando no trabaja ninguna otra.
#[test]
fn una_cola_larga_no_es_estar_atascada() {
    let mut mac = Mac::nuevo(1, 1);
    for id in ["a", "b"] {
        mac.pedir(id, "qwen");
    }
    mac.vueltas(3);
    for _ in 0..20 {
        mac.visto.ahora += 3_600;
        let ahora = mac.visto.ahora;
        mac.pulso("a").ultima_actividad = ahora;
        mac.pulso("a").ultima_peticion = ahora;
        mac.vuelta();
        assert!(matches!(mac.fase("b"), Fase::EnEspera { .. }));
    }
    // Acaba la otra, pero el Mac anda justo: su plazo empieza ahora.
    mac.acabar("a");
    mac.visto.presion = 4;
    mac.vueltas(3);
    let motivo = Motivo::Presion;
    assert_eq!(mac.fase("b"), &Fase::EnEspera { motivo });
    mac.visto.ahora += 12 * 3_600;
    mac.vuelta();
    let frase = "Lleva doce horas sin poder empezar, sin que ninguna otra tarea se lo impida.";
    assert!(
        matches!(mac.fase("b"), Fase::Parada { causa: Causa::NoEmpieza { frase: f } } if f.starts_with(frase)),
        "{:?}",
        mac.fase("b")
    );
}

/// Quien pide descartar una tarea que no se deja cerrar tiene que enterarse, aunque su programa siga trabajando.
#[test]
fn la_que_no_se_deja_cerrar_se_queda_parada_y_lo_dice() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.cambiar("a").por_descartar = true;
    let cerrar = Accion::Cerrar { id: "a".to_owned() };
    for _ in 0..12 {
        assert_eq!(mac.mirar(), std::slice::from_ref(&cerrar));
        mac.visto.ahora += 60;
    }
    let causa = Causa::SinCerrar;
    assert_eq!(mac.fase("a"), &Fase::Parada { causa });
    assert!(!mac.tarea("a").por_descartar, "puede volver a pedirlo");
}

// Con la cuenta de la persona.

impl Mac {
    /// Una que hace un programa con la cuenta de la persona. `consentida`: puede empezar y seguir solo.
    #[expect(
        clippy::fn_params_excessive_bools,
        reason = "es el permiso que se prueba, y su nombre lo dice"
    )]
    fn pedir_a(&mut self, id: &str, programa: Programa, consentida: bool) {
        self.pedir(id, "");
        let tarea = self.cambiar(id);
        (tarea.programa, tarea.consentida) = (programa, consentida);
    }

    /// Lo que cuentan sus avisos, desde ahora.
    fn avisa(&mut self, id: &str, en: EnQue) {
        let (copia, programa) = (self.tarea(id).copia.clone(), self.tarea(id).programa);
        let mut senales = Senales::default();
        (senales.programa, senales.en, senales.desde) = (programa, en, self.visto.ahora);
        self.visto.copias.entry(copia).or_default().senales = Some(senales);
    }

    /// Lo que pide la persona con «Seguir» o «Empezar».
    fn pulsar(&mut self, id: &str) {
        let ahora = self.visto.ahora;
        let tarea = self.cambiar(id);
        tarea.pulsada = true;
        let motivo = Motivo::Turno;
        tarea.pasar(Fase::EnEspera { motivo }, ahora);
    }

    fn que(&self, id: &str) -> Option<&Que> {
        match self.fase(id) {
            Fase::TeEspera { que } => Some(que),
            _ => None,
        }
    }

    fn veces(&self, id: &str) -> u32 {
        self.aperturas.get(id).copied().unwrap_or(0)
    }
}

#[test]
fn sin_permiso_una_cuenta_solo_trabaja_cuando_lo_pide_la_persona() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir_a("a", Programa::Claude, false);
    // La acaba de pedir y puede ser ya: es ella quien la empieza.
    mac.vueltas(3);
    mac.avisa("a", EnQue::Trabajando);
    mac.vuelta();
    assert_eq!((mac.fase("a"), mac.veces("a")), (&Fase::Trabajando, 1));
    // Se cierra solo: a OMP se le abriría otra vez.
    mac.salir("a", 1);
    mac.vueltas(4);
    assert!(
        matches!(mac.que("a"), Some(Que::Empezar { frase: None, .. })),
        "{:?}",
        mac.fase("a")
    );
    mac.visto.ahora += 48 * 3_600;
    mac.vueltas(3);
    assert_eq!(mac.veces("a"), 1, "ha empezado sola");
    mac.pulsar("a");
    mac.vueltas(3);
    assert_eq!(mac.veces("a"), 2);
}

#[test]
fn lo_que_no_puede_ser_ya_vuelve_a_preguntarse_y_no_se_queda_en_la_cola() {
    let mut mac = Mac::nuevo(1, 2);
    mac.visto.idioma = "es";
    mac.pedir_a("a", Programa::Codex, false);
    mac.visto.presion = 2;
    mac.vuelta();
    let Some(Que::Empezar {
        frase: Some(frase), ..
    }) = mac.que("a")
    else {
        panic!("{:?}", mac.fase("a"));
    };
    assert!(
        frase.starts_with("El Mac anda justo de memoria.")
            && frase.contains("Codex trabaja con tu cuenta"),
        "{frase}"
    );
    mac.visto.presion = 1;
    mac.vueltas(5);
    assert_eq!(mac.veces("a"), 0);
    // La que va detrás de otra empezaría horas después de pedirla.
    mac.pedir("b", "qwen");
    mac.vueltas(3);
    mac.pedir_a("c", Programa::Claude, false);
    mac.cambiar("c").tras = vec!["b".to_owned()];
    mac.vueltas(2);
    assert!(matches!(
        mac.fase("c"),
        Fase::EnEspera {
            motivo: Motivo::Tras { .. }
        }
    ));
    mac.poner("b", Fase::EnCarpeta);
    mac.vueltas(4);
    assert!(
        matches!(mac.que("c"), Some(Que::Empezar { .. })),
        "{:?}",
        mac.fase("c")
    );
    assert_eq!(mac.veces("c"), 0);
}

#[test]
fn con_permiso_sigue_la_cola_y_al_quitarlo_no_empieza_ninguna_mas() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir_a("a", Programa::Claude, true);
    mac.pedir_a("b", Programa::Claude, true);
    mac.cambiar("b").tras = vec!["a".to_owned()];
    mac.vueltas(3);
    mac.avisa("a", EnQue::Trabajando);
    mac.vuelta();
    // Lo retira con una en marcha: esa acaba su turno.
    for id in ["a", "b"] {
        mac.cambiar(id).consentida = false;
    }
    mac.vuelta();
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    mac.avisa("a", EnQue::Terminado);
    mac.vuelta();
    assert_eq!(
        mac.fase("a"),
        &LISTA,
        "preguntarle si ha acabado es gastar otro turno"
    );
    mac.poner("a", Fase::EnCarpeta);
    mac.vueltas(4);
    assert!(
        matches!(mac.que("b"), Some(Que::Empezar { .. })),
        "{:?}",
        mac.fase("b")
    );
}

#[test]
fn sin_permiso_lo_que_esta_mal_no_vuelve_solo() {
    let mut mac = Mac::nuevo(1, 2);
    mac.gestor.otros = vec!["mistral".to_owned()];
    mac.pedir_a("a", Programa::Claude, false);
    mac.cambiar("a").repaso.quiere = true;
    mac.vueltas(3);
    mac.acabar("a");
    mac.avisa("a", EnQue::Terminado);
    mac.vuelta();
    mac.repasar("a", Gravedad::Grave);
    mac.vuelta();
    let Fase::Repasando {
        paso: PasoRepaso::Leyendo(quien),
    } = mac.fase("a")
    else {
        panic!("{:?}", mac.fase("a"));
    };
    assert_eq!(
        (quien.modelo.as_str(), quien.mismo),
        ("mistral", false),
        "lo lee un modelo de este Mac"
    );
    mac.repasar("a", Gravedad::Grave);
    mac.vueltas(3);
    assert_eq!((mac.fase("a"), mac.veces("a")), (&LISTA, 1));
    assert!(mac.tarea("a").repaso.mal(), "la persona lo ve");
}

#[test]
fn quedarse_sin_cupo_para_la_cuenta_entera_y_no_las_demas() {
    let mut mac = Mac::nuevo(2, 2);
    for id in ["a", "b"] {
        mac.pedir_a(id, Programa::Claude, true);
    }
    mac.pedir_a("x", Programa::Codex, true);
    mac.pedir("o", "qwen");
    mac.vueltas(3);
    mac.avisa("a", EnQue::SinCupo);
    // «b» no ha llegado a empezar.
    mac.poner(
        "b",
        Fase::EnEspera {
            motivo: Motivo::Turno,
        },
    );
    mac.salir("b", 0);
    mac.vueltas(8);
    assert!(matches!(mac.que("a"), Some(Que::Cupo { programa }) if programa == "Claude Code"));
    let motivo = Motivo::Cuenta {
        programa: "Claude Code".to_owned(),
    };
    assert_eq!(mac.fase("b"), &Fase::EnEspera { motivo });
    assert_eq!((mac.veces("x"), mac.veces("o")), (1, 1));
    // No se reintenta sola, tampoco al día siguiente.
    let antes = mac.veces("a");
    mac.visto.ahora += 24 * 3_600;
    mac.vueltas(3);
    assert_eq!(mac.veces("a"), antes);
    // Con «Seguir» se cierra lo que hubiera, se retoma y las demás pueden seguir.
    mac.pulsar("a");
    mac.vueltas(3);
    mac.avisa("a", EnQue::Trabajando);
    mac.vueltas(6);
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    assert!(mac.veces("b") >= 1, "{:?}", mac.fase("b"));
}

#[test]
fn lo_que_dice_un_programa_con_cuenta_se_ve_como_lo_de_omp() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir_a("a", Programa::Claude, true);
    mac.vueltas(3);
    let espera = |que| Fase::TeEspera { que };
    let programa = || "Claude Code".to_owned();
    // Pregunta si se confía en la carpeta: hasta contestarle no dice nada.
    mac.avisa("a", EnQue::Abriendo);
    mac.vuelta();
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    mac.visto.ahora += 15;
    mac.vuelta();
    assert_eq!(
        mac.fase("a"),
        &espera(Que::Arranque {
            programa: programa()
        })
    );
    for (en, fase) in [
        (EnQue::Libre, Fase::Trabajando),
        (EnQue::EsperaPermiso, espera(Que::Permiso)),
        (EnQue::Trabajando, Fase::Trabajando),
        (EnQue::EsperaPregunta, espera(Que::Pregunta)),
        (EnQue::EsperaCuenta, espera(Que::Cuenta)),
        (
            EnQue::SinCupo,
            espera(Que::Cupo {
                programa: programa(),
            }),
        ),
        // La persona sigue ella en el terminal.
        (EnQue::Trabajando, Fase::Trabajando),
    ] {
        mac.avisa("a", en);
        mac.vuelta();
        assert_eq!(mac.fase("a"), &fase, "{en:?}");
    }
    // Un corte de su servicio lo arregla él casi siempre.
    mac.avisa("a", EnQue::Error);
    mac.vuelta();
    assert_eq!(mac.fase("a"), &Fase::Trabajando);
    mac.visto.ahora += 100;
    mac.vueltas(4);
    assert_eq!(mac.veces("a"), 2, "se abre otra vez una sola");
    mac.avisa("a", EnQue::Error);
    mac.visto.ahora += 100;
    mac.vueltas(4);
    let causa = Causa::Servicio {
        programa: programa(),
    };
    assert_eq!(
        (mac.fase("a"), mac.veces("a")),
        (&Fase::Parada { causa }, 2)
    );
}

/// Una versión nueva puede dejar de avisar: que haya acabado se sabe también por el canal.
#[test]
fn si_sus_avisos_no_llegan_basta_con_lo_que_dice_a_brida() {
    let mut mac = Mac::nuevo(1, 2);
    mac.pedir_a("a", Programa::Codex, true);
    mac.vueltas(3);
    mac.avisa("a", EnQue::Abriendo);
    mac.visto.ahora += 60;
    mac.vuelta();
    let copia = mac.tarea("a").copia.clone();
    let ahora = mac.visto.ahora;
    mac.visto
        .copias
        .get_mut(&copia)
        .expect("copia")
        .canal
        .terminar("Hecho", None, ahora);
    mac.vuelta();
    assert_eq!(mac.fase("a"), &LISTA);
    assert!(mac.tarea("a").hablado.terminado.is_some());
}

/// Sus procesos sí ocupan, pero no le quitan sitio a ningún modelo ni esperan por él.
#[test]
fn una_cuenta_no_ocupa_ningun_modelo() {
    let mut mac = Mac::nuevo(1, 1);
    mac.pedir("a", "qwen");
    mac.vueltas(3);
    mac.pedir_a("b", Programa::Claude, true);
    mac.pedir("c", "qwen");
    mac.vueltas(4);
    assert_eq!((mac.veces("b"), mac.veces("c")), (1, 0));
    assert!(matches!(
        mac.fase("c"),
        Fase::EnEspera {
            motivo: Motivo::Peticiones { trabajan: 1, .. }
        }
    ));
    // Sin memoria para lo que compile, tampoco ella.
    mac.visto.libres_gib = 1.0;
    mac.pedir_a("d", Programa::Claude, true);
    mac.vuelta();
    assert!(matches!(
        mac.fase("d"),
        Fase::EnEspera {
            motivo: Motivo::Procesos { .. }
        }
    ));
}

#[test]
fn sin_ningun_modelo_local_que_la_lea_se_dice_y_no_se_espera() {
    let mut mac = Mac::nuevo(1, 1);
    mac.visto.idioma = "es";
    mac.pedir_a("a", Programa::Claude, true);
    mac.cambiar("a").repaso.quiere = true;
    mac.vueltas(3);
    mac.acabar("a");
    mac.avisa("a", EnQue::Terminado);
    mac.vuelta();
    mac.repasar("a", Gravedad::Leve);
    mac.vueltas(2);
    assert_eq!(mac.fase("a"), &LISTA);
    let lectura = mac.tarea("a").repaso.lectura.clone().expect("consta");
    assert_eq!(
        lectura.frase.as_deref(),
        Some("En este Mac no hay ningún modelo que pueda leer los cambios.")
    );
}

// Lo que se dicen unas a otras.

impl Mac {
    fn mandar(&mut self, de: &str, para: &str, texto: &str) -> bool {
        let copia = self.tarea(de).copia.clone();
        let canal = &mut self.visto.copias.entry(copia).or_default().canal;
        canal.enviar(para, texto)
    }

    fn entregar(&mut self) {
        super::mensajes::entregar(&mut self.tareas, &self.visto);
    }
}

#[test]
fn un_mensaje_llega_al_empezar_el_turno_siguiente_y_una_sola_vez() {
    let mut mac = Mac::nuevo(1, 3);
    for id in ["a", "b"] {
        mac.pedir(id, "qwen");
    }
    mac.vueltas(4);
    mac.mandar("a", "b", "He cambiado el nombre de la tabla");
    mac.entregar();
    mac.entregar();
    mac.vuelta();
    assert_eq!(
        (mac.fase("b"), mac.dicho.len()),
        (&Fase::Trabajando, 0),
        "no se le interrumpe"
    );
    mac.decir("b", Senal::Terminado);
    mac.vueltas(4);
    let texto = "He cambiado el nombre de la tabla".to_owned();
    assert_eq!(
        mac.dicho,
        [Recado::Mensaje {
            de: "a".to_owned(),
            texto
        }]
    );
    assert_eq!(mac.veces("b"), 2);
}

#[test]
fn a_una_acabada_le_queda_anotado_y_no_la_resucita() {
    let mut mac = Mac::nuevo(1, 3);
    for id in ["a", "b"] {
        mac.pedir(id, "qwen");
    }
    mac.vueltas(4);
    mac.acabar("b");
    mac.vueltas(2);
    mac.mandar("a", "b", "¿Me oyes?");
    // De otra carpeta no hay a quién escribirle, ni a sí misma.
    mac.mandar("a", "a", "Yo");
    mac.entregar();
    mac.vueltas(4);
    assert_eq!((mac.fase("b"), mac.veces("b")), (&LISTA, 1));
    assert_eq!(mac.tarea("b").mensajes.len(), 1);
    assert!(mac.tarea("a").mensajes.iter().all(|m| m.suyo));
}

#[test]
fn dos_que_se_contestan_sin_parar_acaban() {
    let mut mac = Mac::nuevo(1, 3);
    for id in ["a", "b"] {
        mac.pedir(id, "qwen");
    }
    mac.vueltas(4);
    for _ in 0..200 {
        for (una, otra) in [("a", "b"), ("b", "a")] {
            if mac.fase(una) == &Fase::Trabajando {
                mac.mandar(una, otra, "¿Y tú?");
                mac.decir(una, Senal::Terminado);
            }
        }
        mac.entregar();
        mac.vuelta();
    }
    let topes = u32::try_from(crate::canal::TOPE_MENSAJES).expect("cabe");
    assert!(mac.veces("a") <= topes + 3 && mac.veces("b") <= topes + 3);
    assert_eq!((mac.fase("a"), mac.fase("b")), (&LISTA, &LISTA));
}
