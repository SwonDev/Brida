//
//  BibliotecaMemoriaYCivitaiTests
//
//  Banda de la biblioteca coherente con el contenido, gráfica de Memoria que suma
//  la RAM real y ficha de Civitai con versiones, archivos y licencia.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Evidencia y coherencia", .estadoDePruebaPropio)
@MainActor
struct BibliotecaMemoriaYCivitaiTests {

    @Test("La banda de DiscoTrabajo manda: la ficha del volumen nunca dice Montado si está desmontado")
    func volumenCoherenteConLaBanda() {
        #expect(VistaAlmacenamiento.estaDesmontado(montado: true, condicionGlobal: false) == false)
        #expect(VistaAlmacenamiento.estaDesmontado(montado: true, condicionGlobal: true))
        #expect(VistaAlmacenamiento.estaDesmontado(montado: false, condicionGlobal: false))
        #expect(VistaAlmacenamiento.estaDesmontado(montado: false, condicionGlobal: true))
        let nota = VistaAlmacenamiento.notaVolumen(montado: true, condicionGlobal: true)
        #expect(nota?.contains("no está conectado") == true)
        #expect(VistaAlmacenamiento.notaVolumen(montado: true, condicionGlobal: false) == nil)

        let lectura = Date(timeIntervalSince1970: 1_795_000_000)
        let marca = MarcaFrescura(capturado: lectura, fuente: "disco", tipo: .archivoGuardado)
        let disco = DatosPanel.presentacionDisco(
            discoLibre: 669.8, discoTotal: 1907.5, marca: marca, desmontado: true,
            formatoHora: { _ in "21:14" })
        #expect(disco.obsoleto)
        #expect(disco.frescura == nil)
        #expect(!disco.detalle.contains("ahora"))
        let estado = EstadoCondiciones(activas: [.almacenamientoDesmontado])
        #expect(estado.motivoBloqueo(para: .descargar) == "El disco principal está desconectado.")

        // Las dos vistas que muestran el disco leen la misma condición global.
        let inicio = (try? fuente("Visual/InicioGaleria.swift")) ?? ""
        let nvme = (try? fuente("VistaAlmacenamiento.swift")) ?? ""
        #expect(inicio.contains("estadoCondiciones.activas.contains(.almacenamientoDesmontado)"))
        #expect(nvme.contains("estadoCondiciones.activas.contains(.almacenamientoDesmontado)"))
    }


    @Test("Con la fixture real la gráfica de Memoria suma la RAM y excluye DiscoTrabajo")
    func memoriaConFixture() throws {
        var objeto = try Fixture.objeto("real_estado_app")
        guard var crudos = objeto["modelos"] as? [[String: Any]], crudos.count >= 2 else {
            Issue.record("Fixture sin modelos")
            return
        }
        // La fixture real no trae ram_gib: inyectamos la lectura de la captura
        // que motivó (75,6 GiB de modelos dentro de 78,6 reservados).
        crudos[0]["ram_gib"] = 40.0
        crudos[1]["ram_gib"] = 35.6
        objeto["modelos"] = crudos
        let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
        let medidas = try JSONDecoder().decode(RespuestaMedidas.self, from: Fixture.datos("medidas_real_inkling"))
        let disco = try JSONDecoder().decode(DatosDisco.self, from: Data(
            #"{"libre_gib":669.8,"total_gib":1907.5,"fecha":1795000000}"#.utf8))
        var salud = SaludInicio(
            tarjetas: [], activo: nil, ociosos: 0, alertas: [], motores: [], posiblePrefill: false,
            marcaBackend: MarcaFrescura(capturado: Date(), fuente: "prueba", tipo: .lecturaViva),
            ramTotalGib: 128, wiredGib: 78.6, disco: disco, vigilante: nil)
        salud.memoriaUsadaGib = 78.6
        let filas = estado.modelos.map {
            FilaModelo(resumen: ResumenModelo.construir(modelo: $0, medidas: medidas, pruebas: []))
        }
        let datos = DatosPanel.construir(salud: salud, modelos: .leidos(filas), pruebas: [])
        let segmentos = GraficoMemoria.segmentos(datos.puntosMemoria)

        #expect(segmentos.count >= 2)
        #expect(segmentos.contains { $0.tipo == .modelos })
        #expect(segmentos.contains { $0.tipo == .wiring })
        #expect(segmentos.allSatisfy { $0.gib >= 0 })
        #expect(segmentos.allSatisfy { $0.tipo != .disco })
        #expect(datos.puntosMemoria.contains { $0.tipo == .disco })
        #expect(abs(segmentos.map(\.gib).reduce(0, +) - datos.ramTotal) < 1e-6)

        let modelos = filas.compactMap(\.modelo.ramGib).reduce(0, +)
        let usada = try #require(salud.memoriaUsadaGib)
        let reparto = DatosPanel.segmentosMemoria(ramTotal: datos.ramTotal, usada: usada, modelos: modelos)
        let resto = try #require(segmentos.first { $0.tipo == .wiring })
        #expect(abs(resto.gib - reparto.resto) < 1e-6)
    }

    @Test("Sin lectura de la memoria en uso, el reparto no se inventa con la memoria fijada")
    func memoriaSinLecturaNoInventaElReparto() {
        let salud = SaludInicio(
            tarjetas: [], activo: nil, ociosos: 0, alertas: [], motores: [], posiblePrefill: false,
            marcaBackend: MarcaFrescura(capturado: Date(), fuente: "prueba", tipo: .lecturaViva),
            ramTotalGib: 128, wiredGib: 78.6, disco: nil, vigilante: nil)
        let datos = DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: [])
        #expect(datos.ramUsada == nil)
        #expect(datos.libreRam == nil)
        #expect(datos.fraccionRam == 0)
        #expect(datos.puntosMemoria.filter { $0.tipo != .disco }.isEmpty,
                "sin memoria en uso no hay tramos de modelos, reservado ni libre")
        #expect(GraficoMemoria.segmentos(datos.puntosMemoria).isEmpty)
    }


    @Test("La ficha presenta versión, archivo con formato/precisión/tamaño/hash y licencia")
    func fichaCivitaiCompleta() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar")
        let item = try #require(respuesta.items.first)
        let version = try #require(item.versionActual)
        let archivo = try #require(version.archivoPrincipal)

        let opciones = VersionesCivitai.opciones(item.versionesCivitai)
        #expect(opciones.count == item.versionesCivitai.count)
        #expect(opciones.allSatisfy { !$0.titulo.isEmpty })
        #expect(VersionesCivitai.titulo(version).contains(version.nombre ?? "Versión"))
        #expect(VersionesCivitai.unicas(version.palabrasEntrenadas + version.palabrasEntrenadas).count
                == Set(version.palabrasEntrenadas).count)

        let detalle = FilaArchivoCivitai.detalle(archivo)
        #expect(detalle.contains(archivo.formato ?? ""))
        #expect(detalle.contains(archivo.fp ?? ""))
        #expect(detalle.contains(FormatoNumeros.bytes(archivo.bytes ?? 0)))
        let hash = try #require(FilaArchivoCivitai.hash(archivo))
        // La huella se ve abreviada, sin «SHA-256» a la vista; la completa va al botón «Copiar
        // huella», no a la línea visible.
        #expect(hash.hasPrefix("Huella del archivo · " + (archivo.sha256?.prefix(12) ?? "")))
        #expect(hash.hasSuffix(archivo.sha256?.suffix(6) ?? ""))
        #expect(!hash.contains("SHA-256"))
        #expect(!hash.contains(archivo.sha256 ?? "§"))
        #expect(archivo.escaneoLimpio)

        let filas = DatosModeloCivitai.licencia(item.permisosCivitai)
        // Matriz comercial en cuatro filas, con «Any» explícita.
        #expect(filas.map(\.0) == ["Cualquier uso comercial", "Vender imágenes",
                                   "Alquiler en Civitai", "Vender el modelo"])
        #expect(filas.first { $0.0 == "Vender imágenes" }?.1 == "Permitido")
        #expect(filas.first { $0.0 == "Alquiler en Civitai" }?.1 == "Permitido")
        #expect(filas.first { $0.0 == "Vender el modelo" }?.1 == "No permitido")
        #expect(filas.first { $0.0 == "Cualquier uso comercial" }?.1 == "Permitido")
        #expect(PresentacionLicenciaCivitai.algunaNiega(item.permisosCivitai))
        #expect(PresentacionLicenciaCivitai.resumen(item.permisosCivitai) == nil)

        // Las condiciones se dicen aparte, también con «No indicado» explícito.
        let condiciones = PresentacionLicenciaCivitai.condiciones(item.permisosCivitai)
        #expect(condiciones.map(\.titulo) == ["Usar sin dar crédito", "Crear derivados",
                                              "Publicar con otra licencia", "Solo dentro de Civitai"])
        #expect(condiciones.first { $0.titulo == "Usar sin dar crédito" }?.valor == "No permitido")
        #expect(condiciones.first { $0.titulo == "Crear derivados" }?.valor == "Permitido")
        #expect(condiciones.first { $0.titulo == "Publicar con otra licencia" }?.valor == "No permitido")

        // Sin usos comerciales informados, cada permiso ausente queda explícito.
        let sinUsos = try JSONDecoder().decode(PermisosCivitai.self, from: Data(
            #"{"allow_no_credit":null,"allow_commercial_use":[],"allow_derivatives":null,"allow_different_license":null}"#.utf8))
        #expect(DatosModeloCivitai.licencia(sinUsos).allSatisfy { $0.1 == "No indicado" })
        #expect(!PresentacionLicenciaCivitai.algunaNiega(sinUsos))
        #expect(PresentacionLicenciaCivitai.resumen(sinUsos) == nil)
        let sinPermisos = DatosModeloCivitai.licencia(nil)
        #expect(sinPermisos.map(\.0) == filas.map(\.0))
        #expect(sinPermisos.allSatisfy { $0.1 == "No indicado" })
    }

    @Test("Toda la matriz permitida sí produce un resumen; una fila nula no lo inventa")
    func resumenLicencia() throws {
        let todo = try JSONDecoder().decode(PermisosCivitai.self, from: Data(
            #"{"allow_no_credit":true,"allow_commercial_use":["Image","RentCivit","Rent","Sell"],"allow_derivatives":true,"allow_different_license":true,"matriz":{"vender_imagenes":true,"servicios_de_pago":true,"en_civitai":true,"vender_modelo":true,"alguno":true,"sin_credito":true,"derivados":true,"licencia_distinta":true}}"#.utf8))
        #expect(PresentacionLicenciaCivitai.resumen(todo) == "Uso comercial permitido en todos los casos")
        #expect(!PresentacionLicenciaCivitai.algunaNiega(todo))

        let incompleta = try JSONDecoder().decode(PermisosCivitai.self, from: Data(
            #"{"allow_no_credit":null,"allow_commercial_use":["Image"],"allow_derivatives":null,"allow_different_license":null}"#.utf8))
        #expect(PresentacionLicenciaCivitai.resumen(incompleta) == nil)
        let filasIncompletas = PresentacionLicenciaCivitai.matriz(incompleta)
        #expect(filasIncompletas.first { $0.clave == "any" }?.valor == "Permitido")
        #expect(filasIncompletas.first { $0.clave == "sell" }?.valor == "No permitido")
    }

    private func fuente(_ ruta: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(ruta), encoding: .utf8)
    }
}
