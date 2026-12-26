//
//  VistaUso.swift — cuánto, cuándo y con qué modelos
//
//  Rangos y filtros viven en la zona fija; debajo, tres cifras, cuándo se usan los modelos, cuáles, lo creado en el
//  Estudio y lo que habría costado fuera. El historial vacío se explica; no se muestran prompts ni respuestas.
//

import GestorModelosCore
import SwiftUI

struct VistaUso: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(PreferenciasApp.self) private var preferencias
    /// La modalidad la declara `modelos-servicios` para el modelo de cada fila
    /// de uso.
    @State var servicios = AlmacenServicios()
    /// Desglose del Estudio por modalidad (solo metadatos de `generaciones`, sin
    /// textos).
    @State var estudio = DesgloseEstudioCarga()
    /// La modalidad elegida se conserva entre reinicios.
    @AppStorage("b4.uso.modalidad") private var filtroModalidadRaw = ""
    private var filtroModalidad: ModalidadBrida? { ModalidadBrida(rawValue: filtroModalidadRaw) }
    private func setFiltroModalidad(_ modalidad: ModalidadBrida?) {
        filtroModalidadRaw = modalidad?.rawValue ?? ""
    }
    /// La tarifa del servicio con el que la persona eligió comparar; nil si no ha elegido.
    @State private var tarifas: TarifasUso? = TarifasUso.cargar()
    /// Barra de filtros plegada, recordada entre sesiones.
    @AppStorage("b4.uso.filtros.plegada") private var barraPlegada = false
    // Rango y filtros modelo/motor conservados entre reinicios. El almacén solo
    // guarda estado de sesión; la vista aplica lo persistido al entrar y guarda
    // cada cambio al salir de la vista.
    static let claveRango = "b4.uso.rango"
    @AppStorage(VistaUso.claveRango) private var rangoPersistido = 7
    @AppStorage("b4.uso.modelo") private var modeloPersistido = ""
    @AppStorage("b4.uso.motor") private var motorPersistido = ""
    /// Los menus de modelo y motor se llenan con la lectura completa (sin
    /// filtros): son las opciones del rango, no solo la selección guardada.
    @State private var opcionesCompletas: (modelos: [String], motores: [String]) = ([], [])


    /// Lo leído, sin las horas del día anterior al primero que se anuncia.
    private var todasLasFilas: [FilaUso] {
        UsoDatos.delRango(almacen.uso.valor?.filas ?? [], dias: almacen.rangoUso, ahora: almacen.ahora())
    }

    /// Filas del modelo/motor elegido (sin el filtro de modalidad): la base de
    /// todo lo que la persona lee — recuento, modalidades y exportación.
    private var filasModeloMotor: [FilaUso] {
        FiltroFilasUso.aplicar(
            todasLasFilas, modelo: almacen.filtroModeloUso, motor: almacen.filtroMotorUso,
            servicios: servicios.servicios, modalidad: nil)
    }

    private var filasFiltradas: [FilaUso] {
        FiltroFilasUso.aplicar(
            filasModeloMotor, modelo: "", motor: "",
            servicios: servicios.servicios, modalidad: filtroModalidad)
    }

    private var recuentosModalidad: [ModalidadBrida: Int] {
        ModalidadBrida.recuentos(filasModeloMotor.map {
            ModalidadesDeclaradas.claves(filaUso: $0, servicios: servicios.servicios)
        })
    }

    private var usoFiltrado: RespuestaUso? { almacen.uso.valor?.con(filas: filasFiltradas) }

    private var opciones: (modelos: [String], motores: [String]) {
        opcionesCompletas.modelos.isEmpty
            ? AlmacenApp.opcionesUso(almacen.uso.valor)
            : opcionesCompletas
    }

    var body: some View {
        ContenedorSeccion {
            controles
        } contenido: {
            contenido
        }
        .cabeceraBrida(
            subtitulo: TextosZona02d.t("uso.subtitulo"),
            marca: almacen.uso.marca
        )
        .onAppear {
            // Al entrar se aplica lo persistido antes del primer fotograma y de la primera lectura.
            almacen.rangoUso = rangoPersistido
            almacen.filtroModeloUso = modeloPersistido
            almacen.filtroMotorUso = motorPersistido
        }
        .task {
            async let uso: Void = LecturaAlEntrar.uso(almacen, estudio: estudio)
            async let motores: Void = LecturaAlEntrar.servicios(servicios, almacen)
            _ = await (uso, motores)
        }
        // El rango se persiste en el selector, que es la única vía de cambio
        // de la persona: cada cambio exige una lectura nueva, y el agregado
        // del backend depende de los días, no solo de la etiqueta.
        .onChange(of: almacen.filtroModeloUso) { _, nuevo in modeloPersistido = nuevo }
        .onChange(of: almacen.filtroMotorUso) { _, nuevo in motorPersistido = nuevo }
        // El desglose del Estudio depende del mismo rango: cada cambio exige
        // una lectura nueva.
        .onChange(of: almacen.rangoUso) { _, nuevo in
            Task { await estudio.cargar(dias: nuevo, ahora: almacen.ahora()) }
        }
        .onChange(of: almacen.uso.valor, initial: true) { _, valor in
            // La lectura es siempre completa: las opciones salen de ella, no de
            // la selección guardada, con los filtros persistidos o sin ellos.
            if let valor {
                opcionesCompletas = AlmacenApp.opcionesUso(valor.con(filas: todasLasFilas))
            }
        }
    }

    private var controles: some View {
        let rango = SelectorBrida(
            opciones: [(1, TextosZona02d.t("uso.rango.hoy")), (7, TextosZona02d.t("uso.rango.7-dias")), (30, TextosZona02d.t("uso.rango.30-dias")), (90, TextosZona02d.t("uso.rango.90-dias"))],
            seleccion: Binding(get: { almacen.rangoUso }, set: { nuevo in
                almacen.rangoUso = nuevo
                rangoPersistido = nuevo
                Task { await almacen.cargarUso() }
            }),
            etiquetaAccesible: TextosZona02d.t("uso.rango.etiqueta"))
        // El rango vive dentro de `BarraFiltrosBrida` (ranura `orden`) para que nunca
        // sume una tercera fila a ancho estrecho; el recuento y «Ocultar barra» pasan
        // a «Más» automáticamente con `ViewThatFits`.
        return BarraFiltrosBrida(
            consulta: .constant(""),
            seccion: TextosZona02d.t("uso.titulo"),
            activos: activosUso,
            vista: .constant(.lista),
            recuento: textoRecuento,
            plegada: $barraPlegada,
            mostrarBusqueda: false,
            mostrarVista: false,
            orden: { rango },
            filtros: { filtrosUso })
    }

    /// Se filtra por identificador; se lee el nombre.
    private func nombreModelo(_ id: String) -> String { almacen.nombreVisibleModelo(id) ?? id }
    private static func nombreMotor(_ id: String) -> String { PresentacionEvento.motorPresentado(id) ?? id }

    private var activosUso: [FiltroActivoBrida] {
        var lista: [FiltroActivoBrida] = []
        if !almacen.filtroModeloUso.isEmpty {
            lista.append(FiltroActivoBrida(id: "modelo", titulo: nombreModelo(almacen.filtroModeloUso)) { almacen.filtroModeloUso = "" })
        }
        if !almacen.filtroMotorUso.isEmpty {
            lista.append(FiltroActivoBrida(id: "motor", titulo: Self.nombreMotor(almacen.filtroMotorUso)) { almacen.filtroMotorUso = "" })
        }
        if let modalidad = filtroModalidad {
            lista.append(FiltroActivoBrida(id: "modalidad", titulo: modalidad.titulo) { setFiltroModalidad(nil) })
        }
        return lista
    }

    /// Recuento de la barra de filtros: «N peticiones» cuando no se ha filtrado,
    /// «N de M peticiones» si lo hay. La base es la lectura completa: el total nunca
    /// se recorta por la selección guardada.
    static func textoRecuento(filtradas: Int, total: Int) -> String {
        filtradas == total
            ? TextosZona02d.cantidad(total, uno: "uso.registro-uno", varios: "uso.registro-otros")
            : TextosZona02d.t(total == 1 ? "uso.recuento-filtrado-uno" : "uso.recuento-filtrado-otros",
                              FormatoNumeros.entero(filtradas), FormatoNumeros.entero(total))
    }

    private var textoRecuento: String {
        !almacen.uso.fase.sePuedeContar ? "" : Self.textoRecuento(filtradas: filasFiltradas.reduce(0) { $0 + $1.peticiones },
                                                                total: todasLasFilas.reduce(0) { $0 + $1.peticiones })
    }

    @ViewBuilder private var filtrosUso: some View {
        EtiquetaBrida(TextosZona02d.t("comun.modelo"))
        FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todos"), recuento: nil, elegida: almacen.filtroModeloUso.isEmpty) {
            almacen.filtroModeloUso = ""
        }
        ForEach(opciones.modelos, id: \.self) { modelo in
            FiltroOpcionBrida(titulo: nombreModelo(modelo), recuento: nil, elegida: almacen.filtroModeloUso == modelo) {
                almacen.filtroModeloUso = modelo
            }
        }
        EtiquetaBrida(TextosZona02d.t("comun.motor"))
        FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todos"), recuento: nil, elegida: almacen.filtroMotorUso.isEmpty) {
            almacen.filtroMotorUso = ""
        }
        ForEach(opciones.motores, id: \.self) { motor in
            FiltroOpcionBrida(titulo: Self.nombreMotor(motor), recuento: nil, elegida: almacen.filtroMotorUso == motor) {
                almacen.filtroMotorUso = motor
            }
        }
        EtiquetaBrida(TextosZona02d.t("modalidad.modalidad"))
        FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todas"), recuento: nil, elegida: filtroModalidad == nil) {
            setFiltroModalidad(nil)
        }
        ForEach(ModalidadBrida.allCases, id: \.self) { modalidad in
            FiltroOpcionBrida(titulo: modalidad.titulo, recuento: almacen.uso.fase.sePuedeContar ? recuentosModalidad[modalidad] ?? 0 : nil,
                              elegida: filtroModalidad == modalidad) {
                setFiltroModalidad(modalidad)
            }
        }
    }

    @ViewBuilder
    private var contenido: some View {
        // Una vez por dibujo: lo piden el resumen, el coste, las gráficas y la exportación.
        let usoFiltrado = self.usoFiltrado
        // Con algo leído, pero nada de estos días, el rango está vacío: no son cifras a cero.
        switch UsoDatos.fase(almacen.uso.fase, filas: todasLasFilas) {
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("esqueleto.el-historial-de-uso"), forma: .uso)
        case let .error(mensaje):
            EstadoSinDatos(titulo: TextosZona02d.t("uso.error-titulo"), causa: mensaje, esError: true) {
                Task { await almacen.cargarUso() }
            }
        case .vacio:
            // El historial de `uso` puede estar vacío y aun así haber actividad
            // del Estudio: el desglose se lee también en este estado.
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                EstadoSinDatos(
                    titulo: TextosZona02d.t("uso.sin-actividad"),
                    causa: UsoDatos.motivoVacio(dias: almacen.rangoUso),
                    esError: false
                ) { Task { await almacen.cargarUso() } }
                DesgloseEstudioVista(carga: estudio, dias: almacen.rangoUso, ahora: almacen.ahora(),
                                     filtroModelo: almacen.filtroModeloUso, filtroMotor: almacen.filtroMotorUso,
                                     filtroModalidad: filtroModalidad) {
                    await estudio.cargar(dias: almacen.rangoUso, ahora: almacen.ahora())
                }
            }
        case .listo, .obsoleto:
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                ResumenUso(uso: usoFiltrado, dias: almacen.rangoUso, ahora: almacen.ahora())
                PorPiezas(en: RejillaFilasIguales(minimo: 420, espacio: Estilo.espacioTarjeta, maximoColumnas: 2)) {
                    GraficaCalorUso(puntos: UsoDatos.rejillaCalor(usoFiltrado, dias: almacen.rangoUso, ahora: almacen.ahora()))
                    ModelosUso(uso: usoFiltrado)
                }
                // La actividad del Estudio no es la de las peticiones de `uso`; se
                // lee con el mismo rango y se filtra con los mismos controles.
                DesgloseEstudioVista(carga: estudio, dias: almacen.rangoUso, ahora: almacen.ahora(),
                                     filtroModelo: almacen.filtroModeloUso, filtroMotor: almacen.filtroMotorUso,
                                     filtroModalidad: filtroModalidad) {
                    await estudio.cargar(dias: almacen.rangoUso, ahora: almacen.ahora())
                }
                CosteEvitadoVista(uso: usoFiltrado, tarifas: $tarifas)
                ExportacionUsoVista(usoFiltrado: usoFiltrado, preferencias: preferencias, tarifas: tarifas)
            }
        }
    }
}

/// Filtros visibles de Uso. El backend puede acotar la lectura, pero la vista
/// debe aplicarlos también a lo que ya tiene: elegir modelo o motor cambia
/// inmediatamente las cifras y la exportación, sin depender de una relectura.
enum FiltroFilasUso {
    static func aplicar(_ filas: [FilaUso], modelo: String, motor: String,
                        servicios: [ModeloServicio], modalidad: ModalidadBrida?) -> [FilaUso] {
        filas.filter { fila in
            guard modelo.isEmpty || fila.modelo == modelo,
                  motor.isEmpty || fila.motor == motor else { return false }
            // Sin modalidad elegida no hace falta averiguar la de cada fila.
            guard modalidad != nil else { return true }
            return ModalidadBrida.coincide(
                claves: ModalidadesDeclaradas.claves(filaUso: fila, servicios: servicios),
                con: modalidad)
        }
    }
}
