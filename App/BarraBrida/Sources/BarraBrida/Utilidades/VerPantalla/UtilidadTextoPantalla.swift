//
//  UtilidadTextoPantalla.swift — leer el texto de una zona de la pantalla
//
//  La zona se marca con el ratón, ScreenCaptureKit la captura en memoria y Vision la reconoce en este Mac. La imagen no
//  se escribe en ningún archivo y lo leído se copia al portapapeles.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadTextoPantalla: UtilidadBarra {
    enum Situacion: Equatable, Sendable {
        case lista
        case eligiendo
        case leyendo
    }

    let id = IdUtilidadBarra.textoPantalla
    private(set) var situacion: Situacion = .lista
    /// Cuánto se copió la última vez. Lo leído no se guarda ni en memoria: puede ser una contraseña.
    private(set) var ultimo: CuentaPantalla?
    /// El aviso de lo último que pasó cuando no se copió nada.
    private(set) var nota: String?
    /// El aviso de `nota` es un fallo y no, por ejemplo, que la zona estuviera vacía.
    private(set) var fallo = false

    @ObservationIgnored private let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let acciones: AccionesUtilidades
    @ObservationIgnored private let mostrar: @MainActor () -> Void
    @ObservationIgnored private let salida: any SalidaPortapapeles
    @ObservationIgnored private let selector: any SelectorZona
    @ObservationIgnored private let capturador: any CapturadorZona
    @ObservationIgnored private var trabajo: Task<Void, Never>?
    @ObservationIgnored private var generacion = 0

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(permisos: entorno.permisos, acciones: entorno.acciones, mostrar: entorno.mostrar,
                  salida: SalidaPortapapelesSistema(), selector: SelectorZonaSistema(), capturador: CapturadorZonaSistema())
    }

    init(permisos: any ServicioPermisosUtilidad, acciones: AccionesUtilidades = AccionesUtilidades(), mostrar: @escaping @MainActor () -> Void = {},
         salida: any SalidaPortapapeles, selector: any SelectorZona, capturador: any CapturadorZona) {
        self.permisos = permisos
        self.acciones = acciones
        self.mostrar = mostrar
        self.salida = salida
        self.selector = selector
        self.capturador = capturador
    }

    var descripcion: String { TextosTextoPantalla.t("pantalla.descripcion") }
    var permiso: PermisoUtilidad? { .grabacionPantalla }
    var motivoPermiso: String? { TextosTextoPantalla.t("pantalla.permiso.motivo") }
    var permisoConcedido: Bool { permisos.estado(.grabacionPantalla) == .concedido }

    var estado: String {
        switch situacion {
        case .eligiendo: return TextosTextoPantalla.t("pantalla.estado.eligiendo")
        case .leyendo: return TextosTextoPantalla.t("pantalla.estado.leyendo")
        case .lista:
            if let nota { return nota }
            if let ultimo { return Self.resumen(ultimo) }
            return TextosTextoPantalla.t("pantalla.estado.lista")
        }
    }

    var tono: TonoEstadoBarra {
        switch situacion {
        case .eligiendo, .leyendo: return .trabajando
        case .lista:
            if fallo { return .error }
            return ultimo != nil && nota == nil ? .activo : .desconocido
        }
    }

    static func resumen(_ cuenta: CuentaPantalla) -> String {
        let caracteres = cuenta.caracteres, codigos = cuenta.codigos
        if codigos == 0 { return TextosTextoPantalla.t("pantalla.estado.copiado", caracteres) }
        if caracteres == 0 { return TextosTextoPantalla.t("pantalla.estado.copiado.qr", codigos) }
        return TextosTextoPantalla.t("pantalla.estado.copiado.texto-y-qr", caracteres, codigos)
    }

    // MARK: Vida

    func arrancar() {
        generacion += 1
        trabajo = nil
        situacion = .lista
        ultimo = nil
        nota = nil
        fallo = false
    }

    func parar() {
        generacion += 1
        trabajo?.cancel()
        selector.cancelar()
        situacion = .lista
        ultimo = nil
        nota = nil
        fallo = false
    }

    func mando() -> AnyView? { AnyView(MandoTextoPantalla(utilidad: self)) }
    func pantalla() -> AnyView { AnyView(VistaTextoPantalla(utilidad: self)) }

    // MARK: Leer una zona

    func empezarSeleccion() {
        guard situacion == .lista else { return }
        guard permisoConcedido else {
            ultimo = nil
            nota = TextosTextoPantalla.t("pantalla.estado.falta-permiso")
            fallo = true
            return
        }
        generacion += 1
        let turno = generacion
        nota = nil
        fallo = false
        situacion = .eligiendo
        // El panel se aparta para no tapar lo que se va a leer y el foco vuelve a la app de antes.
        acciones.cerrar(false)
        selector.elegir(instruccion: TextosTextoPantalla.t("pantalla.zona.instruccion")) { [weak self] rect in
            guard let self, self.generacion == turno, self.situacion == .eligiendo else { return }
            guard let rect else {
                self.situacion = .lista
                return
            }
            self.leer(rect, turno: turno)
        }
    }

    private func leer(_ rect: CGRect, turno: Int) {
        situacion = .leyendo
        trabajo = Task { [weak self] in
            do {
                guard let self else { return }
                let imagen = try await self.capturador.capturar(rect)
                try Task.checkCancellation()
                let resultado = try await Task.detached(priority: .userInitiated) {
                    try ReconocedoresPantalla.leer(imagen)
                }.value
                guard !Task.isCancelled, self.generacion == turno else { return }
                self.aplicar(resultado)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled, self.generacion == turno else { return }
                self.situacion = .lista
                self.avisar("pantalla.estado.fallo-captura", fallo: true)
            }
        }
    }

    private func aplicar(_ resultado: ResultadoPantalla) {
        situacion = .lista
        guard !resultado.vacio else {
            return avisar("pantalla.estado.vacio", fallo: false)
        }
        guard salida.copiar(resultado.texto) else {
            return avisar("pantalla.estado.no-copiado", fallo: true)
        }
        ultimo = resultado.cuenta
    }

    /// No se ha copiado nada: se abre el panel, porque quien va a pegar no lo sabría.
    private func avisar(_ clave: String, fallo: Bool) {
        ultimo = nil
        nota = TextosTextoPantalla.t(clave)
        self.fallo = fallo
        mostrar()
    }

    /// Para las pruebas: espera a que acabe la lectura o la captura en marcha.
    func terminarPendiente() async {
        await trabajo?.value
    }

    func tecla(_ tecla: TeclaUtilidad) -> Bool {
        guard tecla.clase == .retorno, !tecla.comando, situacion == .lista else { return false }
        empezarSeleccion()
        return true
    }
}

enum TextosTextoPantalla: TextosDeUtilidad {
    static let tabla = "UtilidadTextoPantalla"
}
