//
//  CopiaSinDiscoTests.swift — mover la biblioteca cuando falta un disco, y lo que se escribe mientras tanto
//
//  Una copia no se da por completa si su origen no se puede leer entero: sin él espera, dice qué disco falta y Brida
//  sigue con la biblioteca de siempre. Cuando termina, todo lo que la app escriba va a la biblioteca nueva.
//

import Darwin
import Foundation
import os
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

private let peso = "huggingface/hub/models--org--sdxl/snapshots/abc/sdxl.safetensors"

/// La biblioteca está en un disco externo («Brida», montado en la casa) y se muda a otro («Disco»).
@MainActor
private struct EntreDosDiscos {
    enum Pieza: Sendable { case origen, destino }

    let e: EscenaCopia
    let viejo: VolumenMontado
    let detector: DetectorCambiante
    private var fuera: URL { e.raiz.appendingPathComponent("desconectados", isDirectory: true) }

    init() throws {
        e = try EscenaCopia()
        viejo = volumenSimulado(e.casa.appendingPathComponent("Brida"), uuid: "viejo")
        var previa = ConfiguracionAlmacenamiento()
        previa.adicionales = [VolumenAdicional(volumen: AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta), tipos: [])]
        try e.escribir(String(decoding: previa.codificar(), as: UTF8.self), en: e.destinos.almacenamiento)
        detector = DetectorCambiante([e.mac, viejo, e.nuevo])
        try FileManager.default.createDirectory(at: fuera, withIntermediateDirectories: true)
    }

    func disco(_ pieza: Pieza) -> VolumenMontado { pieza == .origen ? viejo : e.nuevo }

    func desconectar(_ pieza: Pieza) { Self.desconectar(disco(pieza), a: fuera, detector) }

    nonisolated static func desconectar(_ disco: VolumenMontado, a fuera: URL, _ detector: DetectorCambiante) {
        detector.poner(detector.montados().filter { $0.uuid != disco.uuid })
        rename(disco.ruta, fuera.appendingPathComponent(disco.uuid).path)
    }

    func conectar(_ pieza: Pieza) {
        rename(fuera.appendingPathComponent(disco(pieza).uuid).path, disco(pieza).ruta)
        detector.poner(detector.montados() + [disco(pieza)])
    }

    /// Corta la copia desconectando un disco en su comprobación número `tras`.
    func desconexion(de pieza: Pieza, tras: Int) -> @Sendable () -> Bool {
        let consultas = OSAllocatedUnfairLock(initialState: 0), disco = disco(pieza), fuera = fuera, detector = detector
        return {
            if consultas.withLock({ $0 += 1; return $0 }) == tras { Self.desconectar(disco, a: fuera, detector) }
            return false
        }
    }

    func pedir() throws -> CopiaPendiente {
        let plan = try CambioTroncal.planificar(datosBrida: e.datos, troncalActual: nil, nuevo: e.nuevo, detector: detector,
                                                destinos: e.destinos, dispositivoSistema: dispositivoSistemaAjeno)
        return CopiaPendiente(plan: plan, aceptaDiscoInterno: false, destinos: e.destinos)
    }

    func cortar(tras: Int = 22) async throws {
        await #expect(throws: CambioTroncal.Error.cancelada) {
            try await e.mover(pedir(), con: detector, cancelada: corteCopia(tras: tras))
        }
    }

    func espera(a pieza: Pieza) -> CopiaDeAlmacen.Estado {
        .parada(motivo: TextosZona02c.t("cambio.copia-espera-disco", disco(pieza).nombre))
    }
}

@Suite(.estadoDePruebaPropio)
@MainActor
struct CopiaSinDiscoTests {
    @Test("Sin el disco de origen, la copia espera: no cambia de disco sin los modelos")
    func origenDesconectadoAlRetomar() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let casaBrida = e.casa.appendingPathComponent("Brida"), viejo = volumenSimulado(casaBrida, uuid: "viejo")
        var previa = ConfiguracionAlmacenamiento()
        previa.adicionales = [VolumenAdicional(volumen: AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta), tipos: [])]
        try e.escribir(String(decoding: previa.codificar(), as: UTF8.self), en: e.destinos.almacenamiento)
        let detector = DetectorCambiante([e.mac, viejo, e.nuevo])
        let plan = try CambioTroncal.planificar(datosBrida: e.datos, troncalActual: nil, nuevo: e.nuevo, detector: detector,
                                                destinos: e.destinos, dispositivoSistema: dispositivoSistemaAjeno)
        await #expect(throws: CambioTroncal.Error.cancelada) {
            try await e.mover(CopiaPendiente(plan: plan, aceptaDiscoInterno: false, destinos: e.destinos), con: detector, cancelada: corteCopia(tras: 22))
        }
        let raices = e.texto(e.destinos.raices), fuera = e.raiz.appendingPathComponent("desconectado")
        try FileManager.default.moveItem(at: casaBrida, to: fuera)
        detector.poner([e.mac, e.nuevo])
        let app = e.app(detector)
        await app.retomar()
        #expect(e.texto(e.destinos.raices) == raices)
        #expect(app.estado == .parada(motivo: TextosZona02c.t("cambio.copia-espera-disco", viejo.nombre)))
        try FileManager.default.moveItem(at: fuera, to: casaBrida)
        detector.poner([e.mac, viejo, e.nuevo])
        await app.retomar()
        #expect(app.copia?.plan.pares.count == 2)
        #expect(app.estado == .copiada(enlaces: 0))
    }

    @Test("Falte el disco que falte y vuelvan en el orden que vuelvan, la copia solo se completa con los dos", arguments: [
        [.origen], [.destino], [.origen, .destino], [.destino, .origen],
    ] as [[EntreDosDiscos.Pieza]])
    private func discosAusentes(vuelven: [EntreDosDiscos.Pieza]) async throws {
        for corte in [3, 12, 22] {
            let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
            try await d.cortar(tras: corte)
            let raices = e.texto(e.destinos.raices), antes = e.arbol(e.biblioteca)
            for pieza in vuelven { d.desconectar(pieza) }
            let app = e.app(d.detector)
            for (indice, pieza) in vuelven.enumerated() {
                await app.retomar()
                #expect(app.estado == d.espera(a: vuelven[indice...].contains(.destino) ? .destino : .origen), "corte \(corte)")
                #expect(e.texto(e.destinos.raices) == raices, "corte \(corte)")
                d.conectar(pieza)
            }
            await app.retomar()
            #expect(app.estado == .copiada(enlaces: 0), "corte \(corte)")
            #expect(e.arbol(e.enElDisco) == antes, "corte \(corte)")
        }
    }

    @Test("Si un disco se va a mitad de la copia, en cualquier paso, no se cambia de disco; al volver se completa",
          arguments: [EntreDosDiscos.Pieza.origen, .destino])
    private func discoQueSeVa(pieza: EntreDosDiscos.Pieza) async throws {
        var idas = 0
        for paso in 1... {
            let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
            let raices = e.texto(e.destinos.raices), antes = e.arbol(e.biblioteca)
            let pedida = try d.pedir()
            do {
                try await e.mover(pedida, con: d.detector, cancelada: d.desconexion(de: pieza, tras: paso))
                break
            } catch { idas += 1 }
            #expect(e.texto(e.destinos.raices) == raices, "paso \(paso)")
            #expect(ConfiguracionAlmacenamiento.cargar(de: e.destinos.almacenamiento).troncal == nil, "paso \(paso)")
            let app = e.app(d.detector)
            await app.retomar()
            #expect(app.estado == d.espera(a: pieza), "paso \(paso)")
            d.conectar(pieza)
            await app.retomar()
            #expect(app.estado == .copiada(enlaces: 0), "paso \(paso)")
            #expect(e.arbol(e.enElDisco) == antes, "paso \(paso)")
        }
        #expect(idas > 15, "la copia pasa por más pasos que \(idas)")
    }

    @Test("Otro disco montado donde estaba el de origen no se copia en su lugar")
    func otroDiscoEnLaMismaRuta() async throws {
        let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
        try await d.cortar()
        let raices = e.texto(e.destinos.raices)
        d.desconectar(.origen)
        try e.escribir("ajeno", en: e.biblioteca.appendingPathComponent("models/ajeno/w.gguf"))
        d.detector.poner([e.mac, volumenSimulado(URL(fileURLWithPath: d.viejo.ruta), uuid: "ajeno"), e.nuevo])
        let app = e.app(d.detector)
        await app.retomar()
        #expect(app.estado == d.espera(a: .origen))
        #expect(e.texto(e.destinos.raices) == raices)
        #expect(!e.arbol(e.disco).contains { $0.contains("ajeno") })
    }

    @Test("Una carpeta de la biblioteca que no se puede leer detiene la copia y dice cuál es")
    func origenIlegible() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let pedida = try e.pedir(), cerrada = e.biblioteca.appendingPathComponent("models/b")
        await #expect(throws: CambioTroncal.Error.cancelada) { try await e.mover(pedida, cancelada: corteCopia(tras: 8)) }
        chmod(cerrada.path, 0)
        defer { chmod(cerrada.path, 0o755) }
        #expect(throws: MigracionAlmacenamiento.Error.self) { try e.pedir() }
        let raices = e.texto(e.destinos.raices), app = e.app(e.detector)
        await app.retomar()
        guard case let .parada(motivo) = app.estado else { Issue.record("no espera: \(app.estado)"); return }
        #expect(motivo.contains("b"))
        #expect(e.texto(e.destinos.raices) == raices)
        chmod(cerrada.path, 0o755)
        await app.retomar()
        #expect(app.estado == .copiada(enlaces: 0))
        #expect(e.arbol(e.enElDisco) == e.arbol(e.biblioteca))
    }

    @Test("Si los datos de Brida también estaban en el disco que faltaba, al terminar pide reabrir la app")
    func datosEnElDiscoAusente() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let casaBrida = e.casa.appendingPathComponent("Brida"), viejo = volumenSimulado(casaBrida, uuid: "viejo")
        let troncal = AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta)
        try e.escribir(String(decoding: ConfiguracionAlmacenamiento(troncal: troncal).codificar(), as: UTF8.self), en: e.destinos.almacenamiento)
        let datos = casaBrida.appendingPathComponent("Datos"), detector = DetectorCambiante([e.mac, viejo, e.nuevo])
        try e.escribir("charla", en: datos.appendingPathComponent("conversaciones/vieja.json"))
        let plan = try CambioTroncal.planificar(datosBrida: datos, troncalActual: troncal, nuevo: e.nuevo, detector: detector,
                                                destinos: e.destinos, dispositivoSistema: dispositivoSistemaAjeno)
        await #expect(throws: CambioTroncal.Error.cancelada) {
            try await e.mover(CopiaPendiente(plan: plan, aceptaDiscoInterno: false, destinos: e.destinos), con: detector, cancelada: corteCopia(tras: 12))
        }
        let fuera = e.raiz.appendingPathComponent("desconectado")
        try FileManager.default.moveItem(at: casaBrida, to: fuera)
        detector.poner([e.mac, e.nuevo])
        let app = CopiaDeAlmacen(destinos: e.destinos, detector: detector, dispositivoSistema: dispositivoSistemaAjeno) {
            BaseSegunTroncal.calcular(porOmision: e.datos, destinos: e.destinos, detector: detector, dispositivoSistema: dispositivoSistemaAjeno)
        }
        await app.retomar()
        #expect(app.estado == .parada(motivo: TextosZona02c.t("cambio.copia-espera-disco", viejo.nombre)))
        try FileManager.default.moveItem(at: fuera, to: casaBrida)
        detector.poner([e.mac, viejo, e.nuevo])
        await app.retomar()
        #expect(app.estado == .copiada(enlaces: 0))
        #expect(app.aviso == .reabrir)
        #expect(e.texto(e.disco.appendingPathComponent("Brida/Datos/conversaciones/vieja.json")) == "charla")
    }

    @Test("«Empezar vacío» sin el disco de origen: cuando vuelve se retira la copia a medias, nunca lo de la biblioteca en uso",
          arguments: [true, false])
    func empezarVacioSinOrigen(colocada: Bool) async throws {
        let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
        if colocada {
            let pedida = try d.pedir()
            try pedida.guardar(e.destinos)
            try await CambioTroncal.ejecutar(pedida.plan, detector: d.detector, dispositivoSistema: dispositivoSistemaAjeno) { _, _ in }
        } else {
            try await d.cortar()
        }
        d.desconectar(.origen)
        var configuracion = ConfiguracionAlmacenamiento.cargar(de: e.destinos.almacenamiento)
        configuracion.troncal = AsignacionVolumen(uuid: e.nuevo.uuid, nombre: e.nuevo.nombre, ruta: e.nuevo.ruta)
        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: e.nuevo, destinos: e.destinos, detector: d.detector,
                                    dispositivoSistema: dispositivoSistemaAjeno)
        let suyos = ["models/suyo/w.gguf", "models/a/w.gguf"].map(e.enElDisco.appendingPathComponent)
        for suyo in suyos { try e.escribir("suyo", en: suyo) }
        let app = e.app(d.detector)
        await app.retomar()
        d.conectar(.origen)
        await app.retomar()
        #expect(app.estado == .ninguna)
        for suyo in suyos { #expect(e.texto(suyo) == "suyo") }
        #expect(e.arbol(e.disco).filter { $0.hasSuffix(".gguf") } == ["AI/models/a/w.gguf", "AI/models/suyo/w.gguf"])
        #expect(CopiaPendiente.cargar(e.destinos) == nil)
        #expect(e.texto(e.biblioteca.appendingPathComponent("models/a/w.gguf")) == "peso-a")
    }

    @Test("Cancelar sin el disco de origen no borra lo copiado hasta comprobar que el original sigue ahí")
    func cancelarSinOrigen() async throws {
        let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
        try await d.cortar()
        let copiado = e.arbol(e.disco)
        d.desconectar(.origen)
        let app = e.app(d.detector)
        await app.retomar()
        await app.cancelar()
        #expect(app.estado == .ninguna)
        #expect(e.arbol(e.disco).filter { $0.hasSuffix(".gguf") } == copiado.filter { $0.hasSuffix(".gguf") && $0.contains("AI") })
        #expect(CopiaPendiente.cargar(e.destinos) != nil)
        d.conectar(.origen)
        await app.retomar()
        #expect(app.estado == .ninguna)
        #expect(e.arbol(e.disco).isEmpty)
        #expect(CopiaPendiente.cargar(e.destinos) == nil)
    }

    /// Una vez armado, se detiene la primera vez que se consulta fuera del hilo principal y responde con lo que había.
    private final class DetectorConPausa: DetectorVolumenes, @unchecked Sendable {
        let discos: DetectorCambiante
        let enPausa = OSAllocatedUnfairLock(initialState: false)
        let armado: OSAllocatedUnfairLock<Bool>
        let seguir = DispatchSemaphore(value: 0)
        init(_ discos: DetectorCambiante, armado: Bool = true) {
            self.discos = discos
            self.armado = .init(initialState: armado)
        }
        func montados() -> [VolumenMontado] {
            let actuales = discos.montados()
            if !Thread.isMainThread, armado.withLock({ previo in defer { previo = false }; return previo }) {
                enPausa.withLock { $0 = true }
                seguir.wait()
            }
            return actuales
        }
    }

    @Test("Un disco que se conecta mientras se comprueba lo pendiente no se queda sin atender")
    func avisoMientrasSeTrabaja() async throws {
        let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
        try await d.cortar()
        d.desconectar(.origen)
        let pausa = DetectorConPausa(d.detector), app = e.app(pausa)
        let tarea = Task { await app.retomar() }
        while !pausa.enPausa.withLock({ $0 }) { await Task.yield() }
        d.conectar(.origen)
        await app.retomar()
        pausa.seguir.signal()
        await tarea.value
        #expect(app.estado == .copiada(enlaces: 0))
    }

    @Test("Cancelar mientras se comprueban los discos también cancela, falten o no", arguments: [true, false])
    func cancelarMientrasSeComprueba(vuelve: Bool) async throws {
        let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
        try await d.cortar()
        d.desconectar(.origen)
        let pausa = DetectorConPausa(d.detector, armado: false), app = e.app(pausa)
        await app.retomar()
        #expect(app.estado == d.espera(a: .origen))
        if vuelve { d.conectar(.origen) }
        pausa.armado.withLock { $0 = true }
        let tarea = Task { await app.retomar() }
        while !pausa.enPausa.withLock({ $0 }) { await Task.yield() }
        await app.cancelar()
        pausa.seguir.signal()
        await tarea.value
        #expect(app.estado == .ninguna)
        if !vuelve {
            d.conectar(.origen)
            await app.retomar()
        }
        #expect(e.arbol(e.disco).isEmpty)
        #expect(CopiaPendiente.cargar(e.destinos) == nil)
    }

    @Test("Con el disco nuevo ya en uso y el anterior desconectado, lo que quedó en él se lleva cuando vuelve")
    func vuelveElAnteriorTrasConfirmar() async throws {
        let d = try EntreDosDiscos(), e = d.e; defer { e.limpiar() }
        try await e.mover(d.pedir(), con: d.detector)
        try e.escribir("tarde", en: e.biblioteca.appendingPathComponent("models/tarde/w.gguf"))
        d.desconectar(.origen)
        let app = e.app(d.detector), tarde = e.enElDisco.appendingPathComponent("models/tarde/w.gguf")
        await app.retomar()
        #expect(app.estado == .copiada(enlaces: 0))
        await app.borrarOrigen()
        #expect(app.estado == .copiada(enlaces: 0))
        #expect(e.texto(tarde) == nil)
        d.conectar(.origen)
        await app.retomar()
        #expect(e.texto(tarde) == "tarde")
        await app.borrarOrigen()
        #expect(app.estado == .ninguna)
        #expect(!FileManager.default.fileExists(atPath: e.biblioteca.path))
    }

    @Test("Sin el disco de la biblioteca, el cambio dice cuál conectar o que se puede empezar vacío")
    func avisoAlPreparar() {
        for idioma in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: idioma), aviso = TextosZona02c.t("cambio.falta-origen", "Viajes", locale: locale)
            #expect(aviso.contains("Viajes"))
            #expect(aviso.contains(TextosZona02c.t("cambio.modo-vacio", locale: locale)))
        }
        #expect(AlmacenamientoAjustesModelo.mensaje(alPreparar: CambioTroncal.Error.origenNoMontado("Viajes"))
            == TextosZona02c.t("cambio.falta-origen", "Viajes"))
    }
}

// MARK: - Lo que se escribe mientras se cambia de disco

@Suite(.estadoDePruebaPropio)
@MainActor
struct EscrituraTrasMudanzaTests {
    @Test("Lo que se escribe tras retomarse sola llega al disco nuevo")
    func conversacionTrasRetomarse() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        await #expect(throws: CambioTroncal.Error.cancelada) { try await e.mover(e.pedir(), cancelada: corteCopia(tras: 22)) }
        let chat = DirectorioConversacionesVLM(directorio: e.datos.appendingPathComponent("conversaciones"))
        let app = e.app(DetectorVolumenesSimulado(volumenes: [e.mac, e.nuevo]))
        await app.retomar()
        try e.escribir("charla", en: chat.directorio.appendingPathComponent("nueva.json"))
        #expect(e.texto(e.disco.appendingPathComponent("Brida/Datos/conversaciones/nueva.json")) == "charla")
        await app.borrarOrigen()
        #expect(e.texto(e.disco.appendingPathComponent("Brida/Datos/conversaciones/nueva.json")) == "charla")
    }

    @Test("Todo lo que la app abre al arrancar sigue a su carpeta; lo que se abrió sin disco no pasa a escribir en él")
    func almacenesAbiertos() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let sinDisco = DirectorioConversacionesVLM(directorio: BaseSegunTroncal.inerte.appendingPathComponent("conversaciones"))
        let galeria = e.biblioteca.appendingPathComponent("generaciones")
        let abiertos: [String: () -> URL] = [
            "cola del Estudio": { [r = RepositorioColaEstudio(directorio: e.datos.appendingPathComponent("estudio"))] in r.directorio },
            "estilos": { [r = RepositorioEstilosEstudio(directorio: e.datos.appendingPathComponent("estudio"))] in r.directorio },
            "glosario": { [r = RepositorioGlosarioPrompt(directorio: e.datos.appendingPathComponent("estudio"))] in r.directorio },
            "recuperación": { [r = AlmacenRecuperacionEstudio(directorio: e.datos.appendingPathComponent("recuperacion"))] in r.directorio },
            "primera ejecución": { [r = RepositorioProgresoAsistente(directorio: e.datos)] in r.archivo },
            "colecciones de X": { [r = AlmacenColeccionesX(archivo: e.datos.appendingPathComponent("X/colecciones.json"))] in r.archivo },
            "recomendados": { [r = ArchivoLocalRecomendados(directorio: e.datos)] in r.archivo ?? e.raiz },
            "memoria del Asistente": { [r = DirectorioMemoriaPersonasAsistente(directorio: e.biblioteca.appendingPathComponent("estado/asistente"))] in r.directorio },
            "galería": { [r = AlmacenEstudio(raizGaleria: galeria)] in r.raizGaleria },
        ]
        try await e.mover(e.pedir())
        for (nombre, ruta) in abiertos { #expect(ruta().path.hasPrefix(e.disco.path + "/"), "\(nombre): \(ruta().path)") }
        #expect(sinDisco.directorio.path.hasPrefix(BaseSegunTroncal.inerte.path))
    }

    @Test("Los favoritos marcados después de cambiar de disco se guardan junto a los de antes")
    func favoritos() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let favoritos = AlmacenFavoritos(directorio: e.datos)
        favoritos.alternar(FavoritoBrida(proveedor: .hf, modeloId: "uno", titulo: "uno"))
        try await e.mover(e.pedir())
        favoritos.alternar(FavoritoBrida(proveedor: .hf, modeloId: "dos", titulo: "dos"))
        let guardado = try #require(e.texto(e.disco.appendingPathComponent("Brida/Datos/favoritos.json")))
        #expect(guardado.contains("uno") && guardado.contains("dos"))
        #expect(e.texto(e.datos.appendingPathComponent("favoritos.json"))?.contains("dos") == false)
    }

    @Test("La sesión de control del Mac se sigue viendo si su carpeta se muda con la biblioteca")
    func controlDelMac() async throws {
        let e = try EscenaCopia(), supervisor = try SupervisorDePrueba(); defer { e.limpiar(); supervisor.limpiar() }
        let almacen = AlmacenControlMac(cliente: ClienteControlMacDoble(), carpeta: e.biblioteca.appendingPathComponent("estado"))
        almacen.vigilar()
        try await e.mover(e.pedir())
        NotificationCenter.default.post(name: .almacenamientoConfigActualizada, object: nil)
        try supervisor.abrirSesion(en: e.enElDisco.appendingPathComponent("estado"))
        _ = await esperarConPlazo(cada: .milliseconds(25)) { almacen.sesion != nil }
        #expect(almacen.sesion?.app.nombre == "Correo")
    }

    @Test("La galería enseña las imágenes de antes en el disco nuevo, también las que ya tenía en pantalla")
    func galeria() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let relativa = "imagen/2026-11-24/aaa/salida.png"
        let imagen = e.biblioteca.appendingPathComponent("generaciones/" + relativa)
        try e.escribir("png", en: imagen)
        var receta = try Fixture.objeto("receta_comfyui_real")
        receta["salidas"] = [["ruta": imagen.path, "mime": "image/png"]]
        try JSONSerialization.data(withJSONObject: receta).write(to: imagen.deletingLastPathComponent().appendingPathComponent("receta.json"))
        let copia = try await e.mover(e.pedir())
        let nueva = e.enElDisco.appendingPathComponent("generaciones")
        #expect(GaleriaGeneraciones.dentro(imagen.path, raiz: nueva) != nil)
        #expect(try e.borrarOrigen(copia).restantes.isEmpty)
        #expect(GaleriaGeneraciones.leer(raiz: nueva).map(\.id) == ["aaa"])
        #expect(GaleriaGeneraciones.dentro(imagen.path, raiz: nueva)?.lastPathComponent == "salida.png")
    }

    @Test("Un motor que seguía escribiendo en el disco anterior no pierde nada, y lo del nuevo manda")
    func loPosterior() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        try e.escribir("v1", en: e.datos.appendingPathComponent("estado.json"))
        try e.escribir("v1", en: e.datos.appendingPathComponent("ambos.json"))
        try await e.mover(e.pedir())
        let nuevos = e.disco.appendingPathComponent("Brida/Datos")
        // En el anterior: un modelo recién bajado, un archivo cambiado y otro que también cambió en el nuevo.
        try e.escribir("peso-c", en: e.biblioteca.appendingPathComponent("models/c/w.gguf"))
        try e.escribir("versión 2", en: e.datos.appendingPathComponent("estado.json"))
        try e.escribir("del anterior", en: e.datos.appendingPathComponent("ambos.json"))
        try e.escribir("del nuevo", en: nuevos.appendingPathComponent("ambos.json"))
        // En el nuevo, la persona borró un modelo.
        try FileManager.default.removeItem(at: e.enElDisco.appendingPathComponent("models/a"))

        let app = e.app(e.detector)
        await app.retomar()
        #expect(e.texto(e.enElDisco.appendingPathComponent("models/c/w.gguf")) == "peso-c")
        #expect(e.texto(nuevos.appendingPathComponent("estado.json")) == "versión 2")
        #expect(e.texto(nuevos.appendingPathComponent("ambos.json")) == "del nuevo")
        #expect(e.texto(e.enElDisco.appendingPathComponent("models/a/w.gguf")) == nil)
        #expect(!e.arbol(e.disco).contains { $0.contains(MigracionAlmacenamiento.nombreDiario) || $0.contains(".copia-") })

        // Lo que llega justo antes de borrar también se lleva; lo que solo está en el anterior se conserva.
        try e.escribir("peso-d", en: e.biblioteca.appendingPathComponent("models/d/w.gguf"))
        await app.borrarOrigen()
        #expect(e.texto(e.enElDisco.appendingPathComponent("models/d/w.gguf")) == "peso-d")
        #expect(e.texto(e.datos.appendingPathComponent("ambos.json")) == "del anterior")
        #expect(e.texto(e.biblioteca.appendingPathComponent("models/a/w.gguf")) == "peso-a")
        #expect(e.texto(e.biblioteca.appendingPathComponent("models/c/w.gguf")) == nil)
    }

    @Test("Ningún almacén de la app fija la carpeta de datos sin seguirla si cambia de disco")
    func ningunaRutaFija() throws {
        let fuentes = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources", isDirectory: true)
        let raiz = #"(?:AlmacenBrida\.base\(|RaizEstadoBrida\.delProceso|GaleriaGeneraciones\.raiz\b|AlmacenamientoConfig\.rutaModelos\()"#
        // Una propiedad con la ruta puesta, o asignada en el `init`; y un `init` que la recibe por omisión sin seguirla después.
        let fija = try Regex(#"(?m)^(?: {4}(?:[\w()]+ )*(?:let|var) \w+[^={\n]*=|\s+(?:self\.)?\w+ =)\s*\(?(?:\w+ \?\? )?"# + raiz + ".*$")
        let recibida = try Regex(#"init\([^{]*: URL\?? = "# + raiz)
        // La clave de las copias de prueba, que nunca cambian de disco, y lo que se calcula en cada turno o cada vez que se dibuja.
        let porUso: Set<String> = ["FirmaBrida.swift", "AlmacenChatVLM.swift", "VistaPlanCatalogo.swift"]
        var fijas: [String] = []
        for ruta in try FileManager.default.subpathsOfDirectory(atPath: fuentes.path) where ruta.hasSuffix(".swift") {
            let archivo = fuentes.appendingPathComponent(ruta)
            guard !porUso.contains(archivo.lastPathComponent) else { continue }
            let texto = try String(contentsOf: archivo, encoding: .utf8)
            fijas += texto.matches(of: fija).map { "\(ruta): \(texto[$0.range])" }
            if texto.contains(recibida), !texto.contains("RutaDeBrida(") { fijas.append("\(ruta): init") }
        }
        #expect(fijas.isEmpty, "\(fijas.joined(separator: "\n"))")
    }
}

// MARK: - Una copia sin confirmar cuyo origen cambia de forma

@Suite(.estadoDePruebaPropio)
struct CopiaConOtraFormaTests {
    private let version = "runtimes/m/actual"

    /// Deja la copia entera en su sitio y sin confirmar.
    private func enSuSitio(_ e: EscenaCopia) async throws {
        try await CambioTroncal.ejecutar(e.pedir().plan, detector: e.detector, dispositivoSistema: dispositivoSistemaAjeno) { _, _ in }
    }

    @Test("Un enlace que pasa a ser carpeta, o al revés, no impide retomar la copia", arguments: [true, false])
    func cambiaDeForma(eraEnlace: Bool) async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let url = e.biblioteca.appendingPathComponent(version), dentro = url.appendingPathComponent("bin/motor")
        func poner(enlace: Bool) throws { if enlace { try e.enlazar(version, a: "v1") } else { try e.escribir("motor", en: dentro) } }
        try poner(enlace: eraEnlace)
        try await enSuSitio(e)
        try FileManager.default.removeItem(at: url)
        try poner(enlace: !eraEnlace)
        try await e.mover(e.pedir())
        #expect(e.arbol(e.enElDisco) == e.arbol(e.biblioteca))
        #expect(MigracionAlmacenamiento.tipo(de: e.enElDisco.appendingPathComponent(version)) == (eraEnlace ? .carpeta : .enlace))
    }

    @Test("Lo que la persona puso en ese sitio no se quita")
    func conAlgoDeLaPersona() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let url = e.biblioteca.appendingPathComponent(version)
        try e.escribir("motor", en: url.appendingPathComponent("bin/motor"))
        try await enSuSitio(e)
        try e.escribir("suyo", en: e.enElDisco.appendingPathComponent(version + "/notas.txt"))
        try FileManager.default.removeItem(at: url)
        try e.enlazar(version, a: "v1")
        await #expect(throws: MigracionAlmacenamiento.Error.colision(version)) { try await e.mover(e.pedir()) }
        let copia = try #require(try e.pedir().plan.pares.last)
        let suyo = [copia.destino, copia.provisional].compactMap { e.texto($0.appendingPathComponent(version + "/notas.txt")) }
        #expect(suyo == ["suyo"])
        #expect(RaicesBackend.claves(en: e.destinos.raices)["nvme"] == e.biblioteca.path)
    }
}
