//
//  LectorBarra.swift — una pasada de estado, en proceso
//
//  Reproduce la pasada barata de `estado_menu`: catálogo, instancias, puertos
//  que escuchan, /health, /slots, huellas por libproc y los archivos del
//  vigilante y del gestor. No lanza ningún proceso.
//

import Foundation
import GestorModelosCore

public struct LectorBarra: Sendable {
    public let rutas: RutasBarra
    public let procesos: any ProcesosBarra
    public let red: any RedBarra
    public let autopiloto: FuenteAutopilotoBarra
    public let novedades: FuenteNovedadesBarra

    public init(rutas: RutasBarra = RutasBarra(),
                procesos: any ProcesosBarra = ProcesosSistemaBarra(),
                red: (any RedBarra)? = nil,
                autopiloto: FuenteAutopilotoBarra? = nil,
                novedades: FuenteNovedadesBarra? = nil) {
        self.rutas = rutas
        self.procesos = procesos
        self.red = red ?? RedLocalBarra(claves: rutas.estado("claves-motor"))
        self.autopiloto = autopiloto ?? FuenteAutopilotoBarra(ejecutor: EjecutorBarra(binario: rutas.control))
        self.novedades = novedades ?? FuenteNovedadesBarra(ejecutor: EjecutorBarra(binario: rutas.control))
    }

    public func leer() async -> EstadoBarra {
        let specs: [SpecBarra]
        do {
            specs = try CatalogoBarra.leer(rutas.catalogo)
        } catch {
            return .error(TextosZona02e.t("asistente.error.no-lectura-modelos"))
        }
        let ramActual = procesos.ramTotalGib
        let perfil = PerfilHardwareBarra.leer(rutas.estado("hardware.json"), ramActual: ramActual,
                                             limiteGraficaGib: procesos.limiteGraficaGib)
        let rendimiento = PerfilRendimientoBarra.activo(rutas.estado("perfil-rendimiento.json"))
        let presion = procesos.presion
        let memoria = JSONBarra.leer(rutas.estado("memoria-modelos.json")) as? [String: Any] ?? [:]
        let wiredMedido = JSONBarra.leer(rutas.home.appendingPathComponent(".minimax/wired-medido.json"))
            as? [String: Any] ?? [:]
        let instancias = InstanciasBarra.leer(rutas.instancias)
        let nombres = CatalogoBarra.nombres(specs)
        let medidas = medidasRepresentativas()
        let resumenAutopiloto = await autopiloto.resumen()
        // Se usa el último resultado conocido y la consulta a `motores-descubrir` va aparte, sin bloquear
        // la pasada.
        let candidatosS120 = await novedades.ultimoConocido()
        Task { await novedades.actualizarSiVence() }

        var puertos: Set<Int> = []
        for instancia in instancias {
            puertos.insert(instancia.puerto)
            puertos.insert(instancia.backend)
        }
        for spec in specs where spec.propio {
            if let puerto = spec.puerto { puertos.insert(puerto) }
        }
        let escuchando = Set(puertos.filter { red.escucha($0) })

        var salud: [String: SaludBarra] = [:]
        for instancia in instancias where escuchando.contains(instancia.puerto) {
            if let valor = await red.salud(instancia.puerto) { salud[instancia.nombre] = valor }
        }
        var activosPropios: [Int: Bool] = [:]
        for spec in specs where spec.propio {
            guard let puerto = spec.puerto, escuchando.contains(puerto) else { continue }
            activosPropios[puerto] = await red.salud(puerto) != nil
        }
        var necesarios: Set<Int> = []
        for (puerto, activo) in activosPropios where activo { necesarios.insert(puerto) }
        for instancia in instancias where escuchando.contains(instancia.backend) {
            if salud[instancia.nombre]?.modelo != nil { necesarios.insert(instancia.backend) }
        }
        let pids = procesos.pidsEnEscucha(necesarios)

        // Estado por modelo, reutilizado por la lista de servidores sin recalcular.
        var estadoPorModelo: [String: (activo: Bool, trabajando: Bool, ram: Double?)] = [:]
        var modelos: [ModeloBarra] = []
        var cuenta = CuentaMemoriaBarra(procesos: procesos)
        let cargas = ArchivosBarra.cargas(rutas, procesos: procesos)
        for spec in specs {
            let usuarios = instancias.compactMap { instancia -> String? in
                guard salud[instancia.nombre]?.modelo == spec.id else { return nil }
                return MotoresBarra.nombresHarness(instancia.nombre, home: rutas.home)
            }
            let motor = spec.motorActual
            var activo = false
            var trabajando = false
            var ram: Double?
            if spec.propio, let puerto = spec.puerto {
                activo = activosPropios[puerto] ?? false
                if activo {
                    ram = cuenta.modelo(spec, pids: [pids[puerto]])
                    let slots = await red.slots(puerto)
                    let enVuelo = salud.values.contains { $0.contesta(spec.id) }
                    trabajando = (slots?.ocupado ?? false) || enVuelo
                }
            } else {
                let suyas = instancias.filter { salud[$0.nombre]?.modelo == spec.id }
                trabajando = suyas.contains { salud[$0.nombre]?.contesta(spec.id) == true }
                activo = !usuarios.isEmpty
                ram = cuenta.modelo(spec, pids: suyas.map { pids[$0.backend] })
            }
            let opciones = MemoriaBarra.opcionesContexto(
                spec: spec, perfil: perfil, presion: presion, rendimiento: rendimiento,
                memoria: memoria, wiredMedido: wiredMedido
            )
            var tokS = motor.flatMap { medidas[spec.id]?[$0] }
            if tokS == nil { tokS = spec.tokSMedido }
            modelos.append(ModeloBarra(
                id: spec.id,
                nombre: nombres[spec.id] ?? spec.nombreVisible,
                identificadorCompleto: spec.nombreCompleto,
                motor: spec.motor,
                motorElegido: spec.motorElegido,
                servidorPropio: spec.propio,
                activo: activo,
                trabajando: trabajando,
                ramGib: ram,
                usuarios: usuarios,
                contexto: spec.contexto,
                contextoMax: spec.contextoMax,
                vision: spec.vision,
                opcionesContexto: opciones,
                razonamiento: spec.razonamientoDefecto ?? "auto",
                razonamientoForzar: spec.razonamientoForzar,
                nivelesRazonamiento: MotoresBarra.niveles(spec.plantillaRazonamiento),
                motores: spec.motores,
                tokS: tokS,
                contextoCargado: activo ? cargas[spec.id]?.contexto : nil,
                cargadoDesde: activo ? cargas[spec.id]?.desde : nil,
                reposo: !activo ? nil : MemoriaBarra.enReposo(
                    spec: spec, ocupaGib: ram, trabajando: trabajando, reservadoGib: cargas[spec.id]?.reservadoGib,
                    memoria: memoria, wiredMedido: wiredMedido)
            ))
            estadoPorModelo[spec.id] = (activo: activo, trabajando: trabajando, ram: ram)
        }

        // VISION §4.1: una fila por instancia de harness y una por servicio propio,
        // con su puerto, estado y modelo servido. Sale de los mismos datos que ya
        // leyó la pasada; no lanza ninguna consulta nueva.
        var servidores: [ServidorBarra] = []
        for instancia in instancias {
            let saludInstancia = salud[instancia.nombre]
            let modeloServido = saludInstancia?.modelo
            let motor = modeloServido.flatMap { id in specs.first { $0.id == id }?.motorActual }
            servidores.append(ServidorBarra(
                id: "instancia:\(instancia.nombre)",
                clave: instancia.nombre,
                nombre: MotoresBarra.nombresHarness(instancia.nombre, home: rutas.home),
                motor: motor,
                puerto: instancia.puerto,
                backendPuerto: instancia.backend,
                activo: saludInstancia != nil,
                modelo: modeloServido,
                enVuelo: saludInstancia?.enVuelo == true,
                huellaGib: pids[instancia.backend].flatMap { cuenta.porServidor[$0] },
                propio: false
            ))
        }
        for spec in specs where spec.propio {
            guard let puerto = spec.puerto else { continue }
            let estado = estadoPorModelo[spec.id]
            servidores.append(ServidorBarra(
                id: "propio:\(spec.id)",
                clave: spec.id,
                nombre: nombres[spec.id] ?? spec.nombreVisible,
                motor: spec.motorActual,
                puerto: puerto,
                backendPuerto: nil,
                activo: estado?.activo == true,
                modelo: spec.id,
                enVuelo: estado?.trabajando == true,
                huellaGib: estado?.ram,
                propio: true,
                puertoFijo: spec.puertoFijo
            ))
        }

        let vigilante = ArchivosBarra.vigilante(rutas, procesos: procesos)
        let sueltos = vigilante.sueltos.map { cuenta.suelto($0) }
        // Lo que ya cuenta Brida por otro lado no es otro programa: sus servicios y el modelo que aún se está cargando.
        let servicios = FichaServicioBarra.enMarcha(
            FichaServicioBarra.leer(rutas.registroMotores, home: rutas.home), procesos: procesos)
        cuenta.contar(servicios.compactMap(\.pid) + ArchivosBarra.pidsDeCargas(rutas, procesos: procesos))
        let externos = cuenta.externos()
        let disco = ArchivosBarra.disco(rutas)
        // Un archivo ausente o ilegible deja el bloque oculto; nunca rompe la pasada.
        let inventario = try? InventarioAlmacenamientos.leer(rutas.estado(InventarioAlmacenamientos.nombreArchivo))
        let descargas = ArchivosBarra.descargas(rutas).sorted { izquierda, derecha in
            if izquierda.enCurso != derecha.enCurso { return izquierda.enCurso }
            let f1 = izquierda.actualizado ?? izquierda.creado ?? .distantPast
            let f2 = derecha.actualizado ?? derecha.creado ?? .distantPast
            return f1 > f2
        }
        let imagenes = await ArchivosBarra.modelosImagen(rutas, red: red)

        // Los avisos de un volumen que no está montado no se muestran: un volumen que
        // ya no existe no tiene avisos vivos.
        let montados = ArchivosBarra.volumenesMontados(inventario: inventario,
                                                       nombreDisco: disco.nombre,
                                                       discoConectado: disco.conectado)

        var instantanea = InstantaneaBarra(
            capturado: Date(),
            modelos: modelos,
            sueltos: sueltos,
            wiredGib: procesos.wiredGib,
            ramTotalGib: Double(procesos.ramTotalGibEntera),
            descargas: descargas,
            avisos: ArchivosBarra.descartarVolumenMuerto(vigilante.avisos, montados: montados),
            historialAvisos: ArchivosBarra.descartarVolumenMuerto(vigilante.historial, montados: montados),
            detectados: ArchivosBarra.detectados(rutas, inventario: inventario),
            modelosImagen: imagenes,
            cuentas: ArchivosBarra.cuentas(rutas),
            discoLibreGib: disco.libre,
            discoTotalGib: disco.total,
            actualizandoMotores: ArchivosBarra.actualizandoMotores(rutas),
            vigilanteUltima: vigilante.ultima,
            generaciones: ArchivosBarra.generaciones(rutas),
            perfilRendimiento: PerfilRendimientoBarra.nombre(rutas.estado("perfil-rendimiento.json")),
            autopiloto: resumenAutopiloto,
            candidatosS120: candidatosS120,
            paraModelosGib: perfil.paraModelosGib(perfil: rendimiento),
            presionMemoria: procesos.presion,
            servidores: servidores, swapUsadaGib: procesos.swapUsadaGib, swapTotalGib: procesos.swapTotalGib
        )
        instantanea.externos = externos
        instantanea.motoresTocados = ArchivosBarra.motoresTocados(rutas)
        instantanea.servicios = servicios
        instantanea.memoriaUsadaGib = procesos.memoriaUsadaGib
        instantanea.pidsDeModelos = instantanea.servicios.compactMap(\.pid).reduce(into: cuenta.pidsContados) { $0.insert($1) }
        instantanea.almacenamientos = inventario
        instantanea.discoNombre = disco.nombre
        instantanea.discoConectado = disco.conectado
        instantanea.retencion = RetencionBarra.leer(rutas.retencion)
        return .viva(instantanea)
    }

    /// `medidas.representativas`: la última línea `benchmark` con estado `ok`
    /// de cada modelo y motor. Las pruebas de humo no cuentan.
    func medidasRepresentativas() -> [String: [String: Double]] {
        guard let texto = try? String(contentsOf: rutas.estado("medidas.jsonl"), encoding: .utf8) else {
            return [:]
        }
        var resultado: [String: [String: Double]] = [:]
        for linea in texto.split(whereSeparator: \.isNewline) {
            guard let datos = linea.data(using: .utf8),
                  let d = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
                  (JSONBarra.texto(d["estado"]) ?? "ok") == "ok",
                  JSONBarra.texto(d["tipo"]) == "benchmark",
                  let modelo = JSONBarra.texto(d["modelo"]),
                  let motor = JSONBarra.texto(d["motor"]),
                  let tokS = JSONBarra.doble(d["tok_s_mediana"]) else { continue }
            resultado[modelo, default: [:]][motor] = tokS
        }
        return resultado
    }
}
