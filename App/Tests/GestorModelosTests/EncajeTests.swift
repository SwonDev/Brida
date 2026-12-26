//
//  EncajeTests.swift — encaje de voz y embeddings
//
//  El plan de `planificar` publica `clasificacion.encaje` y `capacidad` publica
//  el techo de memoria. Estas pruebas fijan que la app los consume: motor, si
//  cabe, y el motivo con salida cuando el motor no es instalable. Los fixtures
//  son salidas reales del backend.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Encaje de voz y embeddings", .estadoDePruebaPropio)
struct EncajeTests {
    // MARK: - Contrato

    @Test("El contrato decodifica el encaje de voz: motor, subtipo e instalación")
    func contratoVoz() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        let encaje = try #require(plan.clasificacion?.encaje)
        #expect(encaje.motor == "mlx-audio")
        #expect(encaje.subtipo == "tts")
        #expect(encaje.instalado == true)
        #expect(encaje.instalable == true)
        #expect(encaje.motivo == nil)
        // El plan nombra el motor; el encaje confirma su instalación (el backend,
        // además, ya rellena `motor.instalado`).
        #expect(plan.motor.id == "mlx-audio")
        #expect(plan.motor.instalado == true)
        #expect(plan.compatibilidad.cabeAhora == nil)
        #expect(plan.compatibilidad.memoriaGib != nil)
    }

    @Test("El contrato decodifica el encaje de embeddings y su servicio no instalable")
    func contratoEmbeddings() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_embeddings_encaje")
        let encaje = try #require(plan.clasificacion?.encaje)
        #expect(encaje.motor == "egemma")
        #expect(encaje.subtipo == nil)
        #expect(encaje.instalado == true)
        #expect(encaje.instalable == false)
        #expect(plan.compatibilidad.cabeAhora == true)
    }

    @Test("Un plan sin motor conserva el motor y el motivo que explican el rechazo")
    func contratoNoDisponible() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_embeddings_no_disponible")
        #expect(plan.estado == .noDisponible)
        #expect(plan.motor.id == "egemma")
        #expect(plan.motor.instalado == true)
        #expect(plan.motor.instalable == false)
        #expect(plan.motor.motivo?.contains("EmbeddingGemma 2") == true)
        #expect(plan.clasificacion == nil)
    }

    // MARK: - Motor

    @Test("El encaje sustituye el `instalado` nulo del motor de embeddings")
    func encajeResuelveInstalado() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_embeddings_encaje")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_encaje").motores
        let encaje = try #require(plan.clasificacion?.encaje)
        #expect(plan.motor.instalado == nil)
        let estado = MotorPorModalidad.estado(
            motor: plan.motor, modalidadClave: "embeddings", catalogo: motores, encaje: encaje)
        guard case let .instalado(motor) = estado else {
            Issue.record("se esperaba motor instalado, llegó \(estado)")
            return
        }
        #expect(motor.id == "egemma")
        #expect(motor.version == "0.1.0")
        #expect(!estado.requiereInstalacion)
    }

    @Test("El plan de voz presenta el motor con su versión y su subtipo")
    func presentacionVoz() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_encaje").motores
        let encaje = try #require(plan.clasificacion?.encaje)
        let estado = MotorPorModalidad.estado(
            motor: plan.motor, modalidadClave: "audio_voz", catalogo: motores, encaje: encaje)
        #expect(estado.texto == "MLX-Audio · 0.6.8 · Texto a voz · instalado")
        #expect(estado.motivo == nil)
        #expect(!estado.requiereInstalacion)
    }

    @Test("Un motor que el gestor no puede instalar se explica y no ofrece instalarlo")
    func motorNoInstalable() throws {
        let declarado = EncajePlan(
            motor: "egemma", instalado: false, instalable: false,
            motivo: "es un servicio que ya existe fuera del gestor")
        let estado = MotorPorModalidad.estado(
            motor: try motorPlan("egemma", instalado: nil), modalidadClave: "embeddings",
            catalogo: [], encaje: declarado)
        guard case .noInstalable = estado else {
            Issue.record("se esperaba motor no instalable, llegó \(estado)")
            return
        }
        #expect(estado.motivo == "es un servicio que ya existe fuera del gestor")
        #expect(estado.motorParaInstalar == nil)
        #expect(!estado.requiereInstalacion)
        #expect(MotorPorModalidad.ayudaInstalacion(estado)?.contains("servicio") == true)
    }

    // MARK: - Memoria

    @Test("Voz: la memoria se calcula con los pesos del plan y el techo de `capacidad`")
    func memoriaVoz() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        let memoria = try Fixture.decodificar(RespuestaCapacidad.self, "capacidad_encaje").memoria
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "audio_voz", juicio: nil, encaje: plan.clasificacion?.encaje,
            compatibilidad: plan.compatibilidad, memoria: memoria)
        #expect(veredicto.rotulo == "Cabe en memoria")
        #expect(veredicto.texto == "Cabe en este Mac")
        #expect(veredicto.cabe == true)
        #expect(veredicto.origen == .modalidad)
        #expect(abs((veredicto.necesitaGib ?? 0) - 5.92) < 0.01)
        // Lo mismo que se enseña en Rendimiento: lo que hay para modelos y lo que queda ahora.
        #expect(abs((veredicto.techoGib ?? 0) - 92.8) < 0.01)
        #expect(abs((veredicto.disponibleGib ?? 0) - 20) < 0.01)
        #expect(veredicto.causa == nil)
    }

    @Test("Embeddings: el veredicto publicado por el backend manda sobre el cálculo")
    func memoriaEmbeddings() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_embeddings_encaje")
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "embeddings", juicio: nil, encaje: plan.clasificacion?.encaje,
            compatibilidad: plan.compatibilidad, memoria: nil)
        #expect(veredicto.cabe == true)
        #expect(veredicto.origen == .backend)
        #expect(veredicto.rotulo == "Cabe en memoria")
        #expect(veredicto.texto == "Cabe en este Mac")
    }

    @Test("Sin techo no se inventa un veredicto: queda sin calcular con su causa")
    func memoriaSinTecho() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "audio_voz", juicio: nil, encaje: plan.clasificacion?.encaje,
            compatibilidad: plan.compatibilidad, memoria: nil)
        #expect(veredicto.cabe == nil)
        #expect(veredicto.texto == "Sin calcular")
        #expect(veredicto.causa?.contains("Falta la memoria del Mac") == true)
    }

    @Test("Si no cabe, el motivo dice cuánto falta y qué hacer")
    func memoriaNoCabe() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        let memoria = try capacidad(paraModelos: 10, quedan: 4)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "audio_voz", juicio: nil, encaje: plan.clasificacion?.encaje,
            compatibilidad: plan.compatibilidad, memoria: memoria)
        #expect(veredicto.cabe == false)
        #expect(veredicto.texto == "No cabe en este Mac")
        let causa = try #require(veredicto.causa)
        #expect(causa.contains("5,9 GB"))
        #expect(causa.contains("4 GB"))
        #expect(causa.contains("Cierra otro modelo"))
    }

    @Test("Con otros modelos cargados cuenta lo que queda, no lo que cabría con todo apagado")
    func memoriaNoCabePorLimiteActual() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        let memoria = try capacidad(paraModelos: 92.8, quedan: 4.7)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "audio_voz", juicio: nil, encaje: plan.clasificacion?.encaje,
            compatibilidad: plan.compatibilidad, memoria: memoria)
        #expect(veredicto.cabe == false)
        #expect(veredicto.texto == "No cabe en este Mac")
        #expect(veredicto.texto != "Cabe en este Mac")
        #expect(abs((veredicto.techoGib ?? 0) - 92.8) < 0.01)
        #expect(abs((veredicto.disponibleGib ?? 0) - 4.7) < 0.01)
        let causa = try #require(veredicto.causa)
        #expect(causa.contains("4,7 GB"))
        #expect(causa.contains("bajo el límite"))
    }

    @Test("El `cabe_ahora` de `explorar` solo cuenta en las modalidades con KV de chat")
    func publicadoSoloConKV() throws {
        // En voz y embeddings, `cabe_ahora` mide la KV de chat: no se usa.
        let embeddings = MotorPorModalidad.memoria(modalidadClave: "embeddings", juicio: nil, publicado: true)
        #expect(embeddings.cabe == nil)
        #expect(embeddings.texto == "Sin calcular")
        let voz = MotorPorModalidad.memoria(modalidadClave: "audio_voz", juicio: nil, publicado: true)
        #expect(voz.cabe == nil)
        // En texto e imagen sí es su veredicto y conserva su rótulo.
        let chat = MotorPorModalidad.memoria(modalidadClave: "texto", juicio: nil, publicado: true)
        #expect(chat.cabe == true)
        #expect(chat.rotulo == "Cabe ahora")
    }

    @Test("La fila de memoria no afirma «cabe» sin el motor instalado")
    func memoriaNoAfirmaSinMotor() throws {
        let cabe = VeredictoMemoria(
            cabe: true, necesitaGib: 5.92, techoGib: 85.3, disponibleGib: 20,
            origen: .modalidad, rotulo: "Cabe en memoria", causa: nil)
        let porInstalar = MotorPorModalidad.estado(
            motor: try motorPlan("mlx-audio", instalado: false),
            modalidadClave: "audio_voz", catalogo: [])
        let instalado = MotorPorModalidad.estado(
            motor: try motorPlan("mlx-audio", instalado: true),
            modalidadClave: "audio_voz", catalogo: [])
        #expect(MotorPorModalidad.textoMemoria(porInstalar, cabe) == "Se evalúa al instalar el motor")
        #expect(MotorPorModalidad.textoMemoria(instalado, cabe) == "Cabe en este Mac")
        let noCabe = VeredictoMemoria(
            cabe: false, necesitaGib: 5.92, techoGib: 85.3, disponibleGib: 2,
            origen: .modalidad, rotulo: "Cabe en memoria", causa: "Necesita 5,9 GB.")
        #expect(MotorPorModalidad.textoMemoria(porInstalar, noCabe) == "No cabe en este Mac")
        let noInstalable = MotorPorModalidad.estado(
            motor: try motorPlan("egemma", instalado: false, instalable: false),
            modalidadClave: "embeddings", catalogo: [])
        #expect(MotorPorModalidad.textoMemoria(noInstalable, cabe) == "El motor no está instalado")
    }

    // MARK: - El juicio del gestor

    private func juicio(_ razon: String, cabe: Bool?, bytes: Int? = 4_294_967_296, memoria: Double? = 8) -> EncajeCatalogo {
        EncajeCatalogo(cabe: cabe, bytes: bytes, memoriaGib: memoria, topeGib: 44, razon: razon)
    }

    @Test("El juicio del gestor manda sobre cualquier cuenta de la app, también en voz")
    func juicioDelGestor() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        // Una cuenta de la app diría «No cabe»: 4 GiB libres para 5,9.
        let memoria = try capacidad(paraModelos: 10, quedan: 4)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "audio_voz", juicio: juicio("cabe", cabe: true), encaje: plan.clasificacion?.encaje,
            compatibilidad: plan.compatibilidad, memoria: memoria)
        #expect(veredicto.cabe == true)
        #expect(veredicto.necesitaGib == 8)
        #expect(veredicto.origen == .backend)

        let justo = MotorPorModalidad.memoria(
            modalidadClave: "imagen", juicio: juicio("justo", cabe: nil, memoria: 41.3), publicado: true)
        #expect(justo.cabe == nil)
        #expect(justo.texto == PresentacionEncaje.veredicto(juicio("justo", cabe: nil)))
        #expect(justo.causa?.contains("41,3") == true)
    }

    @Test("El plan trae el juicio del gestor y sin él se sigue leyendo")
    func planConJuicio() throws {
        var cuerpo = try Fixture.objeto("plan_voz_encaje")
        cuerpo["encaje"] = ["cabe": NSNull(), "bytes": 100, "memoria_gib": 41.3, "tope_gib": 44.0, "razon": "justo"] as [String: Any]
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(cuerpo))
        #expect(plan.encaje?.razon == "justo")
        #expect(plan.encaje?.memoriaGib == 41.3)
        #expect(try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje").encaje == nil)
    }

    // MARK: - Ficha y planificable

    @Test("La ficha resuelve el motor instalado y su memoria desde `motores`")
    func fichaResuelveMotor() throws {
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_encaje").motores
        let tts = try item("mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16",
                           modalidad: "audio_voz", cabe: nil, libreria: "mlx-audio")
        let estado = MotorPorModalidad.estado(item: tts, catalogo: motores)
        guard case let .instalado(motor) = estado else {
            Issue.record("se esperaba motor instalado, llegó \(estado)")
            return
        }
        #expect(motor.id == "mlx-audio")
        #expect(motor.memoriaPrevistaGib != nil)
        #expect(!estado.requiereInstalacion)

        let embeddings = try item("mlx-community/embeddinggemma-2-bf16",
                                  modalidad: "embeddings", cabe: true, libreria: "mlx")
        let egemma = MotorPorModalidad.estado(item: embeddings, catalogo: motores)
        #expect(egemma.motorDeclarado?.id == "egemma")
        #expect(egemma.motivo?.contains("servicio") == true)
        // `explorar` publica `cabe_ahora` con la KV de chat: en embeddings no
        // describe su memoria y no se presenta como «Cabe en memoria».
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "embeddings", juicio: nil, memoria: nil, publicado: true)
        #expect(veredicto.cabe == nil)
        #expect(veredicto.texto == "Sin calcular")
    }

    @Test("Voz y embeddings se pueden planificar aunque `explorar` no publique `cabe_ahora`")
    func puertaDelPlan() throws {
        #expect(MotorPorModalidad.permitePlanificar(
            try item("org/tts", modalidad: "audio_voz", cabe: nil)))
        #expect(MotorPorModalidad.permitePlanificar(
            try item("org/emb", modalidad: "embeddings", cabe: nil)))
        #expect(!MotorPorModalidad.permitePlanificar(
            try item("org/chat", modalidad: "texto", cabe: nil)))
        #expect(MotorPorModalidad.permitePlanificar(
            try item("org/chat", modalidad: "texto", cabe: true)))
    }

    @Test("Con el juicio del gestor, la ficha planifica lo mismo que baja la fila", arguments: [
        ("cabe", true), ("no_cabe", true), ("justo", true), ("complemento", true), ("sin_medida", true),
        ("sin_motor", false), ("no_descargable", false), ("piezas_sueltas", false), ("pesos_aparte", false), ("varios_modelos", false), ("cuenta", true), ("limite", true)
    ])
    func puertaConJuicio(razon: String, se: Bool) throws {
        let imagen = try item("org/imagen", modalidad: "imagen", cabe: nil).con(encaje: juicio(razon, cabe: nil))
        #expect(MotorPorModalidad.permitePlanificar(imagen) == se)
        let sinBytes = try item("org/voz", modalidad: "audio_voz", cabe: nil)
            .con(encaje: juicio(razon, cabe: nil, bytes: nil))
        #expect(MotorPorModalidad.permitePlanificar(sinBytes) == ["cuenta", "limite"].contains(razon))
    }

    // MARK: - Punta a punta

    @Test("De punta a punta: plan de voz + `motores` + `capacidad` dan motor, memoria y textos")
    func puntaAPunta() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_voz_encaje")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_encaje").motores
        let memoria = try Fixture.decodificar(RespuestaCapacidad.self, "capacidad_encaje").memoria
        let encaje = try #require(plan.clasificacion?.encaje)
        let estado = MotorPorModalidad.estado(
            motor: plan.motor, modalidadClave: "audio_voz", catalogo: motores, encaje: encaje)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: "audio_voz", juicio: nil, encaje: encaje,
            compatibilidad: plan.compatibilidad, memoria: memoria)
        #expect(estado.motorDeclarado?.id == "mlx-audio")
        #expect(estado.motorDeclarado?.subtipoPresentado == "Texto a voz")
        #expect(estado.motivo == nil)
        #expect(veredicto.cabe == true)
        #expect(veredicto.texto == "Cabe en este Mac")
        // El plan real y `motores` coinciden en que el motor está instalado.
        #expect(encaje.instalado == true)
        #expect(motores.first { $0.id == "mlx-audio" }?.instalable == true)
    }

    @Test("La respuesta `no_disponible` se conserva para explicarla; el atajo sigue lanzando")
    func planDetalladoConservaNoDisponible() async throws {
        let datos = try Fixture.datos("plan_embeddings_no_disponible")
        let ejecutor = EjecutorDoble { _ in
            .success(RespuestaRunner(orden: .planificar(entrada: "{}"), codigoSalida: 1, datos: datos))
        }
        let cliente = ClienteCatalogo(ejecutor: ejecutor)
        let entrada = EntradaPlanCatalogo.hf(repo: "BAAI/bge-m3", revision: nil, archivo: nil)

        let detallado = try await cliente.planificarDetallado(entrada)
        #expect(detallado.estado == .noDisponible)
        #expect(detallado.motor.id == "egemma")
        #expect(detallado.motor.motivo?.contains("EmbeddingGemma 2") == true)

        await #expect(throws: ErrorCatalogo.self) {
            _ = try await cliente.planificar(entrada)
        }
    }

    // MARK: - Almacén y superficies

    @Test("Voz y embeddings conservan el plan `no_disponible` con su motor")
    func almacenConservaNoDisponibleDelMotor() async throws {
        let datos = try Fixture.datos("plan_embeddings_no_disponible")
        let almacen = AlmacenExplorador(cliente: clientePlan(datos, codigo: 1))
        let ficha = try item("BAAI/bge-m3", modalidad: "embeddings", cabe: nil)
        await almacen.planificar(proveedor: .hf, item: ficha)
        #expect(almacen.plan.respuesta?.motor.id == "egemma")
        #expect(almacen.plan.respuesta?.estado == .noDisponible)
        guard case let .noDisponible(mensaje) = almacen.plan.fase else {
            Issue.record("se esperaba fase no disponible, llegó \(almacen.plan.fase)")
            return
        }
        #expect(mensaje.contains("EmbeddingGemma 2"))
        let respuesta = try #require(almacen.plan.respuesta)
        #expect(VistaPlanCatalogo.esRechazoDelMotor(respuesta, encaje: nil))
    }

    @Test("Chat: un `no_disponible` conserva el error, no el bloque de motor")
    func almacenChatNoDisponibleSinMotor() async throws {
        let datos = try planNoDisponible(modalidad: "texto")
        let almacen = AlmacenExplorador(cliente: clientePlan(datos, codigo: 1))
        let ficha = try item("org/chat", modalidad: "texto", cabe: true)
        await almacen.planificar(proveedor: .hf, item: ficha)
        #expect(almacen.plan.respuesta == nil)
        guard case .noDisponible = almacen.plan.fase else {
            Issue.record("se esperaba fase no disponible, llegó \(almacen.plan.fase)")
            return
        }
    }

    @Test("Imagen: un `no_disponible` conserva el error, no el bloque de motor")
    func almacenImagenNoDisponibleSinMotor() async throws {
        let datos = try planNoDisponible(modalidad: "imagen")
        let almacen = AlmacenExplorador(cliente: clientePlan(datos, codigo: 1))
        let ficha = try item("org/imagen", modalidad: "imagen", cabe: true)
        await almacen.planificar(proveedor: .hf, item: ficha)
        #expect(almacen.plan.respuesta == nil)
        guard case .noDisponible = almacen.plan.fase else {
            Issue.record("se esperaba fase no disponible, llegó \(almacen.plan.fase)")
            return
        }
    }

    // MARK: - Ayudas

    /// Cliente guionado: devuelve el plan dado para `planificar`, nada para otras órdenes.
    private func clientePlan(_ datos: Data, codigo: Int32) -> ClienteCatalogo {
        ClienteCatalogo(ejecutor: EjecutorDoble { orden in
            guard case .planificar = orden else { return nil }
            return .success(RespuestaRunner(orden: orden, codigoSalida: codigo, datos: datos))
        })
    }

    /// El plan real de embeddings con la modalidad de motor cambiada: reproduce
    /// el mismo `no_disponible` para chat o imagen sin inventar campos.
    private func planNoDisponible(modalidad: String) throws -> Data {
        var objeto = try Fixture.objeto("plan_embeddings_no_disponible")
        var motor = try #require(objeto["motor"] as? [String: Any])
        motor["modalidad"] = modalidad
        objeto["motor"] = motor
        return try Fixture.datos(objeto)
    }

    private func capacidad(paraModelos: Double, quedan: Double) throws -> MemoriaCapacidad {
        let json = """
        {"version_contrato":1,"capturado":"2026-11-30T16:16:00+0100",
         "memoria":{"total_gib":128,"wired_gib":65.3,"libre_gib":10,"usada_gib":80,"presion":"normal",
                    "techo_gib":104,"techo_actual_gib":70,"wired_reposo_gib":3.2,
                    "para_modelos_gib":\(paraModelos),"quedan_para_modelos_gib":\(quedan),
                    "reservas":{"sistema_gib":8,"sistema_base_gib":8,
                                "generacion":{"imagen":null,"video":null,"audio_voz":null,
                                              "musica":null,"3d":null}}},
         "modelos":[],"combinaciones":{},"notas":"prueba",
         "red":{"usa":false},"lee_llavero":false,"error":null}
        """
        let respuesta = try JSONDecoder().decode(RespuestaCapacidad.self, from: Data(json.utf8))
        return respuesta.memoria
    }

    /// Item de `explorar` mínimo con los campos declarados que mira el encaje.
    private func item(_ id: String, modalidad: String?, cabe: Bool?,
                      libreria: String? = nil) throws -> ItemCatalogo {
        var objeto: [String: Any] = [
            "id": id, "nombre": id, "revision": NSNull(), "tipo": NSNull(), "tarea": NSNull(),
            "formatos": [], "cuantizaciones": [], "library_name": libreria ?? NSNull(),
            "parametros_por_tipo": [], "gguf_architecture": NSNull(), "gguf_context_length": NSNull(),
            "gguf_total_file_size": NSNull(), "bytes_total": NSNull(),
            "cabe_ahora": cabe ?? NSNull(), "compatibilidad_motivo": NSNull(),
            "compatibilidad_fuente": NSNull(), "metadatos_completos": false,
            "tags": [], "base_models": [], "licencia_hf": NSNull(),
            "permisos_civitai": NSNull(), "gated": false, "availability": NSNull(),
            "nsfw": NSNull(), "descargas": NSNull(), "likes": NSNull(),
            "actualizado": NSNull(), "archivos": [], "model_card_markdown": NSNull(),
            "galeria": [], "versiones": [], "arbol": [], "derivados": [],
        ]
        objeto["modalidad"] = modalidad ?? NSNull()
        if let libreria { objeto["libreria"] = libreria }
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        return try JSONDecoder().decode(ItemCatalogo.self, from: datos)
    }
}

private func motorPlan(_ id: String?, instalado: Bool?, instalable: Bool? = nil) throws -> MotorPlan {
    let objeto: [String: Any] = [
        "id": id ?? NSNull(), "version": NSNull(),
        "instalado": instalado.map { $0 as Any } ?? NSNull(),
        "instalable": instalable.map { $0 as Any } ?? NSNull(),
        "motivo": NSNull(), "modalidad": NSNull(),
    ]
    return try JSONDecoder().decode(MotorPlan.self, from: JSONSerialization.data(withJSONObject: objeto))
}
