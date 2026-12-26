//
//  VistaInicio.swift — qué tienes listo y qué puedes hacer ahora
//
//  Pantalla de referencia del sistema (DESIGN.md): un único scroll dentro de `ContenedorSeccion`, cabecera por
//  preferencia y estados en la zona de resultados. Aquí viven las hojas y los avisos; la composición, en
//  `InicioGaleria`. Las cifras salen del `AlmacenApp`; lo que no se pudo leer se dice, no se estima.
//

import BarraBrida
import GestorModelosCore
import Observation
import SwiftUI

struct VistaInicio: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var estado
    @Environment(EstadoPrimeraEjecucion.self) private var primeraEjecucion
    @Environment(AlmacenDescargas.self) private var descargas: AlmacenDescargas?
    @State private var tokenCapacidad = UUID()
    @State private var liberacionRAM = EstadoLiberacionRAM.compartido
    @State private var confirmarLiberacionRAM = false
    /// La puesta en marcha se abre sola una vez por lanzamiento, y solo donde falta algo para trabajar.
    @State private var mostrarPuestaEnMarcha = false
    @State private var puestaEnMarchaEvaluada = false

    private func leerCola() async {
        if let descargas { await LecturaAlEntrar.descargas(descargas) }
    }

    var body: some View {
        ContenedorSeccion {
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                if let motivo = almacen.inicio.errorInstantanea {
                    AvisoInstantanea(motivo: motivo, hora: almacen.inicio.horaInstantanea) {
                        Task { await almacen.cargarInicio() }
                    }
                }
                if let avance = almacen.puestaEnMarcha.lineaAvance, !mostrarPuestaEnMarcha {
                    FranjaPuestaEnMarcha(avance: avance) { mostrarPuestaEnMarcha = true }
                }
                if let mejor = primeraEjecucion.oferta(de: almacen), !mostrarPuestaEnMarcha {
                    OfertaMasCapaz(modelo: mejor, descartar: { primeraEjecucion.descartar(mejor.repo) }) {
                        almacen.descargar(masCapaz: mejor)
                    }
                    .margenCaja(Estilo.espacioTarjeta)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cajaBrida()
                }
                if primeraEjecucion.mostrar {
                    VistaPrimeraEjecucion(tapada: mostrarPuestaEnMarcha)
                }
                contenido
            }
        }
        .cabeceraBrida(
            subtitulo: TextosZona02d.t("inicio.subtitulo-mac"),
            marca: almacen.inicio.marca,
            indicador: IndicadorCabecera.desde(almacen.inicio)
        )
        .task {
            // La cola es una lectura local y pequeña: va primero para que
            // «Ahora» tenga lo que está pasando sin esperar a las secciones.
            async let cola: Void = leerCola()
            await almacen.cargarSiHaceFalta(Seccion.todasPorId["inicio"]!)
            await almacen.cargarSiHaceFalta(Seccion.inventario)
            await cola
        }
        .onAppear {
            almacen.abrirVistaCapacidad(tokenCapacidad)
#if !BRIDA_SIN_CAPTURAS
            if !SemillaCapturaCapacidad.aplicar(almacen), !SemillaCapturaErrores.aplicarCapacidad(almacen) {
                Task { await almacen.cargarCapacidad(conLoReciente: true) }
            }
#else
            Task { await almacen.cargarCapacidad(conLoReciente: true) }
#endif
        }
        .onDisappear { almacen.cerrarVistaCapacidad(tokenCapacidad) }
        .task(id: almacen.preparacion) { await evaluarPuestaEnMarcha() }
        // Con la hoja cerrada, la franja también tiene que enterarse de que ya hay sitio.
        .task(id: almacen.puestaEnMarcha.sinSitio && !mostrarPuestaEnMarcha) {
            if !mostrarPuestaEnMarcha { await almacen.puestaEnMarcha.seguirElSitio() }
        }
        // Al empezar o acabar una descarga, lo que se ofrecía puede sobrar.
        .task(id: descargas?.cola.map(\.estado)) {
            if almacen.puestaEnMarcha.masCapaz != nil { await almacen.puestaEnMarcha.mirar() }
        }
        .onChange(of: almacen.puestaEnMarcha.masCapaz?.repo, initial: true) { _, _ in primeraEjecucion.seguirOferta(de: almacen) }
        .onChange(of: almacen.inventario.valor?.map(\.repo), initial: true) { _, _ in primeraEjecucion.seguirOferta(de: almacen) }
        .hojaBrida(isPresented: $mostrarPuestaEnMarcha, titulo: TextosZona02d.t("inicio.puesta-en-marcha"),
                   anchoMaximo: 1120, pieFijo: true) {
            VistaPuestaEnMarcha()
        }
        .dialogoBrida(
            TextosZona02d.t("inicio.liberar-ram"),
            isPresented: $confirmarLiberacionRAM,
            mensaje: TextosZona02d.t("inicio.liberar-ram-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("inicio.liberar-ram"), destructiva: true) {
                Task {
                    await liberacionRAM.ejecutar()
                    if let resultado = liberacionRAM.resultado, case .correcto = resultado {
                        await almacen.cargarInicio()
                        await almacen.cargarInventario()
                        await almacen.cargarCapacidad()
                    }
                }
            }
        )
    }

    /// Decide una sola vez por lanzamiento, cuando ya se sabe si este Mac puede trabajar. En capturas solo se
    /// abre si se pide.
    private func evaluarPuestaEnMarcha() async {
        guard !puestaEnMarchaEvaluada else { return }
        if ArgumentosCaptura.valor("puesta-en-marcha") != nil || ArgumentosCaptura.valor("asistente-paso") != nil {
            puestaEnMarchaEvaluada = true
            mostrarPuestaEnMarcha = true
            return
        }
        let sesion = almacen.asistentePuestaEnMarcha
        guard !ArgumentosCaptura.esCaptura, sesion.quedaPendiente else { return }
        let preparacion = almacen.preparacion
        guard preparacion != .sinComprobar else {
            await almacen.cargarCatalogoMotores()
            await almacen.asegurarDatoVivo("inventario")
            return
        }
        puestaEnMarchaEvaluada = true
        sesion.darPorHechaSiYaFunciona(preparacion)
        mostrarPuestaEnMarcha = ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(sesion.progreso, preparacion: preparacion)
    }

    @ViewBuilder
    private var contenido: some View {
        estadoInicio
    }

    @ViewBuilder
    private var estadoInicio: some View {
        switch almacen.inicio.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("esqueleto.el-estado-del-mac"), forma: .inicio)
        case .error(let motivo):
            EstadoSinDatos(titulo: TextosZona02d.t("inicio.sin-datos-salud"), causa: motivo, esError: true,
                           detalle: almacen.inicio.detalle) {
                Task { await almacen.cargarInicio() }
            }
            .centrado()
        case .listo, .vacio, .obsoleto:
            if let salud = almacen.inicio.valor, let datos = almacen.datosPanelInicio, !datos.modelos.pendiente {
                if salud.posiblePrefill {
                    AvisoPrefill(texto: textoPosiblePrefill, marca: salud.marcaBackend)
                }
                InicioPanel(datos: datos, liberacionRAM: liberacionRAM,
                            // La tarjeta de la primera vez ya lo dice, con el mismo botón.
                            elegirPrimerModelo: primeraEjecucion.mostrar ? nil : { mostrarPuestaEnMarcha = true }) {
                    confirmarLiberacionRAM = true
                }
            } else {
                // Hasta saber qué modelos hay no se dice nada de ellos.
                EstadoCargando(seccion: TextosZona02d.t("esqueleto.el-estado-del-mac"), forma: .inicio)
            }
        }
    }
}

enum ResultadoLiberacionRAM: Equatable {
    case correcto(String)
    case fallo(String)
}

struct RespuestaLiberacionRAM {
    let correcto: Bool
    let mensaje: String
}

/// Ejecuta la misma orden acotada que el menú de la barra y conserva el resultado para la vista.
@Observable
@MainActor
final class EstadoLiberacionRAM {
    static let compartido = EstadoLiberacionRAM()

    private(set) var enCurso = false
    private(set) var resultado: ResultadoLiberacionRAM?
    private let ejecutarAccion: @MainActor () async throws -> RespuestaLiberacionRAM

    init(ejecutarAccion: @escaping @MainActor () async throws -> RespuestaLiberacionRAM = {
        let salida = try await EjecutorBarra().ejecutar(.liberarTodo)
        return RespuestaLiberacionRAM(correcto: salida.correcto, mensaje: salida.mensaje)
    }) {
        self.ejecutarAccion = ejecutarAccion
    }

    func ejecutar() async {
        guard !enCurso else { return }
        enCurso = true
        resultado = nil
        defer { enCurso = false }
        do {
            let salida = try await ejecutarAccion()
            if salida.correcto {
                resultado = .correcto(salida.mensaje)
            } else {
                resultado = .fallo(TextosZona02d.t("inicio.fallo-comprueba-servicio", "\(salida.mensaje)"))
            }
        } catch {
            resultado = .fallo(TextosZona02d.t("inicio.fallo-comprueba-servicio-error", "\(BarraVM.texto(error))"))
        }
    }
}
