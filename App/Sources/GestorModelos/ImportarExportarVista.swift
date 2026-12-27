//
//  ImportarExportarVista.swift — copia de seguridad completa de Brida
//
//  Exporta un archivo único verificable (esquema v3, SHA-256 por sección y total) a una
//  carpeta elegida con NSOpenPanel. Incluye ajustes, manifiesto de modelos, favoritos,
//  conversaciones del Asistente (sin rutas ni bookmarks), colecciones de X, perfiles de
//  inferencia, recetas de modelos y referencia de cuentas a revincular. Jamás incluye ni
//  modifica pesos de modelos ni credenciales del Llavero.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Estado de la copia de seguridad y restauración de Brida.
@Observable
@MainActor
final class AlmacenImportacion {
    var planesPendientes: [EntradaPlanCatalogo] = []
    var mensaje = ""
    /// Aviso de atajos de la última restauración: vacío si se aplicaron.
    private var avisoAtajos = ""
    var esError = false
    var cuentasARevincular: [CuentaReferenciaRespaldo] = []
    var estadoLocal = EstadoLocalRespaldoBrida(
        conversaciones: [],
        carpetasConversaciones: [],
        coleccionesX: [],
        perfilesInferencia: [],
        recetasModelos: [],
        favoritos: .vacio,
        manifiesto: [],
        sinOrigen: [],
        cuentasReferencia: [],
        memoriaAsistente: [],
        personasAsistente: []
    )
    var cargandoEstado = false
    var operando = false
    /// Bytes y elementos de cada sección de este equipo, para la tabla de exportación.
    var tamanos: [SeccionRespaldoBrida: (bytes: Int, elementos: Int)] = [:]
    /// `true` mientras no haya medida, porque no se ha hecho o no se pudo: la tabla lo dice en vez de mostrar ceros.
    var medidaFallo = true
    /// Memoria y personas que exporta y restaura esta copia. Las pruebas inyectan un almacén temporal.
    let memoria: AlmacenMemoriaPersonas

    init(memoria: AlmacenMemoriaPersonas = .compartido) {
        self.memoria = memoria
    }

    func actualizarEstadoLocal(
        almacen: AlmacenApp,
        favoritos: AlmacenFavoritos,
        preferencias: PreferenciasApp? = nil,
        restauracion: RestauracionBrida? = nil,
        repositorio: RepositorioRespaldoBrida = RepositorioRespaldoBrida()
    ) async {
        cargandoEstado = true
        // Cada carga parte sin fallo de medida: el aviso pertenece a esta lectura.
        medidaFallo = false
        defer { cargandoEstado = false }

        if let preferencias {
            // Una sola lectura: el documento real alimenta el recuento, los tamaños y la tabla.
            let documento: DocumentoBrida
            do {
                documento = try await ConstructorCopiaBrida.documento(
                    almacen: almacen,
                    favoritos: favoritos,
                    preferencias: preferencias,
                    restauracion: restauracion ?? RestauracionBrida.compartida,
                    repositorio: repositorio
                )
            } catch {
                // Quien pidió la medida ya no está: no se ha medido, pero tampoco ha fallado nada.
                if AlmacenApp.esCancelacion(error) {
                    medidaFallo = tamanos.isEmpty
                    return
                }
                // Sin documento completo no se muestran cifras inventadas.
                medidaFallo = true
                RegistroCopiaBrida.falloDeMedida(error)
                return
            }
            estadoLocal = EstadoLocalRespaldoBrida(
                conversaciones: documento.conversaciones ?? [],
                carpetasConversaciones: documento.carpetasConversaciones ?? [],
                coleccionesX: documento.coleccionesX ?? [],
                perfilesInferencia: documento.perfilesInferencia ?? [],
                recetasModelos: documento.recetasModelos ?? [],
                favoritos: documento.favoritos ?? .vacio,
                manifiesto: documento.manifiesto,
                sinOrigen: documento.sinOrigen ?? [],
                cuentasReferencia: documento.cuentasReferencia ?? [],
                memoriaAsistente: documento.memoriaAsistente ?? [],
                personasAsistente: documento.personasAsistente ?? []
            )
            do {
                tamanos = try ExportadorBrida.datosPorSeccion(de: documento)
                    .mapValues { valor in (bytes: valor.datos.count, elementos: valor.elementos) }
                medidaFallo = false
            } catch {
                // Sin medida no se inventan ceros: la tabla muestra «sin medir».
                tamanos = [:]
                medidaFallo = true
                RegistroCopiaBrida.falloDeMedida(error)
            }
            return
        }

        let convs = repositorio.leerConversaciones()
        let carpetas = repositorio.leerCarpetas()
        let colsX = await repositorio.leerColeccionesX()
        let perfiles = repositorio.leerPerfiles()
        let modelos = almacen.inventario.valor?.map(\.resumen.modelo) ?? []
        let retencion = almacen.retencion.valor?.modelos ?? [:]
        let recetas = repositorio.recetasCombinadas(modelos: modelos, retencion: retencion)
        // Por esta vía no se construye el documento ni se miden secciones: la
        // tabla y el resumen dicen «sin medir» en vez de presentar ceros falsos.
        tamanos = [:]
        medidaFallo = true
        estadoLocal = EstadoLocalRespaldoBrida(
            conversaciones: convs,
            carpetasConversaciones: carpetas,
            coleccionesX: colsX,
            perfilesInferencia: perfiles,
            recetasModelos: recetas,
            favoritos: favoritos.estado,
            manifiesto: estadoLocal.manifiesto,
            sinOrigen: estadoLocal.sinOrigen,
            cuentasReferencia: Self.cuentasReferencia(desde: almacen.cuentas.valor),
            memoriaAsistente: memoria.hechos,
            personasAsistente: memoria.personas
        )
    }

    static func cuentasReferencia(desde cuentas: RespuestaCuentas?) -> [CuentaReferenciaRespaldo] {
        var lista: [CuentaReferenciaRespaldo] = []
        if let hf = cuentas?.hf {
            lista.append(CuentaReferenciaRespaldo(
                proveedor: "hf", etiqueta: "Hugging Face", vinculada: hf.vinculada, usuario: hf.usuario
            ))
        }
        if let civitai = cuentas?.civitai {
            lista.append(CuentaReferenciaRespaldo(
                proveedor: "civitai", etiqueta: "Civitai", vinculada: civitai.vinculada, usuario: civitai.usuario
            ))
        }
        return lista
    }

    /// Compatibilidad con las copias parciales y restauración completa con verificación previa, copia
    /// automática y rollback.
    func confirmar(
        _ documento: DocumentoBrida,
        modo: ModoRestauracionBrida,
        preferencias: PreferenciasApp,
        restauracion: RestauracionBrida,
        favoritos: AlmacenFavoritos,
        almacen: AlmacenApp? = nil,
        seleccion: Set<SeccionRespaldoBrida> = Set(SeccionRespaldoBrida.allCases),
        repositorio: RepositorioRespaldoBrida = RepositorioRespaldoBrida()
    ) async throws {
        // 0. Verificar integridad, contenedor y versión antes de tocar disco o estado.
        if case .failure(let error) = ExportadorBrida.verificarIntegridad(documento) {
            esError = true
            mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.001", [String(describing: (error.motivo))])
            throw error
        }
        if case .failure(let error) = ExportadorBrida.verificarPaquete(documento) {
            esError = true
            mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.001", [String(describing: (error.motivo))])
            throw error
        }
        if let perfiles = documento.perfilesInferencia {
            if perfiles.count > DocumentoBrida.maximoElementos || !perfiles.allSatisfy(\.esValido) {
                esError = true
                mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.099", [String(describing: (ErrorImportacionBrida.esquemaInvalido.motivo))])
                throw ErrorImportacionBrida.esquemaInvalido
            }
            var vistos = Set<String>()
            for perfil in perfiles {
                guard vistos.insert(perfil.modeloId).inserted else {
                    let error = ErrorImportacionBrida.duplicadosEnSeccion(TextosZona02b.texto("zona02b.importarexportarvistaswift.002"))
                    esError = true
                    mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.001", [String(describing: (error.motivo))])
                    throw error
                }
            }
        }
        if let recetas = documento.recetasModelos {
            if recetas.count > DocumentoBrida.maximoElementos || !recetas.allSatisfy(\.esValida) {
                esError = true
                mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.099", [String(describing: (ErrorImportacionBrida.esquemaInvalido.motivo))])
                throw ErrorImportacionBrida.esquemaInvalido
            }
            var vistos = Set<String>()
            for receta in recetas {
                guard vistos.insert(receta.id).inserted else {
                    let error = ErrorImportacionBrida.duplicadosEnSeccion(TextosZona02b.texto("zona02b.importarexportarvistaswift.003"))
                    esError = true
                    mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.001", [String(describing: (error.motivo))])
                    throw error
                }
            }
        }

        // 1. Lo que no se entienda de lo que se va a restaurar se guarda aparte antes de la instantánea: con ella vacía, la
        // vuelta atrás borraría lo que sí está bien.
        var avisoApartados = ""
        if documento.version >= DocumentoBrida.versionCompletaAnterior, !favoritos.soloMemoriaParaCaptura {
            do {
                let copias = try await repositorio.apartarIlegibles(
                    seleccion.intersection(documento.seccionesEnDisco), deOtraVersion: true)
                if !copias.isEmpty { avisoApartados = " " + ArchivoApartado.aviso(copias) }
            } catch {
                esError = true
                mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.004", [ErrorLegible.causa(error)])
                throw error
            }
        }

        // Instantánea completa previa y copia automática en disco (salvo en modo captura en memoria).
        let convsOriginalesPrevias = favoritos.soloMemoriaParaCaptura ? [] : repositorio.leerConversacionesOriginales()
        let carpetasOriginalesPrevias = favoritos.soloMemoriaParaCaptura
            ? []
            : (try? DirectorioConversacionesVLM(directorio: repositorio.directorioConversaciones).cargarCarpetas()) ?? []
        let convsPrevias = convsOriginalesPrevias.map(RepositorioRespaldoBrida.paraCopia)
        let imagenesPrevias = await repositorio.imagenesPegadas(de: convsOriginalesPrevias)
        let colsXPrevias = favoritos.soloMemoriaParaCaptura ? [] : await repositorio.leerColeccionesX()
        let categoriasXPrevias = favoritos.soloMemoriaParaCaptura ? nil : await repositorio.leerCategoriasX()
        let perfilesPrevios = favoritos.soloMemoriaParaCaptura ? [] : repositorio.leerPerfiles()
        // Los del servicio solo se tocan si antes han entrado en la copia previa.
        var perfilesDelServicio: [PerfilInferenciaRespaldo]?
        if let almacen, !favoritos.soloMemoriaParaCaptura, documento.perfilesInferencia != nil, seleccion.contains(.perfilesInferencia) {
            do { perfilesDelServicio = try await almacen.perfilesParaCopia(repositorio).perfiles } catch { perfilesDelServicio = nil }
        }
        let recetasPrevias = favoritos.soloMemoriaParaCaptura ? [] : repositorio.leerRecetasGuardadas()
        let previo = try Self.construirDocumentoActual(
            almacenMemoria: memoria,
            preferencias: preferencias,
            restauracion: restauracion,
            favoritos: favoritos,
            almacen: almacen,
            manifiesto: estadoLocal.manifiesto,
            sinOrigen: estadoLocal.sinOrigen,
            conversaciones: convsPrevias,
            carpetasConversaciones: repositorio.leerCarpetas(),
            imagenesConversaciones: imagenesPrevias.imagenes,
            coleccionesX: colsXPrevias,
            categoriasX: categoriasXPrevias,
            perfiles: perfilesDelServicio ?? perfilesPrevios,
            recetas: recetasPrevias
        )
        if !favoritos.soloMemoriaParaCaptura {
            _ = try repositorio.guardarCopiaAutomaticaPrevia(previo, conversacionesOriginales: convsOriginalesPrevias)
        }

        // Antes de guardar nada. Los chats llevan su propia marca.
        try ProcedenciaTextos.vigente?.anotar(llegado: TextosDeUnaCopia(documento), sobre: TextosDeUnaCopia(previo))

        var favoritosModificados = false
        var convsModificadas = false
        var colsXModificadas = false
        var perfilesModificados = false
        var recetasModificadas = false
        var descartadosX = 0
        let indexabaChats = preferencias.indexarChatsSpotlight
        let llevaPerfiles = documento.version >= DocumentoBrida.versionConPerfiles

        do {
            // Antes que los chats: si aquel Mac no los publicaba en Spotlight, este tampoco los publica al restaurarlos. Al
            // fusionar nunca se vuelve a encender lo que aquí se apagó.
            if seleccion.contains(.ajustes), let indexar = documento.ajustesExtendidos?.indexarChatsSpotlight,
               !indexar || modo == .sustituir {
                preferencias.indexarChatsSpotlight = indexar
            }

            // 2. Favoritos (con respaldo atómico propio).
            if seleccion.contains(.favoritos), let favoritosImportados = documento.favoritos {
                favoritos.ponerseAlDia()
                let importados = EstadoFavoritos.decodificar(favoritosImportados.codificada())
                let estadoFinal = modo == .fusionar
                    ? favoritos.estado.fusionando(importados)
                    : importados
                try favoritos.importarConRespaldo(estadoFinal)
                favoritosModificados = true
            }

            // 3. Secciones de la copia completa en disco (solo v2 verificado y salvo modo
            //    captura en memoria).
            if documento.version >= DocumentoBrida.versionCompletaAnterior, !favoritos.soloMemoriaParaCaptura {
                if seleccion.contains(.conversaciones), let conversaciones = documento.conversaciones {
                    try repositorio.restaurarConversaciones(
                        conversaciones,
                        modo: modo,
                        carpetasImportadas: documento.carpetasConversaciones,
                        personas: modo == .fusionar || !seleccion.contains(.personasAsistente) ? personasDeAqui(documento) : [:],
                        imagenes: documento.imagenesConversaciones ?? []
                    )
                    convsModificadas = true
                }
                if seleccion.contains(.coleccionesX), let coleccionesX = documento.coleccionesX {
                    descartadosX = try await repositorio.restaurarColeccionesX(coleccionesX, modo: modo)
                    colsXModificadas = true
                    if let categoriasX = documento.categoriasX { try await repositorio.restaurarCategoriasX(categoriasX, modo: modo) }
                }
                if seleccion.contains(.recetasModelos), let recetas = documento.recetasModelos {
                    try repositorio.restaurarRecetas(recetas, modo: modo)
                    recetasModificadas = true
                }
                if seleccion.contains(.perfilesInferencia), let perfiles = documento.perfilesInferencia {
                    // Una copia anterior a la v4 iba sin ellos: los que esperan aquí a su modelo siguen esperando.
                    try repositorio.restaurarPerfiles(
                        llevaPerfiles ? perfiles : ExportadorBrida.fusionarPerfiles(locales: perfiles, importados: perfilesPrevios), modo: modo)
                    perfilesModificados = true
                }
                if seleccion.contains(.memoriaAsistente) || seleccion.contains(.personasAsistente) {
                    try memoria.restaurar(
                        memoria: seleccion.contains(.memoriaAsistente)
                            ? try Self.conClaves(documento.memoriaAsistente, de: memoria.hechos) : nil,
                        personas: seleccion.contains(.personasAsistente)
                            ? try Self.conClaves(documento.personasAsistente, de: memoria.personas) : nil,
                        fusionar: modo == .fusionar
                    )
                }
            }

            // 4. Preferencias y ajustes extendidos (nunca credenciales ni pesos).
            avisoAtajos = ""
            if seleccion.contains(.ajustes) {
                aplicarPreferencias(documento.preferencias, preferencias: preferencias, restauracion: restauracion)
            }
            if seleccion.contains(.ajustes),
               documento.version >= DocumentoBrida.versionCompletaAnterior,
               let extendidos = documento.ajustesExtendidos {
                avisoAtajos = aplicarAjustesExtendidos(extendidos, preferencias: preferencias)
                if let almacen, !favoritos.soloMemoriaParaCaptura,
                   almacen.prometheus.valor?.archivo != extendidos.prometheusArchivo {
                    await almacen.activarPrometheusArchivo(extendidos.prometheusArchivo)
                }
            }
        } catch {
            // Rollback completo desde la copia previa si alguna sección falló.
            preferencias.indexarChatsSpotlight = indexabaChats
            if perfilesModificados {
                try? repositorio.restaurarPerfiles(perfilesPrevios, modo: .sustituir)
            }
            if recetasModificadas {
                try? repositorio.restaurarRecetas(recetasPrevias, modo: .sustituir)
            }
            if colsXModificadas {
                _ = try? await repositorio.restaurarColeccionesX(colsXPrevias, modo: .sustituir)
                do { try await repositorio.reponerCategoriasX(categoriasXPrevias) } catch { /* El fallo que se cuenta es el de la importación. */ }
            }
            if convsModificadas {
                try? repositorio.restaurarConversacionesOriginales(
                    convsOriginalesPrevias,
                    carpetasOriginales: carpetasOriginalesPrevias
                )
            }
            if favoritosModificados, let favsPrevios = previo.favoritos {
                try? favoritos.importarConRespaldo(favsPrevios)
            }
            esError = true
            mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.004", [String(describing: (ErrorLegible.causa(error)))]) + avisoApartados
            throw error
        }

        // Lo ya publicado en Spotlight se pone de acuerdo con la preferencia restaurada, como al tocar su interruptor.
        if preferencias.indexarChatsSpotlight != indexabaChats {
            IndexadorSpotlightBrida.compartido.aplicarPreferenciaChats(preferencias.indexarChatsSpotlight)
        }

        // El Asistente que estuviera abierto tiene los chats de antes: sin releerlos, los escribiría encima de los restaurados.
        if convsModificadas { NotificationCenter.default.post(name: .historialConversacionesVLM, object: nil) }

        // Los perfiles, al final: los guarda el servicio y un fallo suyo no deshace lo demás.
        var avisoPerfiles = ""
        if let almacen, perfilesModificados {
            if perfilesDelServicio != nil {
                do {
                    avisoPerfiles = try await almacen.aplicarPerfilesRestaurados(
                        modo: modo, estanTodos: llevaPerfiles, repositorio: repositorio)
                } catch {
                    avisoPerfiles = " " + TextosZona02b.texto("zona02b.copias.perfiles-sin-servicio", [ErrorLegible.causaEnFrase(error)])
                }
            } else {
                avisoPerfiles = " " + TextosZona02b.texto("zona02b.copias.perfiles-pendientes")
            }
        }

        // 5. Manifiesto: solo prepara planes de `planificar`; nunca descarga ni
        //    modifica pesos.
        planesPendientes = seleccion.contains(.manifiesto)
            ? ExportadorBrida.planesB2(desde: documento.manifiesto) : []
        cuentasARevincular = seleccion.contains(.cuentasReferencia)
            ? (documento.cuentasReferencia ?? []).filter(\.vinculada) : []
        esError = false
        let avisoDescartados = descartadosX > 0 ? TextosZona02b.texto("zona02b.importarexportarvistaswift.005", [String(describing: (descartadosX))]) : ""
        let aplicadas = SeccionRespaldoBrida.allCases.filter(seleccion.contains).count
        mensaje = favoritos.soloMemoriaParaCaptura
            ? TextosZona02b.texto("zona02b.importarexportarvistaswift.006")
            : TextosZona02b.texto("zona02b.importarexportarvistaswift.007", [String(describing: (modo.titulo.lowercased())), String(describing: (aplicadas)), String(describing: (SeccionRespaldoBrida.allCases.count)), String(describing: (avisoDescartados)), String(describing: (avisoAtajos))]) + avisoPerfiles + avisoApartados
    }

    /// La persona de aquí que se llama igual que una de la copia. Al fusionar se queda la de aquí, y los chats de la copia
    /// tienen que apuntar a ella.
    private func personasDeAqui(_ documento: DocumentoBrida) -> [UUID: UUID] {
        let aqui = memoria.personas
        var mapa: [UUID: UUID] = [:]
        for persona in documento.personasAsistente ?? [] where !aqui.contains(where: { $0.id == persona.id }) {
            mapa[persona.id] = aqui.first { $0.nombre.lowercased() == persona.nombre.lowercased() }?.id
        }
        return mapa
    }

    /// Lo de la copia, salvo lo que aquí está igual y con las claves que la copia tapó.
    private static func conClaves<Valor: Codable & Equatable & Identifiable>(_ copia: [Valor]?, de locales: [Valor]) throws -> [Valor]? {
        try copia?.map { valor in
            guard let local = locales.first(where: { $0.id == valor.id }), try ClavesEnRespaldo.esLoMismo(valor, que: local) else { return valor }
            return local
        }
    }

    /// Lo que la persona tiene que saber de una copia recién hecha: qué no ha podido entrar y qué va tapado.
    static func avisosDeCopia(_ paquete: DocumentoBrida, elegidas: Set<SeccionRespaldoBrida>) -> String {
        var avisos: [String] = []
        if !elegidas.isDisjoint(with: [.memoriaAsistente, .personasAsistente]),
           paquete.memoriaAsistente == nil, paquete.personasAsistente == nil {
            avisos.append(TextosZona02b.texto("zona02b.copias.sin-memoria"))
        }
        if let ilegibles = paquete.paquete?.perfilesIlegibles {
            avisos.append(TextosZona02b.texto(ilegibles == 1 ? "zona02b.copias.perfil-ilegible" : "zona02b.copias.perfiles-ilegibles",
                                              [FormatoNumeros.entero(ilegibles)]))
        }
        if let fuera = paquete.paquete?.imagenesFuera {
            avisos.append(TextosZona02b.texto(fuera == 1 ? "zona02b.copias.imagen-fuera" : "zona02b.copias.imagenes-fuera",
                                              [FormatoNumeros.entero(fuera)]))
        }
        if let tapadas = paquete.paquete?.clavesTapadas, tapadas > 0 {
            avisos.append(TextosZona02b.texto(tapadas == 1 ? "zona02b.copias.clave-tapada" : "zona02b.copias.claves-tapadas",
                                              [FormatoNumeros.entero(tapadas)]))
        }
        return avisos.map { " " + $0 }.joined()
    }

    /// Aplica los ajustes extendidos y devuelve el aviso de atajos (vacío si se aplicaron).
    private func aplicarAjustesExtendidos(
        _ extendidos: AjustesExtendidosExportados,
        preferencias: PreferenciasApp
    ) -> String {
        preferencias.miraNavegacion = extendidos.miraNavegacion
        if let movimiento = extendidos.movimiento.flatMap(AjusteMovimiento.init(rawValue:)) { preferencias.movimiento = movimiento }
        preferencias.avisosActivados = extendidos.avisosActivados
        if let apagados = extendidos.avisosApagados {
            preferencias.avisosPorTipo = Dictionary(uniqueKeysWithValues: TipoAvisoBrida.allCases.map {
                ($0.rawValue, !apagados.contains($0.rawValue))
            })
        }
        preferencias.sonidosInterfaz = extendidos.sonidosInterfaz
        preferencias.guardarSiempreGeneraciones = extendidos.guardarSiempreGeneraciones
        if let conHerramientas = extendidos.chatConHerramientas { preferencias.chatConHerramientas = conHerramientas }
        PreferenciasCivitai.compartidas.contenidoAdultos = extendidos.contenidoAdultos
        PreferenciasContenido.compartidas.difuminar = extendidos.difuminarAdultos
        // Sin el campo (copia anterior) los atajos actuales no se tocan. Con él, se
        // aplican siempre: un mapa vacío vuelve a los valores de fábrica. Si no se
        // pueden aplicar, el aviso lo dice con su causa y los atajos no cambian.
        guard let asignaciones = extendidos.atajosPersonalizados else { return "" }
        do {
            try preferencias.atajos.restaurar(asignaciones)
            return ""
        } catch let error as ErrorCopiaAtajos {
            return TextosZona02b.texto("zona02b.importarexportarvistaswift.008", [String(describing: (error.motivo))])
        } catch {
            return TextosZona02b.texto("zona02b.importarexportarvistaswift.009", [String(describing: (ErrorLegible.causa(error)))])
        }
    }

    static func construirDocumentoActual(
        almacenMemoria: AlmacenMemoriaPersonas = .compartido,
        preferencias: PreferenciasApp,
        restauracion: RestauracionBrida,
        favoritos: AlmacenFavoritos,
        almacen: AlmacenApp?,
        manifiesto: [ModeloManifiesto],
        sinOrigen: [ModeloSinOrigenManifiesto],
        conversaciones: [ConversacionRespaldoBrida],
        carpetasConversaciones: [CarpetaConversacionesRespaldoBrida],
        imagenesConversaciones: [ImagenPegadaRespaldo] = [],
        coleccionesX: [ElementoX],
        categoriasX: [CategoriaX]? = nil,
        perfiles: [PerfilInferenciaRespaldo],
        recetas: [RecetaModeloRespaldo]
    ) throws -> DocumentoBrida {
        // Memoria y personas viajan solo si la biblioteca está montada; si no, la copia no las lleva y se dice.
        let memoria = try almacenMemoria.instantaneaParaCopia()
        let formato = ISO8601DateFormatter()
        let prefs = PreferenciasExportadas(
            tema: preferencias.aspecto.base.rawValue,
            icono: preferencias.iconoDock.rawValue,
            tamanoTexto: preferencias.tamanoTexto.rawValue,
            fondo: preferencias.fondo.rawValue,
            estiloFondo: preferencias.aspecto.ficha.dibujo.rawValue,
            aspecto: preferencias.aspecto,
            estilosGuardados: preferencias.estilosGuardados,
            iconoConEstilo: preferencias.iconoConEstilo,
            iconoColeccion: preferencias.iconoColeccion,
            atajos: preferencias.atajos.documentacion,
            filtrosHF: FiltrosGuardados(filtros: restauracion.filtros(para: .hf)),
            filtrosCivitai: FiltrosGuardados(filtros: restauracion.filtros(para: .civitai))
        )
        let extendidos = AjustesExtendidosExportados(
            miraNavegacion: preferencias.miraNavegacion,
            avisosActivados: preferencias.avisosActivados,
            sonidosInterfaz: preferencias.sonidosInterfaz,
            guardarSiempreGeneraciones: preferencias.guardarSiempreGeneraciones,
            contenidoAdultos: PreferenciasCivitai.compartidas.contenidoAdultos,
            difuminarAdultos: PreferenciasContenido.compartidas.difuminar,
            prometheusArchivo: almacen?.prometheus.valor?.archivo ?? false,
            atajosPersonalizados: preferencias.atajos.asignaciones,
            avisosApagados: preferencias.avisosPorTipo.filter { !$0.value }.keys.sorted(),
            indexarChatsSpotlight: preferencias.indexarChatsSpotlight,
            chatConHerramientas: preferencias.chatConHerramientas,
            movimiento: preferencias.movimiento.rawValue
        )
        return try ExportadorBrida.construirDocumentoCompleto(
            generado: formato.string(from: Date()),
            preferencias: prefs,
            ajustesExtendidos: extendidos,
            manifiesto: manifiesto,
            sinOrigen: sinOrigen.isEmpty ? nil : sinOrigen,
            favoritos: favoritos.estado,
            conversaciones: conversaciones,
            carpetasConversaciones: carpetasConversaciones,
            imagenesConversaciones: imagenesConversaciones,
            coleccionesX: coleccionesX,
            categoriasX: categoriasX,
            perfilesInferencia: perfiles,
            recetasModelos: recetas,
            cuentasReferencia: Self.cuentasReferencia(desde: almacen?.cuentas.valor),
            memoriaAsistente: memoria?.hechos,
            personasAsistente: memoria?.personas
        )
    }

    private func aplicarPreferencias(
        _ exportadas: PreferenciasExportadas,
        preferencias: PreferenciasApp,
        restauracion: RestauracionBrida
    ) {
        if let aspecto = exportadas.aspecto {
            preferencias.aspecto = aspecto
        } else if let base = BaseEstilo(rawValue: exportadas.tema) {
            let dibujo = DibujoFondo(rawValue: exportadas.estiloFondo)
            preferencias.aspecto = AspectoBrida(base: base, piezas: .init(dibujo: dibujo == .ondas ? nil : dibujo))
        }
        if let guardados = exportadas.estilosGuardados { preferencias.estilosGuardados = guardados }
        // Una copia de antes de los estilos traía el icono elegido a mano: se respeta.
        preferencias.restaurarIcono(icono: exportadas.icono, conEstilo: exportadas.iconoConEstilo,
                                    coleccion: exportadas.iconoColeccion)
        if let tamano = Estilo.TamanoTexto(rawValue: exportadas.tamanoTexto) { preferencias.tamanoTexto = tamano }
        if let fondo = ModoFondo(rawValue: exportadas.fondo) { preferencias.fondo = fondo }
        if let hf = exportadas.filtrosHF { restauracion.guardar(filtros: hf.aplicados, para: .hf) }
        if let civitai = exportadas.filtrosCivitai { restauracion.guardar(filtros: civitai.aplicados, para: .civitai) }
    }
}

enum ModoImportacionFavoritos: String, CaseIterable {
    case reemplazar
    case fusionar
}

extension AlmacenImportacion {
    /// Sobrecarga síncrona compatible con las copias parciales (solo preferencias, favoritos y
    /// manifiesto).
    func confirmar(
        _ documento: DocumentoBrida,
        modoFavoritos: ModoImportacionFavoritos,
        preferencias: PreferenciasApp,
        restauracion: RestauracionBrida,
        favoritos: AlmacenFavoritos
    ) throws {
        if case .failure(let error) = ExportadorBrida.verificarIntegridad(documento) {
            esError = true
            mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.001", [String(describing: (error.motivo))])
            throw error
        }
        if let favoritosImportados = documento.favoritos {
            favoritos.ponerseAlDia()
            let importados = EstadoFavoritos.decodificar(favoritosImportados.codificada())
            let estadoFinal = modoFavoritos == .fusionar
                ? favoritos.estado.fusionando(importados)
                : importados
            try favoritos.importarConRespaldo(estadoFinal)
        }
        aplicarPreferencias(documento.preferencias, preferencias: preferencias, restauracion: restauracion)
        planesPendientes = ExportadorBrida.planesB2(desde: documento.manifiesto)
        cuentasARevincular = (documento.cuentasReferencia ?? []).filter(\.vinculada)
        esError = false
        mensaje = favoritos.soloMemoriaParaCaptura
            ? TextosZona02b.texto("zona02b.importarexportarvistaswift.006")
            : TextosZona02b.texto("zona02b.importarexportarvistaswift.010")
    }
}

// MARK: - Columnas (TablaBrida)

nonisolated private enum ColumnaRespaldoResumen: Hashable, Sendable {
    case incluir, seccion, elementos, bytes, estado
}

nonisolated private enum ColumnaVistaPreviaRespaldo: Hashable, Sendable {
    case incluir, seccion, enCopia, bytes, delta, accion
}

nonisolated private enum FiltroContenidoRespaldo: String, CaseIterable, Sendable {
    case todas
    case conDatos
    case vacias

    var titulo: String {
        switch self {
        case .todas: return TextosZona02b.texto("zona02b.importarexportarvistaswift.011")
        case .conDatos: return TextosZona02b.texto("zona02b.importarexportarvistaswift.012")
        case .vacias: return TextosZona02b.texto("zona02b.importarexportarvistaswift.013")
        }
    }
}

private struct FilaInventarioRespaldo: Identifiable, Sendable {
    let seccion: SeccionRespaldoBrida
    let elementos: Int
    let bytes: Int
    let estado: String
    var id: SeccionRespaldoBrida { seccion }
}

/// Casilla de una fila: solo el icono, con foco visible y nombre accesible.
/// Compartida por la tabla de exportación, la vista previa y el asistente.
struct CasillaSeccionBrida: View {
    let activa: Bool
    let etiqueta: String
    var habilitada = true
    let accion: () -> Void

    @FocusState private var enfocado: Bool
    @State private var encima = false

    var body: some View {
        Button(action: accion) {
            IconoPixel(activa ? .casillaMarcada : .casillaVacia)
                .foregroundStyle(!habilitada
                    ? Estilo.textoDesactivado
                    : (activa ? Estilo.acento : Estilo.textoSecundario))
                .padding(4)
                .background(encima && habilitada ? Estilo.rellenoHover : Color.clear, in: Estilo.forma(.control))
                .anilloFocoBrida(enfocado)
                .contentShape(Rectangle())
        }
        .buttonStyle(EtiquetaSinAtenuarBrida())
        .disabled(!habilitada)
        .focused($enfocado)
        .onHover { encima = $0 }
        .accessibilityLabel(etiqueta)
        .accessibilityValue(TextosZona02b.texto(activa ? "zona02b.importarexportarvistaswift.060" : "zona02b.importarexportarvistaswift.059"))
        .accessibilityAddTraits(.isToggle)
    }
}

// MARK: - Vista principal en Ajustes

#if !BRIDA_SIN_CAPTURAS
/// Argumentos de captura. Solo se leen cuando la app arranca con `--seccion`;
/// en uso normal no hay ninguno y no se abre ninguna hoja.
private enum CapturaCopiaBrida {
    private static func valor(_ clave: String) -> String? {
        let prefijo = "--\(clave)="
        return CommandLine.arguments.first { $0.hasPrefix(prefijo) }?
            .dropFirst(prefijo.count).description
    }

    static var escenario: String? {
        guard valor("seccion") != nil,
              valor("seccion")?.lowercased() == "ajustes",
              let escenario = valor("copia")?.lowercased(),
              ["restauracion", "migracion", "migracion-secciones"].contains(escenario) else { return nil }
        return escenario
    }

    static var paquete: URL? {
        guard valor("seccion") != nil,
              let texto = valor("copia-paquete"),
              texto.hasPrefix("/"),
              !texto.split(separator: "/").contains("..") else { return nil }
        return URL(fileURLWithPath: texto, isDirectory: false)
    }

    static var seccionSinMarcar: SeccionRespaldoBrida? {
        guard escenario == "restauracion",
              let cruda = valor("copia-sin")?.lowercased() else { return nil }
        return SeccionRespaldoBrida(rawValue: cruda)
    }
}
#endif

/// La copia que se va a restaurar y lo que la persona elige en su vista previa. Es observable
/// porque se cambia dentro de la hoja, que solo se repinta con lo que lee en su propio `body`.
@Observable
@MainActor
final class RestauracionPendiente {
    /// La hoja de la vista previa está abierta.
    var vistaPrevia = false
    var documento: DocumentoBrida?
    var nombre = ""
    var modo: ModoRestauracionBrida = .fusionar
    var seleccion = Set<SeccionRespaldoBrida>()
}

struct AjustesImportarExportarVista: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(AlmacenFavoritos.self) private var favoritos

    @State private var importacion: AlmacenImportacion
    @State private var acciones = AccionesEnVuelo()
    @State private var restauracion: RestauracionPendiente
    @State private var mostrarMigracion = false
    @State private var seleccionExportacion = Set(SeccionRespaldoBrida.allCases)
    @State private var consentimientoCuentas = false
    @State private var consulta = ""
    @State private var filtroContenido: FiltroContenidoRespaldo = .todas
    @State private var modoVista: ModoVistaBrida = .lista
    @State private var programador = ProgramadorCopiaBrida.compartido
    @AppStorage("ajustes.copia.barraFiltrosPlegada") private var barraPlegada = false
#if !BRIDA_SIN_CAPTURAS
    @State private var semillaCapturaAplicada = false
#endif

    /// La restauración se puede inyectar: el panel del sistema que elige el archivo no se abre en las pruebas.
    init(importacion: AlmacenImportacion = AlmacenImportacion(), restauracion: RestauracionPendiente = RestauracionPendiente()) {
        _importacion = State(initialValue: importacion)
        _restauracion = State(initialValue: restauracion)
    }

    private static var columnasResumen: [ColumnaTabla<ColumnaRespaldoResumen>] {
        [
            ColumnaTabla(.incluir, "", ancho: .fijo(34)),
            ColumnaTabla(.seccion, TextosZona02b.texto("zona02b.importarexportarvistaswift.014"), ancho: .flexible(minimo: 210)),
            ColumnaTabla(.elementos, TextosZona02b.texto("zona02b.importarexportarvistaswift.015"), ancho: .fijo(82), alineacion: .fin),
            ColumnaTabla(.bytes, TextosZona02b.texto("zona02b.importarexportarvistaswift.016"), ancho: .fijo(88), alineacion: .fin),
            ColumnaTabla(.estado, TextosZona02b.texto("zona02b.importarexportarvistaswift.017"), ancho: .fijo(132)),
        ]
    }

    private static var columnasPrevia: [ColumnaTabla<ColumnaVistaPreviaRespaldo>] {
        [
            ColumnaTabla(.incluir, "", ancho: .fijo(34)),
            ColumnaTabla(.seccion, TextosZona02b.texto("zona02b.importarexportarvistaswift.014"), ancho: .flexible(minimo: 190)),
            ColumnaTabla(.enCopia, TextosZona02b.texto("zona02b.importarexportarvistaswift.018"), ancho: .fijo(76), alineacion: .fin),
            ColumnaTabla(.bytes, TextosZona02b.texto("zona02b.importarexportarvistaswift.016"), ancho: .fijo(84), alineacion: .fin),
            ColumnaTabla(.delta, TextosZona02b.texto("zona02b.importarexportarvistaswift.019"), ancho: .fijo(62), alineacion: .fin),
            ColumnaTabla(.accion, TextosZona02b.texto("zona02b.importarexportarvistaswift.020"), ancho: .flexible(minimo: 140)),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            panelCopia
            panelProgramada
        }
        // Medir la copia es construirla entera: chats, favoritos, X y una consulta al servicio. Este panel es de los
        // últimos de Ajustes; se mide cuando se llega a él, no al abrir la sección.
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            guard visible else { return }
            Task {
                await LecturaAlEntrar.leer(importacion) {
                    await importacion.actualizarEstadoLocal(
                        almacen: almacen,
                        favoritos: favoritos,
                        preferencias: preferencias
                    )
                }
            }
        }
#if !BRIDA_SIN_CAPTURAS
        .task {
            await aplicarSemillaDeCaptura()
        }
#endif
        .hojaBrida(isPresented: $restauracion.vistaPrevia, titulo: TextosZona02b.texto("zona02b.importarexportarvistaswift.021")) {
            // La copia no cambia con la hoja abierta; el modo y las secciones, sí.
            if let documento = restauracion.documento {
                ContenidoVivoHoja { hojaConfirmacion(documento) }
            }
        }
        .hojaBrida(isPresented: $mostrarMigracion, titulo: TextosZona02b.texto("zona02b.importarexportarvistaswift.022")) {
#if BRIDA_SIN_CAPTURAS
            AsistenteMigracionVista(
                importacion: importacion,
                alTerminar: { mostrarMigracion = false }
            )
#else
            AsistenteMigracionVista(
                importacion: importacion,
                alTerminar: { mostrarMigracion = false },
                paqueteCaptura: escenarioCaptura == "migracion" || escenarioCaptura == "migracion-secciones"
                    ? CapturaCopiaBrida.paquete : nil,
                pasoCaptura: escenarioCaptura == "migracion-secciones" ? .secciones
                    : (escenarioCaptura == "migracion" ? .comprobaciones : nil)
            )
#endif
        }
    }

#if !BRIDA_SIN_CAPTURAS
    /// Capturas de la vista previa y del asistente con un paquete real, sin
    /// pasar por el panel del sistema. Nunca se activa en uso normal.
    private var escenarioCaptura: String? { CapturaCopiaBrida.escenario }

    private func aplicarSemillaDeCaptura() async {
        guard !semillaCapturaAplicada, let escenario = escenarioCaptura else { return }
        if escenario == "migracion" || escenario == "migracion-secciones" {
            semillaCapturaAplicada = true
            mostrarMigracion = true
            return
        }
        guard escenario == "restauracion",
              let url = CapturaCopiaBrida.paquete else { return }
        semillaCapturaAplicada = true
        switch ExportadorBrida.leerSeguro(de: url) {
        case .failure:
            return
        case .success(let datos):
            guard case .success(let leido) = ExportadorBrida.importar(datos) else { return }
            restauracion.documento = leido
            restauracion.nombre = url.lastPathComponent
            restauracion.seleccion = seccionesIncluidas(en: leido)
            if let seccion = CapturaCopiaBrida.seccionSinMarcar {
                restauracion.seleccion.remove(seccion)
            }
            restauracion.modo = .fusionar
            restauracion.vistaPrevia = true
        }
    }
#endif

    // MARK: - Panel de copia

    private var panelCopia: some View {
        PanelBrida(
            titulo: TextosZona02b.texto("zona02b.importarexportarvistaswift.023"),
            detalle: TextosZona02b.texto("zona02b.importarexportarvistaswift.024")
        ) {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.025")) { exportar() }
                    .buttonStyle(.bridaPrimario)
                    .disabled(importacion.operando || seleccionExportacion.isEmpty)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.026"))
                Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.027")) { importar() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(importacion.operando)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.028"))
                Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.029")) {
                    mostrarMigracion = true
                }
                .buttonStyle(.bridaSecundario)
                .disabled(importacion.operando)
                .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.030"))
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.031")) {
                    Task {
                        await importacion.actualizarEstadoLocal(
                            almacen: almacen, favoritos: favoritos, preferencias: preferencias
                        )
                    }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(importacion.cargandoEstado)
                .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.032"))
            }

            HStack(spacing: Estilo.espacioControl) {
                Text(resumenSeleccion)
                    .font(Estilo.mono(12))
                    .monospacedDigit()
                    .foregroundStyle(Estilo.textoEnfasis)
                // En la misma línea: un bloque aparte subía y bajaba la tabla al empezar y al acabar el recuento.
                if importacion.cargandoEstado || importacion.operando {
                    let queSeLee = importacion.operando ? TextosZona02b.texto("zona02b.importarexportarvistaswift.034")
                        : TextosZona02b.texto("zona02b.importarexportarvistaswift.035")
                    Text(TextosZona02d.t("esqueleto.leyendo", queSeLee))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if seleccionExportacion.count < SeccionRespaldoBrida.allCases.count {
                    Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.011")) { seleccionExportacion = Set(SeccionRespaldoBrida.allCases) }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.033"))
                }
            }

            BarraFiltrosBrida(
                consulta: $consulta,
                indicacion: TextosZona02b.texto("zona02b.importarexportarvistaswift.036"),
                seccion: TextosZona02b.texto("zona02b.importarexportarvistaswift.037"),
                activos: filtrosActivos,
                vista: $modoVista,
                recuento: TextosZona02b.texto(filasFiltradas.count == 1 ? "zona02b.copias.fila" : "zona02b.copias.filas", [FormatoNumeros.entero(filasFiltradas.count)]),
                plegada: $barraPlegada,
                mostrarVista: false,
                limpiar: filtroContenido == .todas && consulta.isEmpty ? nil : {
                    filtroContenido = .todas
                    consulta = ""
                },
                orden: { EmptyView() },
                filtros: {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        EtiquetaBrida(TextosZona02b.texto("zona02b.importarexportarvistaswift.038"))
                        ForEach(FiltroContenidoRespaldo.allCases, id: \.self) { opcion in
                            FiltroOpcionBrida(
                                titulo: opcion.titulo,
                                recuento: recuentoPara(opcion),
                                elegida: filtroContenido == opcion
                            ) {
                                filtroContenido = opcion
                            }
                        }
                    }
                }
            )

            if filasFiltradas.isEmpty {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.vacio).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
                    Text(TextosZona02b.texto("zona02b.importarexportarvistaswift.039"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
                }
                .padding(.vertical, Estilo.espacioControl)
            } else {
                TablaBrida(
                    tabla: "copia-seguridad-ajustes",
                    columnas: Self.columnasResumen,
                    datos: filasFiltradas
                ) { fila in
                    FilaTablaBrida(tabla: "copia-seguridad-ajustes", columnas: Self.columnasResumen) { col in
                        switch col.clave {
                        case .incluir:
                            CasillaSeccionBrida(
                                activa: seleccionExportacion.contains(fila.seccion),
                                etiqueta: fila.seccion.titulo
                            ) {
                                alternarExportacion(fila.seccion)
                            }
                        case .seccion:
                            Text(fila.seccion.titulo)
                                .font(Estilo.cuerpo)
                                .foregroundStyle(Estilo.textoEnfasis)
                                .lineLimit(1)
                        case .elementos:
                            // Hasta que acaba el recuento no se sabe: un cero sería mentira.
                            Text(importacion.cargandoEstado && importacion.tamanos.isEmpty ? "–" : FormatoNumeros.entero(fila.elementos))
                                .font(Estilo.mono(12))
                                .monospacedDigit()
                                .foregroundStyle(Estilo.textoEnfasis)
                        case .bytes:
                            Text(fila.bytes > 0 && fila.elementos > 0
                                 ? FormatoNumeros.bytes(fila.bytes) : "—")
                                .font(Estilo.mono(12))
                                .monospacedDigit()
                                .foregroundStyle(Estilo.textoSecundario)
                        case .estado:
                            Text(fila.estado)
                                .font(Estilo.ayuda)
                                .foregroundStyle(seleccionExportacion.contains(fila.seccion)
                                                 ? Estilo.textoSecundario : Estilo.textoDesactivado)
                                .lineLimit(1)
                        }
                    }
                }
            }

            HStack(spacing: Estilo.espacioControl) {
                InterruptorBrida(TextosZona02b.texto("zona02b.importarexportarvistaswift.040"), activo: $consentimientoCuentas)
                    .disabled(!seleccionExportacion.contains(.cuentasReferencia))
                Spacer(minLength: 0)
                if seleccionExportacion.contains(.cuentasReferencia) && !consentimientoCuentas {
                    Text(TextosZona02b.texto("zona02b.importarexportarvistaswift.041"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                }
            }
            Text(TextosZona02b.texto("zona02b.copias.queda-fuera"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            if !importacion.mensaje.isEmpty {
                Text(importacion.mensaje)
                    .font(Estilo.ayuda)
                    .foregroundStyle(importacion.esError ? Estilo.estadoError : Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !importacion.cuentasARevincular.isEmpty {
                Text(TextosZona02b.texto("zona02b.importarexportarvistaswift.042", [String(describing: (nombresCuentas(importacion.cuentasARevincular)))]))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !importacion.planesPendientes.isEmpty {
                ReglaBrida()
                EtiquetaBrida(TextosZona02b.texto("zona02b.importarexportarvistaswift.043"))
                FlujoBrida(espacio: Estilo.espacioControl) {
                    ForEach(importacion.planesPendientes, id: \.self) { entrada in
                        Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.044", [entrada.nombre])) {
                            Task { await acciones.unaVez(entrada.json) { await preparar(entrada) } }
                        }
                        .buttonStyle(.bridaSecundario)
                        .disabled(acciones.enVuelo(entrada.json))
                        .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.045", [entrada.nombre]))
                    }
                }
            }
        }
    }

    // MARK: - Copia programada

    private var panelProgramada: some View {
        PanelBrida(
            titulo: TextosZona02b.texto("zona02b.importarexportarvistaswift.046"),
            detalle: TextosZona02b.texto("zona02b.importarexportarvistaswift.047")
        ) {
            HStack(spacing: Estilo.espacioGrupo) {
                SelectorBrida(
                    opciones: [(FrecuenciaCopiaBrida.manual, TextosZona02b.texto("zona02b.importarexportarvistaswift.048")),
                               (.diaria, TextosZona02b.texto("zona02b.importarexportarvistaswift.049")), (.semanal, TextosZona02b.texto("zona02b.importarexportarvistaswift.050"))],
                    seleccion: Binding(
                        get: { programador.ajustes.frecuencia },
                        set: { nueva in ajustarProgramacion { $0.frecuencia = nueva } }
                    ),
                    etiquetaAccesible: TextosZona02b.texto("zona02b.importarexportarvistaswift.051")
                )
                if programador.programada {
                    MenuBrida(TextosZona02b.texto("zona02b.importarexportarvistaswift.052"), opciones: horasDelDia, seleccion: Binding(
                        get: { programador.ajustes.hora },
                        set: { nueva in ajustarProgramacion { $0.hora = nueva } }
                    ), mostrarEtiqueta: false)
                    MenuBrida(TextosZona02b.texto("zona02b.importarexportarvistaswift.053"), opciones: retenciones, seleccion: Binding(
                        get: { programador.ajustes.retencion },
                        set: { nueva in ajustarProgramacion { $0.retencion = nueva } }
                    ), mostrarEtiqueta: false)
                }
                Spacer(minLength: 0)
            }

            if programador.programada {
                HStack(spacing: Estilo.espacioControl) {
                    Button(programador.ajustes.destino == nil ? TextosZona02b.texto("zona02b.importarexportarvistaswift.054") : TextosZona02b.texto("zona02b.importarexportarvistaswift.055")) {
                        elegirDestino()
                    }
                    if let destino = programador.ajustes.destino {
                        Text(URL(fileURLWithPath: destino).lastPathComponent)
                            .font(Estilo.mono(12))
                            .foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button(TextosZona02b.texto(programador.copiando ? "zona02b.copias.copiando"
                                                                    : "zona02b.importarexportarvistaswift.056")) { copiaAhora() }
                        .disabled(programador.ajustes.destino == nil || programador.copiando)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.057"))
                }
            }

            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.importarexportarvistaswift.058"))
                Text(programador.ultimaTexto)
                    .font(Estilo.mono(12))
                    .foregroundStyle(Estilo.textoEnfasis)
                Spacer(minLength: 0)
            }

            if !programador.resultado.isEmpty {
                Text(programador.resultado)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .destinoDesplazamiento("copia-programada")
    }

    private var horasDelDia: [(valor: Int, titulo: String)] {
        (0...23).map { hora in
            (valor: hora, titulo: String(format: "%02d:00", hora))
        }
    }

    private var retenciones: [(valor: Int, titulo: String)] {
        AjustesCopiaProgramadaBrida.retencionesValidas.map {
            (valor: $0, titulo: TextosZona02b.texto($0 == 1 ? "zona02b.copias.retencion.una" : "zona02b.copias.retencion.varias", [FormatoNumeros.entero($0)]))
        }
    }

    private func ajustarProgramacion(_ cambio: (inout AjustesCopiaProgramadaBrida) -> Void) {
        var nuevos = programador.ajustes
        cambio(&nuevos)
        programador.actualizar(nuevos)
    }

    private func alternarExportacion(_ seccion: SeccionRespaldoBrida) {
        if seleccionExportacion.contains(seccion) {
            seleccionExportacion.remove(seccion)
            if seccion == .cuentasReferencia { consentimientoCuentas = false }
        } else {
            seleccionExportacion.insert(seccion)
        }
    }

    // MARK: - Inventario local para la tabla

    private var filasInventario: [FilaInventarioRespaldo] {
        let local = importacion.estadoLocal
        let favoritosActuales = favoritos.estado.favoritos.count + favoritos.estado.colecciones.count
        let modelos = almacen.inventario.valor?.count ?? local.manifiesto.count
        let cuentas = local.cuentasReferencia.filter(\.vinculada).count

        func fila(_ seccion: SeccionRespaldoBrida, _ elementos: Int) -> FilaInventarioRespaldo {
            FilaInventarioRespaldo(
                seccion: seccion,
                elementos: elementos,
                bytes: importacion.tamanos[seccion]?.bytes ?? 0,
                estado: estado(de: seccion, elementos: elementos)
            )
        }

        return [
            fila(.ajustes, 15),
            fila(.manifiesto, modelos),
            fila(.favoritos, favoritosActuales),
            fila(.conversaciones, local.conversaciones.count),
            fila(.coleccionesX, local.coleccionesX.count),
            fila(.perfilesInferencia, local.perfilesInferencia.count),
            fila(.recetasModelos, local.recetasModelos.count),
            fila(.cuentasReferencia, cuentas),
            fila(.memoriaAsistente, local.memoriaAsistente.count),
            fila(.personasAsistente, local.personasAsistente.count),
        ]
    }

    private func estado(de seccion: SeccionRespaldoBrida, elementos: Int) -> String {
        guard seleccionExportacion.contains(seccion) else { return TextosZona02b.texto("zona02b.importarexportarvistaswift.059") }
        switch seccion {
        case .ajustes: return TextosZona02b.texto("zona02b.importarexportarvistaswift.060")
        case .manifiesto: return elementos == 0 ? TextosZona02b.texto("zona02b.importarexportarvistaswift.061") : TextosZona02b.texto("zona02b.importarexportarvistaswift.062")
        case .cuentasReferencia:
            if elementos == 0 { return TextosZona02b.texto("zona02b.importarexportarvistaswift.063") }
            return consentimientoCuentas ? TextosZona02b.texto("zona02b.importarexportarvistaswift.064") : TextosZona02b.texto("zona02b.importarexportarvistaswift.065")
        default: return elementos == 0 ? TextosZona02b.texto("zona02b.importarexportarvistaswift.066") : TextosZona02b.texto("zona02b.importarexportarvistaswift.060")
        }
    }

    private var filasFiltradas: [FilaInventarioRespaldo] {
        let texto = consulta.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return filasInventario.filter { fila in
            switch filtroContenido {
            case .todas: break
            case .conDatos: if fila.elementos == 0 { return false }
            case .vacias: if fila.elementos > 0 { return false }
            }
            if texto.isEmpty { return true }
            return fila.seccion.titulo.lowercased().contains(texto)
                || fila.seccion.alcance.lowercased().contains(texto)
                || fila.estado.lowercased().contains(texto)
        }
    }

    private var filtrosActivos: [FiltroActivoBrida] {
        guard filtroContenido != .todas else { return [] }
        return [
            FiltroActivoBrida(id: "contenido", titulo: filtroContenido.titulo) {
                filtroContenido = .todas
            }
        ]
    }

    private func recuentoPara(_ opcion: FiltroContenidoRespaldo) -> Int {
        switch opcion {
        case .todas: return filasInventario.count
        case .conDatos: return filasInventario.filter { $0.elementos > 0 }.count
        case .vacias: return filasInventario.filter { $0.elementos == 0 }.count
        }
    }

    private var resumenSeleccion: String {
        let tamano: String
        if importacion.medidaFallo {
            tamano = TextosBrida.texto("copia.secciones.sinMedir", respaldo: TextosZona02b.texto("zona02b.importarexportarvistaswift.067"))
        } else {
            let bytes = seleccionExportacion.reduce(0) { $0 + (importacion.tamanos[$1]?.bytes ?? 0) }
            tamano = FormatoNumeros.bytes(bytes)
        }
        return TextosZona02b.texto("zona02b.importarexportarvistaswift.068", [String(describing: (seleccionExportacion.count)), String(describing: (SeccionRespaldoBrida.allCases.count)), String(describing: (tamano))])
    }

    // MARK: - Vista previa antes de restaurar

    private func hojaConfirmacion(_ documento: DocumentoBrida) -> some View {
        PanelBrida(
            titulo: TextosZona02b.texto("zona02b.importarexportarvistaswift.069"),
            detalle: TextosZona02b.texto("zona02b.importarexportarvistaswift.070")
        ) {
            HStack(spacing: Estilo.espacioControl) {
                Text(restauracion.nombre)
                    .font(Estilo.mono(12))
                    .foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1)
                Text(documento.paquete == nil ? TextosZona02b.texto("zona02b.importarexportarvistaswift.071") : TextosZona02b.texto("zona02b.importarexportarvistaswift.072"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                if documento.version >= DocumentoBrida.versionCompletaAnterior {
                    HStack(spacing: 4) {
                        IconoPixel(.aplicado)
                            .foregroundStyle(Estilo.estadoActivo)
                        Text("SHA-256")
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.estadoActivo)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.importarexportarvistaswift.073"))
                }
                Spacer(minLength: 0)
                if !documento.generado.isEmpty {
                    Text(FormatoNumeros.fecha(texto: documento.generado))
                        .font(Estilo.mono(11))
                        .foregroundStyle(Estilo.textoSecundario)
                }
            }

            ReglaBrida()
            HStack(spacing: Estilo.espacioGrupo) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.importarexportarvistaswift.074"))
                SelectorBrida(
                    opciones: [(ModoRestauracionBrida.fusionar, TextosZona02b.texto("zona02b.importarexportarvistaswift.075")), (.sustituir, TextosZona02b.texto("zona02b.importarexportarvistaswift.076"))],
                    seleccion: $restauracion.modo,
                    etiquetaAccesible: TextosZona02b.texto("zona02b.importarexportarvistaswift.077")
                )
                Spacer(minLength: 0)
                Text(restauracion.modo == .fusionar
                     ? TextosZona02b.texto("zona02b.importarexportarvistaswift.078")
                     : TextosZona02b.texto("zona02b.importarexportarvistaswift.079"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
            }

            ReglaBrida()
            let previa = RepositorioRespaldoBrida.construirVistaPrevia(
                documento: documento,
                actual: importacion.estadoLocal,
                modo: restauracion.modo
            )
            TablaBrida(
                tabla: "vista-previa-restauracion",
                columnas: Self.columnasPrevia,
                datos: previa
            ) { fila in
                FilaTablaBrida(tabla: "vista-previa-restauracion", columnas: Self.columnasPrevia) { col in
                    switch col.clave {
                    case .incluir:
                        CasillaSeccionBrida(
                            activa: restauracion.seleccion.contains(fila.seccion),
                            etiqueta: fila.seccion.titulo,
                            habilitada: fila.incluida
                        ) {
                            alternarRestauracion(fila.seccion)
                        }
                    case .seccion:
                        Text(fila.seccion.titulo)
                            .font(Estilo.cuerpo)
                            .foregroundStyle(fila.incluida ? Estilo.textoEnfasis : Estilo.textoDesactivado)
                            .lineLimit(1)
                    case .enCopia:
                        Text(FormatoNumeros.entero(fila.enCopia))
                            .font(Estilo.mono(12))
                            .monospacedDigit()
                            .foregroundStyle(Estilo.textoEnfasis)
                    case .bytes:
                        Text(fila.bytes > 0 ? FormatoNumeros.bytes(fila.bytes) : "—")
                            .font(Estilo.mono(12))
                            .monospacedDigit()
                            .foregroundStyle(Estilo.textoSecundario)
                    case .delta:
                        Text(textoDelta(fila.delta))
                            .font(Estilo.mono(12))
                            .monospacedDigit()
                            .foregroundStyle(fila.delta == 0 ? Estilo.textoSecundario : Estilo.textoEnfasis)
                    case .accion:
                        Text(fila.incluida ? fila.accion : TextosZona02b.texto("zona02b.importarexportarvistaswift.059"))
                            .font(Estilo.ayuda)
                            .foregroundStyle(fila.tieneCambios ? Estilo.textoEnfasis : Estilo.textoSecundario)
                            .lineLimit(1)
                    }
                }
            }

            let cuentas = (documento.cuentasReferencia ?? []).filter(\.vinculada)
            if !cuentas.isEmpty, restauracion.seleccion.contains(.cuentasReferencia) {
                ReglaBrida()
                Text(TextosZona02b.texto("zona02b.importarexportarvistaswift.080", [String(describing: (nombresCuentas(cuentas)))]))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if importacion.esError, !importacion.mensaje.isEmpty {
                Text(importacion.mensaje)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Estilo.espacioControl) {
                Text(bytesRestauracionTexto(documento))
                    .font(Estilo.mono(12))
                    .monospacedDigit()
                    .foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.098")) {
                    restauracion.vistaPrevia = false
                    restauracion.documento = nil
                    importacion.esError = false
                    importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.081")
                }
                .buttonStyle(.bridaSecundario)
                .disabled(importacion.operando)
                Button(TextosZona02b.texto("zona02b.importarexportarvistaswift.082", [String(describing: (restauracion.seleccion.count))])) { confirmar(documento) }
                    .buttonStyle(.bridaPrimario)
                    .disabled(restauracion.seleccion.isEmpty || importacion.operando)
                    // «Sustituir» quita lo que haya: se confirma a propósito.
                    .retornoConfirma(salvoSi: restauracion.modo == .sustituir)
            }
        }
        .frame(minWidth: 800)
    }

    /// Resumen de lo que se va a restaurar. Si una sección no se puede medir se
    /// dice «sin medir»: nunca se presenta un cero que parecería un dato real.
    private func bytesRestauracionTexto(_ documento: DocumentoBrida) -> String {
        let secciones = TextosZona02b.texto(restauracion.seleccion.count == 1 ? "zona02b.copias.seccion" : "zona02b.copias.secciones", [FormatoNumeros.entero(restauracion.seleccion.count)])
        do {
            let medida = try ExportadorBrida.datosPorSeccion(de: documento)
            let bytes = restauracion.seleccion.reduce(0) { $0 + (medida[$1]?.datos.count ?? 0) }
            return "\(secciones) · \(FormatoNumeros.bytes(bytes))"
        } catch {
            RegistroCopiaBrida.falloDeMedida(error)
            return "\(secciones) · \(TextosBrida.texto("copia.secciones.sinMedir", respaldo: "sin medir"))"
        }
    }

    private func textoDelta(_ delta: Int) -> String {
        if delta > 0 { return "+\(FormatoNumeros.entero(delta))" }
        if delta < 0 { return "−\(FormatoNumeros.entero(-delta))" }
        return "0"
    }

    private func alternarRestauracion(_ seccion: SeccionRespaldoBrida) {
        if restauracion.seleccion.contains(seccion) {
            restauracion.seleccion.remove(seccion)
        } else {
            restauracion.seleccion.insert(seccion)
        }
    }

    private func nombresCuentas(_ cuentas: [CuentaReferenciaRespaldo]) -> String {
        cuentas.map { cuenta in
            guard let usuario = cuenta.usuario, !usuario.isEmpty else { return cuenta.etiqueta }
            return "\(cuenta.etiqueta) (@\(usuario))"
        }.joined(separator: ", ")
    }

    // MARK: - Acciones

    private func exportar() {
        Task { await exportarPaquete() }
    }

    private func exportarPaquete() async {
        importacion.operando = true
        defer { importacion.operando = false }

        let base: DocumentoBrida
        do {
            base = try await ConstructorCopiaBrida.documento(
                almacen: almacen,
                favoritos: favoritos,
                preferencias: preferencias
            )
        } catch {
            importacion.esError = true
            importacion.mensaje = TextosBrida.texto(
                "copia.preparar.fallo", respaldo: "No se pudo preparar la copia de seguridad: %@",
                causa: ErrorLegible.causaEnFrase(error))
            return
        }
        let paquete: DocumentoBrida
        do {
            paquete = try ExportadorBrida.construirPaquete(
                desde: base,
                seleccion: seleccionExportacion,
                consentimientoCuentas: consentimientoCuentas
            )
        } catch {
            importacion.esError = true
            importacion.mensaje = TextosBrida.texto(
                "copia.preparar.fallo", respaldo: "No se pudo preparar la copia de seguridad: %@",
                causa: ErrorLegible.causaEnFrase(error))
            return
        }
        let datos: Data
        switch ExportadorBrida.codificarComprobada(paquete) {
        case .success(let comprobados): datos = comprobados
        case .failure(let error):
            importacion.esError = true
            importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.083", [error.motivo])
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = TextosZona02b.texto("zona02b.importarexportarvistaswift.085")
        panel.message = TextosZona02b.texto("zona02b.importarexportarvistaswift.086")
        guard panel.runModal() == .OK, let carpeta = panel.url else { return }

        switch ExportadorBrida.escribirArchivoSeguro(datos, en: carpeta, nombreArchivo: ExportadorBrida.nombreArchivoPaquete()) {
        case .success(let url):
            let huella = String((paquete.integridad?.sha256Total ?? "").prefix(12))
            importacion.esError = false
            importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.087", [String(describing: (url.lastPathComponent)), String(describing: (FormatoNumeros.bytes(datos.count))), String(describing: (huella)), String(describing: (seleccionExportacion.count))])
                + AlmacenImportacion.avisosDeCopia(paquete, elegidas: seleccionExportacion)
            await importacion.actualizarEstadoLocal(
                almacen: almacen, favoritos: favoritos, preferencias: preferencias
            )
        case .failure(let error):
            importacion.esError = true
            importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.088", [String(describing: (error.motivo))])
        }
    }

    private func importar() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = TextosZona02b.texto("zona02b.importarexportarvistaswift.089")
        panel.message = TextosZona02b.texto("zona02b.importarexportarvistaswift.090")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                switch ExportadorBrida.leerSeguro(de: url) {
                case .success(let datos):
                    switch ExportadorBrida.importar(datos) {
                    case .success(let leido):
                        restauracion.documento = leido
                        restauracion.nombre = url.lastPathComponent
                        restauracion.seleccion = seccionesIncluidas(en: leido)
                        restauracion.modo = .fusionar
                        importacion.esError = false
                        importacion.mensaje = ""
                        restauracion.vistaPrevia = true
                    case .failure(let error):
                        importacion.esError = true
                        importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.091", [String(describing: (error.motivo))])
                    }
                case .failure(let error):
                    importacion.esError = true
                    importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.091", [String(describing: (error.motivo))])
                }
            }
        }
    }

    private func seccionesIncluidas(en documento: DocumentoBrida) -> Set<SeccionRespaldoBrida> {
        if let paquete = documento.paquete {
            return Set(paquete.incluidas)
        }
        var incluidas: Set<SeccionRespaldoBrida> = [.ajustes, .manifiesto]
        if documento.favoritos != nil { incluidas.insert(.favoritos) }
        if documento.conversaciones != nil { incluidas.insert(.conversaciones) }
        if documento.coleccionesX != nil { incluidas.insert(.coleccionesX) }
        if documento.perfilesInferencia != nil { incluidas.insert(.perfilesInferencia) }
        if documento.recetasModelos != nil { incluidas.insert(.recetasModelos) }
        if documento.cuentasReferencia != nil { incluidas.insert(.cuentasReferencia) }
        if documento.memoriaAsistente != nil { incluidas.insert(.memoriaAsistente) }
        if documento.personasAsistente != nil { incluidas.insert(.personasAsistente) }
        return incluidas
    }

    private func confirmar(_ documento: DocumentoBrida) {
        guard !importacion.operando else { return }
        importacion.operando = true
        Task {
            defer { importacion.operando = false }
            do {
                try await importacion.confirmar(
                    documento,
                    modo: restauracion.modo,
                    preferencias: preferencias,
                    restauracion: RestauracionBrida.compartida,
                    favoritos: favoritos,
                    almacen: almacen,
                    seleccion: restauracion.seleccion
                )
                restauracion.vistaPrevia = false
                restauracion.documento = nil
                await importacion.actualizarEstadoLocal(
                    almacen: almacen, favoritos: favoritos, preferencias: preferencias
                )
            } catch {
                importacion.esError = true
                importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.092", [String(describing: (ErrorLegible.causa(error)))])
            }
        }
    }

    private func preparar(_ entrada: EntradaPlanCatalogo) async {
        do {
            let respuesta = try await descargas.cliente.planificar(entrada)
            descargas.registrarPlan(respuesta, entrada: entrada, titulo: entrada.nombre)
            importacion.planesPendientes.removeAll { $0 == entrada }
            importacion.esError = false
            importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.094")
        } catch {
            importacion.esError = true
            importacion.mensaje = TextosZona02b.texto("zona02b.importarexportarvistaswift.095", [String(describing: (AlmacenDescargas.texto(error)))])
        }
    }

    private func elegirDestino() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = TextosZona02b.texto("zona02b.importarexportarvistaswift.096")
        panel.message = TextosZona02b.texto("zona02b.importarexportarvistaswift.097")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                switch ExportadorBrida.validarDestinoExportacion(url) {
                case .success(let valida):
                    ajustarProgramacion { ajustes in
                        ajustes.destino = valida.path
                        if ajustes.frecuencia == .manual { ajustes.frecuencia = .diaria }
                    }
                case .failure(let error):
                    importacion.esError = true
                    importacion.mensaje = error.motivo
                }
            }
        }
    }

    private func copiaAhora() {
        Task {
            _ = await programador.ejecutarAhora {
                try await ConstructorCopiaBrida.documento(
                    almacen: almacen,
                    favoritos: favoritos,
                    preferencias: preferencias
                )
            }
            await importacion.actualizarEstadoLocal(
                almacen: almacen, favoritos: favoritos, preferencias: preferencias
            )
        }
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var copia: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "copia", titulo: TextosZona02b.texto("zona02b.importarexportarvistaswift.023"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "copia.panel", control: TextosZona02b.texto("zona02b.importarexportarvistaswift.023"),
                    terminos: ["copia", "copias", "respaldo", "exportar", "importar", "restaurar",
                               "migrar", "paquete", "programada", "seguridad"]),
            ])
    }
}

/// Lo que trae una copia y acaba leyendo un modelo como instrucciones.
private struct TextosDeUnaCopia: Encodable {
    let recuerdos: [String]?
    let personas: [PersonaAsistente]?
    let perfiles: [PerfilInferenciaRespaldo]?

    init(_ documento: DocumentoBrida) {
        recuerdos = documento.memoriaAsistente?.map(\.texto)
        personas = documento.personasAsistente
        perfiles = documento.perfilesInferencia
    }
}
