//
//  CopiaProgramada.swift — construcción única y programación de la copia
//
//  Una sola ruta arma el documento con el estado real de la app: la usa la
//  exportación manual y la copia programada. El programador no sondea: duerme
//  hasta la hora fijada, escribe con la misma validación de destino que la
//  exportación manual y poda las copias antiguas según la retención.
//

import Foundation
import GestorModelosCore

@MainActor
enum ConstructorCopiaBrida {
    /// Documento completo (v3) con las secciones locales. `consultarManifiesto`
    /// pide al backend la identidad de los modelos; si falla, el manifiesto queda vacío.
    static func documento(
        almacen: AlmacenApp,
        favoritos: AlmacenFavoritos,
        preferencias: PreferenciasApp,
        restauracion: RestauracionBrida = .compartida,
        repositorio: RepositorioRespaldoBrida = RepositorioRespaldoBrida(),
        consultarManifiesto: Bool = true
    ) async throws -> DocumentoBrida {
        // Lo dañado se guarda aparte. Con algo de otra versión, o que el disco no deja leer, no hay copia: una sin esas
        // secciones pasaría por buena y se llevaría a las anteriores al podar.
        if !favoritos.soloMemoriaParaCaptura {
            let copias = try await repositorio.apartarIlegibles(Set(SeccionRespaldoBrida.allCases), deOtraVersion: false)
            if !copias.isEmpty { PilaDeshacer.compartida.mostrarAviso(ArchivoApartado.aviso(copias)) }
        }

        var manifiesto: [ModeloManifiesto] = []
        var sinOrigen: [ModeloSinOrigenManifiesto] = []

        if consultarManifiesto, let respuesta = try? await almacen.cliente.inventarioManifiesto() {
            manifiesto = respuesta.manifiesto.compactMap { fila -> ModeloManifiesto? in
                var objeto: [String: Any] = ["origen": fila.origen, "id": fila.id]
                if let revision = fila.revision { objeto["revision"] = revision }
                if let hash = fila.hash { objeto["hash"] = hash }
                if let motor = fila.motor { objeto["motor"] = motor }
                if let archivo = fila.archivo { objeto["archivo"] = archivo }
                return ExportadorBrida.modeloManifiesto(desde: objeto)
            }
            sinOrigen = (respuesta.sinOrigen ?? []).compactMap { fila -> ModeloSinOrigenManifiesto? in
                var objeto: [String: Any] = ["id": fila.id, "motivo": fila.motivo]
                if let nombre = fila.nombre { objeto["nombre"] = nombre }
                return ExportadorBrida.modeloSinOrigen(desde: objeto)
            }
        }

        let originales = repositorio.leerConversacionesOriginales()
        let conversaciones = originales.map(RepositorioRespaldoBrida.paraCopia)
        let pegadas = await repositorio.imagenesPegadas(de: originales)
        let carpetas = repositorio.leerCarpetas()
        let coleccionesX = await repositorio.leerColeccionesX()
        let categoriasX = await repositorio.leerCategoriasX()
        let perfiles = try await almacen.perfilesParaCopia(repositorio)
        let modelos = almacen.inventario.valor?.map(\.resumen.modelo) ?? []
        let retencion = almacen.retencion.valor?.modelos ?? [:]
        let recetas = repositorio.recetasCombinadas(modelos: modelos, retencion: retencion)

        var documento = try AlmacenImportacion.construirDocumentoActual(
            preferencias: preferencias,
            restauracion: restauracion,
            favoritos: favoritos,
            almacen: almacen,
            manifiesto: manifiesto,
            sinOrigen: sinOrigen,
            conversaciones: conversaciones,
            carpetasConversaciones: carpetas,
            imagenesConversaciones: pegadas.imagenes,
            coleccionesX: coleccionesX,
            categoriasX: categoriasX,
            perfiles: perfiles.perfiles,
            recetas: recetas
        )
        documento.perfilesIlegibles = perfiles.ilegibles
        documento.imagenesFuera = pegadas.fuera
        return documento
    }
}

/// Copia automática diaria o semanal con retención. Compartido por el armazón
/// (que sostiene el bucle) y Ajustes (que edita la programación).
@MainActor
@Observable
final class ProgramadorCopiaBrida {
    static let compartido = ProgramadorCopiaBrida()

    private enum Claves {
        static let ajustes = "copia.programada.ajustes"
        static let ultima = "copia.programada.ultima"
        static let resultado = "copia.programada.resultado"
    }

    @ObservationIgnored private let defaults: UserDefaults

    private(set) var ajustes: AjustesCopiaProgramadaBrida
    private(set) var ultima: Date?
    private(set) var resultado: String
    private let acciones = AccionesEnVuelo()
    private static let claveCopia = "copia"
    /// Hay una copia escribiéndose, la haya pedido la persona o la programación.
    var copiando: Bool { acciones.enVuelo(Self.claveCopia) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ajustes = defaults.data(forKey: Claves.ajustes)
            .flatMap { try? JSONDecoder().decode(AjustesCopiaProgramadaBrida.self, from: $0) }
            ?? AjustesCopiaProgramadaBrida()
        let marca = defaults.double(forKey: Claves.ultima)
        ultima = marca > 0 ? Date(timeIntervalSince1970: marca) : nil
        resultado = defaults.string(forKey: Claves.resultado) ?? ""
    }

    var programada: Bool { ajustes.frecuencia != .manual }

    var ultimaTexto: String {
        guard let ultima else { return TextosZona02a.t("zona02a.copiaprogramadaswift.007") }
        return FormatoNumeros.fechaAbreviada(ultima)
    }

    func actualizar(_ nuevos: AjustesCopiaProgramadaBrida) {
        guard nuevos != ajustes else { return }
        ajustes = nuevos
        guardar()
    }

    /// Ejecuta la copia si la programación lo pide. Devuelve `true` si escribió.
    @discardableResult
    func ejecutarSiToca(
        ahora: Date = .now,
        documento: @MainActor () async throws -> DocumentoBrida
    ) async -> Bool {
        guard ajustes.debeEjecutar(ahora: ahora, ultima: ultima) else { return false }
        return await ejecutar(documento: documento, ahora: ahora)
    }

    @discardableResult
    func ejecutarAhora(
        ahora: Date = .now,
        documento: @MainActor () async throws -> DocumentoBrida
    ) async -> Bool {
        guard ajustes.esValido, ajustes.destino != nil else {
            resultado = TextosZona02a.t("zona02a.copiaprogramadaswift.001")
            defaults.set(resultado, forKey: Claves.resultado)
            return false
        }
        return await ejecutar(documento: documento, ahora: ahora)
    }

    /// Duerme hasta la próxima copia y la escribe; sin sondeo ni temporizadores
    /// repetidos. El armazón reinicia este bucle cuando cambian los ajustes. Una copia que falla sigue vencida: sin
    /// `esperaTrasFallo` se repetiría sin parar mientras no se pueda hacer.
    func bucle(esperaTrasFallo: Duration = .seconds(900),
               documento: @escaping @MainActor () async throws -> DocumentoBrida) async {
        while !Task.isCancelled {
            guard let espera = ajustes.segundosHastaProxima(ahora: .now, ultima: ultima) else { return }
            if espera > 0 {
                try? await Task.sleep(for: .seconds(espera))
                guard !Task.isCancelled else { return }
            }
            if await !ejecutarSiToca(documento: documento) { try? await Task.sleep(for: esperaTrasFallo) }
        }
    }

    private func ejecutar(
        documento: @MainActor () async throws -> DocumentoBrida,
        ahora: Date
    ) async -> Bool {
        var escrita = false
        await acciones.unaVez(Self.claveCopia) { escrita = await escribir(documento: documento, ahora: ahora) }
        return escrita
    }

    private func escribir(
        documento: @MainActor () async throws -> DocumentoBrida,
        ahora: Date
    ) async -> Bool {
        guard let destino = ajustes.destino else { return false }
        let carpeta = URL(fileURLWithPath: destino, isDirectory: true)
        let base: DocumentoBrida
        do {
            base = try await documento()
        } catch {
            // Una copia sin todas sus secciones no se escribe: se dice y no se marca como hecha.
            registrar(TextosBrida.texto(
                "copia.programada.preparar.fallo",
                respaldo: TextosZona02a.t("zona02a.copiaprogramadaswift.002"),
                causa: ErrorLegible.causaEnFrase(error)), ahora: ahora, exito: false)
            return false
        }
        // La copia programada nunca incluye referencias de cuentas: el
        // consentimiento es una acción explícita de cada exportación.
        let paquete: DocumentoBrida
        do {
            paquete = try ExportadorBrida.construirPaquete(
                desde: base,
                seleccion: Set(SeccionRespaldoBrida.allCases),
                consentimientoCuentas: false
            )
        } catch {
            registrar(TextosBrida.texto(
                "copia.programada.preparar.fallo",
                respaldo: TextosZona02a.t("zona02a.copiaprogramadaswift.006"),
                causa: ErrorLegible.causaEnFrase(error)), ahora: ahora, exito: false)
            return false
        }
        let datos: Data
        switch ExportadorBrida.codificarComprobada(paquete) {
        case .success(let comprobados): datos = comprobados
        case .failure(let error):
            registrar(TextosZona02a.t("zona02a.copiaprogramadaswift.005", error.motivo), ahora: ahora, exito: false)
            return false
        }
        let nombre = ExportadorBrida.nombreArchivoProgramado(fecha: ahora)
        switch ExportadorBrida.escribirArchivoSeguro(datos, en: carpeta, nombreArchivo: nombre) {
        case .success(let url):
            AjustesCopiaProgramadaBrida.podarProgramadas(en: carpeta, retencion: ajustes.retencion)
            registrar(TextosZona02a.t("zona02a.copiaprogramadaswift.004", String(describing: (url.lastPathComponent)))
                      + AlmacenImportacion.avisosDeCopia(paquete, elegidas: Set(SeccionRespaldoBrida.allCases)), ahora: ahora, exito: true)
            return true
        case .failure(let error):
            registrar(TextosZona02a.t("zona02a.copiaprogramadaswift.005", String(describing: (error.motivo))), ahora: ahora, exito: false)
            return false
        }
    }

    private func registrar(_ texto: String, ahora: Date, exito: Bool) {
        resultado = texto
        defaults.set(texto, forKey: Claves.resultado)
        if exito {
            ultima = ahora
            defaults.set(ahora.timeIntervalSince1970, forKey: Claves.ultima)
        }
    }

    private func guardar() {
        if let datos = try? JSONEncoder().encode(ajustes) {
            defaults.set(datos, forKey: Claves.ajustes)
        }
    }
}
