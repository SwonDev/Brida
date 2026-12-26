//
//  AlmacenEstudio+Componentes.swift — resolución automática y seguimiento `plan ejecutar` de
//  componentes.
//
//  Imagen y Vídeo tienen su propio contexto `componentes` (modelo, plantilla y
//  descargas) pero comparten toda la lógica de consulta, confirmación y seguimiento.
//  El estado no se mezcla entre modalidades.
//

import Foundation
import GestorModelosCore

@MainActor
enum ModalidadComponentes: Sendable {
    case imagen, video
}

@MainActor
struct SeguimientoComponenteEstudio: Equatable, Identifiable {
    let id: String
    let archivo: String
    let carpeta: String?
    let repo: String?
    var estado: String
    var bytesHechos: Int64
    var bytesTotal: Int64?
    var sha256Esperado: String?
    var sha256Verificado: Bool
    var error: String?

    var terminado: Bool { ["completado", "fallido", "cancelado", "error"].contains(estado) }
    var fraccion: Double? {
        guard let bytesTotal, bytesTotal > 0 else { return terminado && estado == "completado" ? 1 : nil }
        return min(1, max(0, Double(bytesHechos) / Double(bytesTotal)))
    }

    var estadoVisible: String {
        switch estado {
        case "aceptado": TextosZona02a.t("zona02a.almacenestudiob29swift.001")
        case "preparando": TextosZona02a.t("zona02a.almacenestudiob29swift.002")
        case "descargando": TextosZona02a.t("zona02a.almacenestudiob29swift.015")
        case "verificando": TextosZona02a.t("zona02a.almacenestudiob29swift.014")
        case "completado": TextosZona02a.t("zona02a.almacenestudiob29swift.003")
        case "fallido", "error": TextosZona02a.t("zona02a.almacenestudiob29swift.016")
        case "cancelado": TextosZona02a.t("zona02a.almacenestudiob29swift.017")
        default: estado
        }
    }

    /// Los trabajos aceptados de un grupo, con los datos de su plan.
    static func desde(_ respuesta: RespuestaComponentes) -> [SeguimientoComponenteEstudio] {
        let planes = Dictionary(uniqueKeysWithValues: respuesta.planes.map { ($0.planId, $0) })
        return respuesta.trabajos.map { trabajo in
            let plan = trabajo.planId.flatMap { planes[$0] }
            let causa: String? = {
                if case let .fallo(_, mensaje) = trabajo.error { return mensaje }
                return trabajo.jobId == nil ? TextosZona02a.t("zona02a.almacenestudiob29swift.006") : nil
            }()
            return SeguimientoComponenteEstudio(
                id: trabajo.jobId ?? trabajo.planId ?? trabajo.archivo ?? UUID().uuidString,
                archivo: trabajo.archivo ?? plan?.archivo ?? TextosZona02a.t("zona02a.almacenestudiob29swift.007"),
                carpeta: plan?.carpeta,
                repo: plan?.repo,
                estado: causa == nil ? "aceptado" : "fallido",
                bytesHechos: 0,
                bytesTotal: plan?.bytes,
                sha256Esperado: plan?.sha256,
                sha256Verificado: false,
                error: causa)
        }
    }

    mutating func aplicar(_ respuesta: RespuestaEjecucion) {
        estado = respuesta.estado.rawValue
        if !respuesta.archivos.isEmpty {
            bytesHechos = Int64(respuesta.archivos.reduce(0) { $0 + $1.bytesHechos })
            let totales = respuesta.archivos.compactMap(\.bytesTotal).reduce(0, +)
            if totales > 0 { bytesTotal = Int64(totales) }
            sha256Esperado = respuesta.archivos.compactMap(\.sha256Esperado).first ?? sha256Esperado
            sha256Verificado = respuesta.archivos.allSatisfy(\.sha256Verificado)
        }
        if case let .fallo(_, mensaje) = respuesta.error { error = mensaje }
    }

    var comoDescarga: Descarga {
        let total = bytesTotal.flatMap { $0 >= 0 && $0 <= Int64(Int.max) ? Int($0) : nil }
        let hechos = Int(max(0, min(bytesHechos, Int64(Int.max))))
        let archivoDescarga = ArchivoDescarga(
            nombre: URL(fileURLWithPath: archivo).lastPathComponent,
            bytesTotal: total,
            bytesHechos: hechos,
            sha256Esperado: sha256Esperado,
            sha256Verificado: sha256Verificado)
        return Descarga(id: id, entrada: repo, resumen: archivo, estado: estado, mensaje: error,
                        bytesTotal: total, bytesHechos: hechos, archivos: [archivoDescarga])
    }
}

@MainActor
extension AlmacenEstudio {
    // MARK: Entradas públicas

    /// Al cambiar modelo o modo, resuelve `componentes` en segundo plano. La
    /// lista de trabajos aceptados se mantiene en `plan ejecutar` y no se
    /// cancela al cerrar la vista.
    func resolverComponentesSeleccionados() { resolverComponentes(.imagen) }

    func resolverComponentesVideoSeleccionados() { resolverComponentes(.video) }

    /// Entrada async para pruebas y «Actualizar»; usa el mismo contrato
    /// `componentes`.
    func resolverComponentesAhora() async { await resolverComponentesAhora(.imagen) }

    /// Abre la hoja «Descargar lo que falta» de la modalidad del panel que la pide.
    /// Imagen y Vídeo tienen cada una su hoja; nunca se abre la de la otra.
    func abrirConfirmacionComponentes(_ modalidad: ModalidadComponentes) {
        editarContexto(modalidad) { $0.mostrandoConfirmacion = true }
    }

    func resolverComponentesVideoAhora() async { await resolverComponentesAhora(.video) }

    func confirmarDescargaComponentes(confirmacion humana: ConfirmacionHumana?) async {
        await confirmarDescargaComponentes(.imagen, confirmacion: humana)
    }

    func confirmarDescargaComponentesVideo(confirmacion humana: ConfirmacionHumana?) async {
        await confirmarDescargaComponentes(.video, confirmacion: humana)
    }

    // MARK: Estado por modalidad

    private func contexto(_ modalidad: ModalidadComponentes) -> ContextoComponentes {
        modalidad == .imagen ? estadoComponentesImagen : estadoComponentesVideo
    }

    private func editarContexto(_ modalidad: ModalidadComponentes,
                                _ cambio: (inout ContextoComponentes) -> Void) {
        switch modalidad {
        case .imagen: cambio(&estadoComponentesImagen)
        case .video: cambio(&estadoComponentesVideo)
        }
    }

    /// Modelo y plantilla que se resuelven para esa modalidad. Solo ComfyUI
    /// publica componentes; cualquier otro motor deja el contexto vacío.
    private func objetivoB29(_ modalidad: ModalidadComponentes) -> (modeloId: String, plantilla: PlantillaGenerar?)? {
        switch modalidad {
        case .imagen:
            guard let modelo, modelo.motor == "comfyui" else { return nil }
            return (modelo.id, plantilla.map { PlantillaGenerar(id: $0.id, version: $0.version) })
        case .video:
            guard let modeloVideo, modeloVideo.motor == "comfyui" else { return nil }
            return (modeloVideo.id, plantillaVideo.map { PlantillaGenerar(id: $0.id, version: $0.version) })
        }
    }

    // MARK: Resolver

    private func resolverComponentes(_ modalidad: ModalidadComponentes) {
        editarContexto(modalidad) {
            $0.tarea?.cancel()
            $0.revision &+= 1
        }
        let revision = contexto(modalidad).revision
        guard !sembrandoCapturaComponentes, let objetivo = objetivoB29(modalidad) else {
            editarContexto(modalidad) {
                $0.respuesta = nil
                $0.resolviendo = false
                $0.error = nil
                $0.trabajos = []
            }
            return
        }
        editarContexto(modalidad) {
            $0.respuesta = nil
            $0.error = nil
            $0.trabajos = []
            $0.resolviendo = true
        }
        let tarea = Task { [weak self] in
            guard let self else { return }
            await self.consultarComponentes(modeloId: objetivo.modeloId, plantilla: objetivo.plantilla,
                                            revision: revision, modalidad: modalidad)
        }
        editarContexto(modalidad) { $0.tarea = tarea }
    }

    private func resolverComponentesAhora(_ modalidad: ModalidadComponentes) async {
        // La usa el propio sondeo `plan ejecutar` al terminar. No cancelar la
        // tarea aquí: si la llamada nace desde ese sondeo, se anularía a sí
        // misma y descartaría la respuesta `componentes` final.
        editarContexto(modalidad) { $0.revision &+= 1 }
        let revision = contexto(modalidad).revision
        guard let objetivo = objetivoB29(modalidad) else {
            editarContexto(modalidad) {
                $0.respuesta = nil
                $0.resolviendo = false
            }
            return
        }
        editarContexto(modalidad) {
            $0.respuesta = nil
            $0.error = nil
            $0.resolviendo = true
        }
        await consultarComponentes(modeloId: objetivo.modeloId, plantilla: objetivo.plantilla,
                                   revision: revision, modalidad: modalidad)
    }

    private func consultarComponentes(modeloId: String, plantilla: PlantillaGenerar?,
                                      revision: Int, modalidad: ModalidadComponentes) async {
        do {
            let respuesta = try await cliente.resolverComponentes(modelo: modeloId, plantilla: plantilla)
            guard revision == contexto(modalidad).revision, !Task.isCancelled else { return }
            guard respuesta.modelo == nil || respuesta.modelo == modeloId else {
                editarContexto(modalidad) {
                    $0.error = TextosZona02a.t("zona02a.almacenestudiob29swift.004")
                    $0.respuesta = nil
                    $0.resolviendo = false
                }
                return
            }
            editarContexto(modalidad) {
                $0.respuesta = respuesta
                $0.error = nil
            }
        } catch {
            guard revision == contexto(modalidad).revision, !Task.isCancelled else { return }
            editarContexto(modalidad) {
                $0.error = Self.mensajeErrorComponentes(error)
                $0.respuesta = nil
            }
        }
        if revision == contexto(modalidad).revision {
            editarContexto(modalidad) { $0.resolviendo = false }
        }
    }

    // MARK: Confirmar y seguir

    /// Solo la hoja crea la marca humana; aquí se firma una única vez la huella
    /// del grupo, que el backend verifica antes de ejecutar todos los planes.
    private func confirmarDescargaComponentes(_ modalidad: ModalidadComponentes,
                                              confirmacion humana: ConfirmacionHumana?) async {
        let actual = contexto(modalidad)
        guard let preparada = actual.respuesta,
              preparada.estado == .preparado,
              let grupo = preparada.grupoId, !grupo.isEmpty,
              let huella = preparada.confirmacion?.huella, !huella.isEmpty,
              let modeloId = objetivoB29(modalidad)?.modeloId,
              preparada.modelo == nil || preparada.modelo == modeloId,
              humana?.autoriza(accion: AccionFirmableBrida.generarComponentes.rawValue, huella: huella) == true else {
            editarContexto(modalidad) {
                $0.error = TextosZona02a.t("zona02a.almacenestudiob29swift.005")
            }
            return
        }
        let revision = actual.revision
        editarContexto(modalidad) {
            $0.resolviendo = true
            $0.error = nil
        }
        do {
            let firma = try await firmador.firmar(accion: AccionFirmableBrida.generarComponentes.rawValue,
                                                  huella: huella, confirmacion: humana)
            guard revision == contexto(modalidad).revision,
                  contexto(modalidad).respuesta?.grupoId == grupo,
                  objetivoB29(modalidad)?.modeloId == modeloId else { return }
            let respuesta = try await cliente.confirmarComponentes(grupoId: grupo, huella: huella, firma: firma)
            guard revision == contexto(modalidad).revision else { return }
            editarContexto(modalidad) {
                $0.respuesta = respuesta
                $0.resolviendo = false
            }
            iniciarSeguimientoComponentes(respuesta, revision: revision, modalidad: modalidad)
        } catch {
            if revision == contexto(modalidad).revision {
                editarContexto(modalidad) {
                    $0.error = Self.mensajeErrorComponentes(error)
                    $0.resolviendo = false
                }
            }
        }
    }

    private func iniciarSeguimientoComponentes(_ respuesta: RespuestaComponentes, revision: Int,
                                               modalidad: ModalidadComponentes) {
        let trabajos = SeguimientoComponenteEstudio.desde(respuesta)
        editarContexto(modalidad) { $0.trabajos = trabajos }
        guard trabajos.contains(where: { !$0.terminado }) else {
            if !trabajos.isEmpty {
                let tarea = Task { [weak self] in
                    guard let self else { return }
                    await self.resolverComponentesAhora(modalidad)
                }
                editarContexto(modalidad) { $0.tarea = tarea }
            }
            return
        }
        let tarea = Task { [weak self] in
            guard let self else { return }
            await self.seguirTrabajosComponentes(revision: revision, modalidad: modalidad)
        }
        editarContexto(modalidad) { $0.tarea = tarea }
    }

    private func seguirTrabajosComponentes(revision: Int, modalidad: ModalidadComponentes) async {
        while revision == contexto(modalidad).revision, !Task.isCancelled,
              contexto(modalidad).trabajos.contains(where: { !$0.terminado }) {
            for indice in contexto(modalidad).trabajos.indices
            where !contexto(modalidad).trabajos[indice].terminado {
                let jobId = contexto(modalidad).trabajos[indice].id
                do {
                    let estado = try await cliente.estadoEjecucion(jobId: jobId)
                    guard revision == contexto(modalidad).revision, !Task.isCancelled else { return }
                    aplicar(estado, a: indice, modalidad: modalidad)
                } catch {
                    guard revision == contexto(modalidad).revision, !Task.isCancelled else { return }
                    editarContexto(modalidad) { $0.trabajos[indice].error = Self.mensajeErrorComponentes(error) }
                }
            }
            if contexto(modalidad).trabajos.contains(where: { !$0.terminado }) {
                try? await Task.sleep(for: .milliseconds(850))
            }
        }
        guard revision == contexto(modalidad).revision, !Task.isCancelled,
              objetivoB29(modalidad) != nil else { return }
        await resolverComponentesAhora(modalidad)
    }

    private func aplicar(_ respuesta: RespuestaEjecucion, a indice: Int, modalidad: ModalidadComponentes) {
        guard contexto(modalidad).trabajos.indices.contains(indice) else { return }
        var trabajo = contexto(modalidad).trabajos[indice]
        trabajo.aplicar(respuesta)
        editarContexto(modalidad) { $0.trabajos[indice] = trabajo }
    }


    // MARK: «Generar» autodetecta, descarga y configura

    /// Si pulsar «Generar» tiene una acción automática sobre los componentes
    /// que faltan: un grupo `componentes` preparado y firmable, o componentes
    /// ya descargados que el inventario todavía no lista. El clic en «Generar»
    /// es el consentimiento de esa descarga; la confirmación explícita se
    /// reserva para lo que el diseño ya exige.
    func accionAutomaticaComponentes(_ modalidad: ModalidadComponentes) -> Bool {
        guard !enviando,
              let respuesta = contexto(modalidad).respuesta,
              objetivoB29(modalidad) != nil,
              respuesta.modelo == nil || respuesta.modelo == objetivoB29(modalidad)?.modeloId else {
            return false
        }
        if modalidad == .video, componentesGenerar != nil { return false }
        return grupoDescargable(respuesta) || (modalidad == .video && respuesta.estado == .completo)
    }

    var accionAutomaticaComponentes: Bool { accionAutomaticaComponentes(.imagen) }
    var accionAutomaticaComponentesVideo: Bool { accionAutomaticaComponentes(.video) }

    /// Un grupo `componentes` «preparado» con id y huella firmables.
    private func grupoDescargable(_ respuesta: RespuestaComponentes) -> Bool {
        guard respuesta.estado == .preparado,
              let grupoId = respuesta.grupoId, !grupoId.isEmpty,
              let huella = respuesta.confirmacion?.huella, !huella.isEmpty else { return false }
        return true
    }

    /// Lanza la descarga del grupo preparado reutilizando el mecanismo
    /// `componentes` (sin duplicarlo): la firma lleva la huella del propio clic
    /// en «Generar», que es el consentimiento de esa descarga. Al terminar
    /// espera al seguimiento `plan ejecutar` —que re-resuelve `componentes`— y
    /// refresca el inventario para que los archivos descargados cuenten en la
    /// receta.
    func prepararGeneracionAutomatica(_ modalidad: ModalidadComponentes) async {
        let actual = contexto(modalidad)
        if let respuesta = actual.respuesta, grupoDescargable(respuesta),
           let huella = respuesta.confirmacion?.huella,
           let modeloId = objetivoB29(modalidad)?.modeloId,
           respuesta.modelo == nil || respuesta.modelo == modeloId {
            let marca = ConfirmacionHumana.trasClicExplicito(
                accion: AccionFirmableBrida.generarComponentes.rawValue, huella: huella)
            await confirmarDescargaComponentes(modalidad, confirmacion: marca)
            guard contexto(modalidad).error == nil else { return }
            await contexto(modalidad).tarea?.value
        }
        if contexto(modalidad).respuesta?.estado == .completo,
           modalidad == .video, componentesGenerar == nil {
            await refrescarCabeAhora()
            if componentesGenerar == nil { await refrescarCabeAhora() }
        }
    }
    // MARK: Capturas y errores

#if !BRIDA_SIN_CAPTURAS
    func prepararCapturaComponentes(_ escenario: String) async {
        sembrandoCapturaComponentes = true
        defer { sembrandoCapturaComponentes = false }
        guard ArgumentosCaptura.esCaptura,
              let url = Bundle.module.url(forResource: "generar_recursos_real", withExtension: "json",
                                          subdirectory: "CapturasEstudio"),
              let datos = try? Data(contentsOf: url),
              let recursos = try? JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos) else {
            carga = .error(TextosZona02a.t("zona02a.almacenestudiob29swift.008"))
            return
        }
        self.recursos = recursos
        carga = .listo
        modalidad = .imagen
        modoImagen = .txt2img
        modeloId = ""
        if let primero = recursos.inicial(de: PlanEstudio.modelos(recursos), tipo: .imagen, modo: .txt2img) {
            elegirModelo(primero.id)
        }
        prompt = TextosZona02a.t("zona02a.almacenestudiob29swift.009")
        negativo = TextosZona02a.t("zona02a.almacenestudiob29swift.010")
        semilla = 424_242
        semillaFija = true
        avisoReceta = nil
        trabajo = nil
        galeria = []
        galeriaLeida = true
        videos = []
        let fixture: String
        switch escenario {
        case "componentes-completo": fixture = "componentes_completo_real"
        case "componentes-confirmacion", "componentes": fixture = "componentes_preparado_real"
        default:
            carga = .error(TextosZona02a.t("zona02a.almacenestudiob29swift.011"))
            return
        }
        fixtureComponentesCaptura(fixture)
        mostrandoConfirmacionComponentes = escenario == "componentes-confirmacion"
    }
#endif

    static func mensajeErrorComponentes(_ error: Error) -> String {
        switch error {
        case let ErrorBackend.fallo(_, mensaje): ErrorLegible.legible(mensaje)
        case let ErrorBackend.datosNoValidos(mensaje):
            ErrorLegible.legible(mensaje, respaldo: ErrorLegible.causaFormato)
        case ErrorBackend.confirmacionInvalida: TextosZona02a.t("zona02a.almacenestudiob29swift.012")
        default: ErrorLegible.causa(error)
        }
    }

#if !BRIDA_SIN_CAPTURAS
    func fixtureComponentesCaptura(_ nombre: String) {
        guard ArgumentosCaptura.esCaptura,
              let ruta = Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: "CapturasEstudio"),
              let datos = try? Data(contentsOf: ruta),
              let respuesta = try? JSONDecoder().decode(RespuestaComponentes.self, from: datos) else {
            errorComponentes = TextosZona02a.t("zona02a.almacenestudiob29swift.013")
            return
        }
        respuestaComponentes = respuesta
        resolviendoComponentes = false
        errorComponentes = nil
        trabajosComponentes = []
    }
#endif
}
