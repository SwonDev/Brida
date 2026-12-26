//
//  OrdenPersonal+Cosas.swift — cómo se ve y cómo se cambia cada cosa que guarda la persona
//

import Foundation
import GestorModelosCore

// MARK: - Lo que se puede hacer con cada cosa

extension OrdenPersonal {
    enum AccionFavoritos: String, CaseIterable {
        case anadir, quitar, mover, crearColeccion = "crear_coleccion", renombrarColeccion = "renombrar_coleccion"
        case borrarColeccion = "borrar_coleccion"
    }
    enum AccionAlias: String, CaseIterable { case poner, quitar }
    enum AccionProyectos: String, CaseIterable {
        case crear, editar, archivar, reactivar, borrar, anadirReceta = "anadir_receta", quitarReceta = "quitar_receta"
        case editarReceta = "editar_receta", anadirResultado = "anadir_resultado", quitarResultado = "quitar_resultado"
        case anadirDocumentos = "anadir_documentos", quitarDocumentos = "quitar_documentos", duplicar
        case guardarPlantilla = "guardar_plantilla", renombrarPlantilla = "renombrar_plantilla"
        case borrarPlantilla = "borrar_plantilla"
    }
    enum AccionEstilos: String, CaseIterable { case crear, editar, elegir, borrar }
    enum AccionGlosario: String, CaseIterable { case anadir, editar, borrar }
    enum AccionPrompts: String, CaseIterable { case guardar, editar, borrar }
    enum AccionMemoria: String, CaseIterable { case recordar, corregir, olvidar, olvidarTodo = "olvidar_todo" }

    static func leerAccion<Accion: RawRepresentable & CaseIterable>(_ pedido: Pedido) throws -> Accion where Accion.RawValue == String {
        guard let accion = pedido.accion.flatMap(Accion.init(rawValue:)) else {
            throw ErrorOrdenApp(mensaje: t("accion", pedido.accion ?? "", Accion.allCases.map(\.rawValue).joined(separator: ", ")))
        }
        return accion
    }
}

// MARK: - Favoritos y alias

extension OrdenPersonal {
    static func verFavoritos(_ almacenes: AlmacenesPersonales) throws -> Lista {
        let estado = try almacenes.favoritos().estado
        return Lista(elementos: estado.favoritos.map {
            Fila(id: referencia($0), nombre: $0.tituloVisible, coleccion: estado.nombreColeccion($0.coleccionId),
                 modalidad: $0.modalidad, fecha: String($0.anadido.prefix(10)))
        }, grupos: estado.colecciones.map(\.nombre).joined(separator: ", "))
    }

    /// `organización/modelo` o `civitai:<número>`: lo mismo que se pega para añadirlo.
    private static func referencia(_ favorito: FavoritoBrida) -> String {
        favorito.proveedor == .civitai ? "civitai:" + favorito.modeloId : favorito.modeloId
    }

    static func cambiarFavoritos(_ pedido: Pedido, _ almacenes: AlmacenesPersonales) throws -> Cambio {
        let accion: AccionFavoritos = try leerAccion(pedido)
        let almacen = try almacenes.favoritos()
        let fallo = ErrorOrdenApp(mensaje: t("sin-guardar"))
        func coleccion(_ nombre: String) throws -> ColeccionBrida {
            try buscar(nombre, en: almacen.estado.colecciones, id: \.id, nombre: \.nombre)
        }
        /// La colección pedida; si no existe, se crea. Sin nombre, ninguna.
        func destino() throws -> ColeccionBrida? {
            guard let pedida = pedido.coleccion, !pedida.isEmpty else { return nil }
            if !almacen.estado.colecciones.contains(where: { ValidacionAliasModelo.clave($0.nombre) == ValidacionAliasModelo.clave(pedida) }) {
                guard almacen.crearColeccion(pedida) else { throw fallo }
            }
            return try coleccion(pedida)
        }
        func favorito() throws -> FavoritoBrida {
            try buscar(pedido.cual, en: almacen.estado.favoritos, id: referencia, nombre: \.tituloVisible)
        }
        switch accion {
        case .anadir:
            let pegado = try exigir(pedido.modelo, "modelo")
            guard let referencia = FichasVinculadas.referencia(pegado) else {
                throw ErrorOrdenApp(mensaje: t("favorito.no-reconocido", pegado))
            }
            let civitai = referencia.hasPrefix("civitai:")
            let id = civitai ? String(referencia.dropFirst("civitai:".count)) : referencia
            guard !almacen.esFavorito(proveedor: civitai ? .civitai : .hf, modeloId: id) else {
                throw ErrorOrdenApp(mensaje: t("ya-existe", referencia))
            }
            let grupo = try destino()
            let modalidad: ModalidadBrida? = try opcion(pedido.modalidad, "modalidad")
            // En Civitai el identificador es un número: sin nombre, nadie sabría qué es.
            let nombre = civitai ? try exigir(pedido.nombre, "nombre") : pedido.nombre?.conAlgo ?? NombreModelo.etiqueta(id).titulo
            guard almacen.agregar(FavoritoBrida(proveedor: civitai ? .civitai : .hf, modeloId: id, titulo: nombre,
                                                modalidad: modalidad?.rawValue, coleccionId: grupo?.id)) else { throw fallo }
            return Cambio(nombre: nombre, ahora: [referencia, modalidad?.titulo, grupo?.nombre].compactMap(\.self).joined(separator: " · "))
        case .quitar:
            let elegido = try favorito()
            let antes = [referencia(elegido), almacen.estado.nombreColeccion(elegido.coleccionId)]
            guard almacen.quitar(proveedor: elegido.proveedor, modeloId: elegido.modeloId) else { throw fallo }
            return Cambio(nombre: elegido.tituloVisible, antes: antes.compactMap(\.self).joined(separator: " · "))
        case .mover:
            let elegido = try favorito()
            let antes = almacen.estado.nombreColeccion(elegido.coleccionId)
            let grupo = try destino()
            if grupo?.id != elegido.coleccionId {
                guard almacen.asignar(coleccionId: grupo?.id, proveedor: elegido.proveedor, modeloId: elegido.modeloId)
                else { throw fallo }
            }
            return diferencias(elegido.tituloVisible, [("coleccion", antes, grupo?.nombre)])
        case .crearColeccion:
            let nombre = try exigir(pedido.coleccion, "coleccion")
            guard almacen.crearColeccion(nombre) else { throw ErrorOrdenApp(mensaje: t("ya-existe", nombre)) }
            return Cambio(nombre: nombre, ahora: nombre)
        case .renombrarColeccion:
            let elegida = try coleccion(try exigir(pedido.coleccion, "coleccion"))
            let nombre = try exigir(pedido.nombre, "nombre")
            guard almacen.renombrarColeccion(elegida.id, nombre: nombre) else {
                throw ErrorOrdenApp(mensaje: t("ya-existe", nombre))
            }
            return diferencias(elegida.nombre, [("nombre", elegida.nombre, nombre)])
        case .borrarColeccion:
            let elegida = try coleccion(try exigir(pedido.coleccion, "coleccion"))
            let dentro = almacen.estado.favoritos.filter { $0.coleccionId == elegida.id }.map(\.tituloVisible)
            guard almacen.eliminarColeccion(elegida.id) else { throw fallo }
            return Cambio(nombre: elegida.nombre, antes: ([elegida.nombre] + dentro).joined(separator: "\n· "))
        }
    }

    static func verAlias(_ almacenes: AlmacenesPersonales) throws -> Lista {
        Lista(elementos: try almacenes.alias().estado.alias.sorted { $0.key < $1.key }.map { Fila(id: $0.key, nombre: $0.value) })
    }

    static func cambiarAlias(_ pedido: Pedido, _ almacenes: AlmacenesPersonales, modelos: [String: String]) throws -> Cambio {
        let accion: AccionAlias = try leerAccion(pedido)
        let almacen = try almacenes.alias()
        let pedidoModelo = try exigir(pedido.modelo, "modelo")
        do {
            switch accion {
            case .poner:
                let nombres = modelos.merging(almacen.estado.alias) { _, alias in alias }
                let id = try buscar(pedidoModelo, en: Array(modelos.keys), id: \.self) { nombres[$0] ?? $0 }
                let antes = almacen.alias(de: id)
                let nuevo = try almacen.fijar(try exigir(pedido.nombre, "nombre"), para: id, otrosNombres: nombres)
                return Cambio(nombre: modelos[id] ?? id, antes: antes, ahora: nuevo)
            case .quitar:
                let puesto = try buscar(pedidoModelo, en: Array(almacen.estado.alias), id: \.key, nombre: \.value)
                try almacen.quitar(puesto.key)
                return Cambio(nombre: puesto.key, antes: puesto.value)
            }
        } catch let error as ErrorAliasModelo {
            throw ErrorOrdenApp(mensaje: error.mensaje)
        }
    }
}

// MARK: - Proyectos

extension OrdenPersonal {
    static func verProyectos(_ almacenes: AlmacenesPersonales) throws -> Lista {
        let almacen = try almacenes.proyectos()
        return Lista(elementos: almacen.proyectos.map { proyecto in
            Fila(id: corto(proyecto.id), nombre: proyecto.nombre, texto: proyecto.instrucciones.conAlgo,
                 detalle: proyecto.descripcion.conAlgo, modelo: proyecto.preferencias.modelo,
                 contiene: almacen.impacto(proyecto: proyecto.id).resumenLegible,
                 recetas: proyecto.recetasProyecto.map(\.nombre).joined(separator: ", ").conAlgo,
                 resultados: resultados(proyecto).joined(separator: ", ").conAlgo,
                 documentos: proyecto.coleccionesDocumentos.joined(separator: ", ").conAlgo,
                 color: proyecto.color.rawValue, motor: proyecto.preferencias.harness,
                 fecha: dia(proyecto.actualizado), activo: !proyecto.archivado)
        }, grupos: almacen.plantillas.map(\.nombre).joined(separator: ", "))
    }

    static func cambiarProyectos(_ pedido: Pedido, _ almacenes: AlmacenesPersonales) throws -> Cambio {
        let accion: AccionProyectos = try leerAccion(pedido)
        let almacen = try almacenes.proyectos()
        func proyecto() throws -> ProyectoLocal {
            try buscar(pedido.cual, en: almacen.proyectos, id: { corto($0.id) }, nombre: \.nombre)
        }
        if accion == .crear {
            let nombre = try exigir(pedido.nombre, "nombre")
            guard !almacen.proyectos.contains(where: { ValidacionAliasModelo.clave($0.nombre) == ValidacionAliasModelo.clave(nombre) })
            else { throw ErrorOrdenApp(mensaje: t("ya-existe", nombre)) }
            let plantilla = try pedido.plantilla.flatMap(\.conAlgo).map {
                try buscar($0, en: almacen.plantillas, id: \.id, nombre: \.nombre)
            }
            let creado = try plantilla.map { try almacen.crearDesdePlantilla($0, nombre: nombre) } ?? almacen.crear(nombre: nombre)
            try editar(creado, pedido, almacen)
            return Cambio(nombre: nombre, ahora: campos(nil, almacen.proyecto(id: creado.id)).ahora)
        }
        if [.renombrarPlantilla, .borrarPlantilla].contains(accion) {
            let elegida = try buscar(pedido.cual, en: almacen.plantillasPropias, id: \.id, nombre: \.nombre)
            if accion == .borrarPlantilla {
                try almacen.borrarPlantilla(elegida.id)
                return Cambio(nombre: elegida.nombre, antes: [elegida.nombre, elegida.detalle, elegida.instrucciones]
                    .compactMap(\.conAlgo).joined(separator: "\n"))
            }
            try almacen.renombrarPlantilla(elegida.id, nombre: try exigir(pedido.nombre, "nombre"))
            return diferencias(elegida.nombre, [("nombre", elegida.nombre, almacen.plantilla(id: elegida.id)?.nombre)])
        }
        let antes = try proyecto()
        switch accion {
        case .crear, .renombrarPlantilla, .borrarPlantilla: break
        case .editar: try editar(antes, pedido, almacen)
        case .duplicar:
            // Sin sus chats: son conversaciones de la persona, y el Asistente solo trabaja con la que tiene abierta.
            let copia = try almacen.duplicar(antes.id)
            if let nombre = pedido.nombre?.conAlgo {
                try almacen.guardarEdicion(copia.con { $0.nombre = nombre }, alAbrir: copia, campos: ProyectoLocal.ficha)
            }
            return Cambio(nombre: antes.nombre, ahora: campos(nil, almacen.proyecto(id: copia.id)).ahora)
        case .guardarPlantilla:
            let plantilla = try almacen.guardarComoPlantilla(antes.id, nombre: pedido.nombre?.conAlgo ?? antes.nombre)
            return Cambio(nombre: plantilla.nombre, ahora: [plantilla.nombre, plantilla.detalle, plantilla.instrucciones]
                .compactMap(\.conAlgo).joined(separator: "\n"))
        case .editarReceta:
            let receta = try buscar(pedido.nombre, en: antes.recetasProyecto, id: { corto($0.id) }, nombre: \.nombre)
            let modalidad: ModalidadRecetaProyecto? = try opcion(pedido.modalidad, "modalidad")
            let nueva = RecetaProyecto(id: receta.id, nombre: receta.nombre, modalidad: modalidad ?? receta.modalidad,
                                       indicacion: pedido.texto?.conAlgo ?? receta.indicacion)
            try almacen.actualizarReceta(nueva, alAbrir: receta, en: antes.id)
            return Cambio(nombre: antes.nombre, antes: linea(receta), ahora: linea(nueva))
        case .anadirDocumentos: try almacen.asociarColeccion(try exigir(pedido.documentos, "documentos"), a: antes.id)
        case .quitarDocumentos: try almacen.desasociarColeccion(try exigir(pedido.documentos, "documentos"), de: antes.id)
        case .anadirReceta:
            let modalidad: ModalidadRecetaProyecto? = try opcion(pedido.modalidad, "modalidad")
            let nueva = RecetaProyecto(nombre: try exigir(pedido.nombre, "nombre"), modalidad: modalidad ?? .chat,
                                       indicacion: try exigir(pedido.texto, "texto"))
            try almacen.agregarReceta(nueva, a: antes.id)
            return Cambio(nombre: antes.nombre, ahora: linea(nueva))
        case .quitarReceta:
            let receta = try buscar(pedido.nombre, en: antes.recetasProyecto, id: { corto($0.id) }, nombre: \.nombre)
            try almacen.quitarReceta(receta.id, de: antes.id)
            return Cambio(nombre: antes.nombre, antes: linea(receta))
        case .anadirResultado:
            try almacen.asociarResultado(try exigir(pedido.resultado, "resultado"), tipos: [.receta, .trabajo, .artefacto], a: antes.id)
        case .quitarResultado:
            try almacen.desasociarResultado(try exigir(pedido.resultado, "resultado"), de: antes.id)
        case .archivar:
            guard !antes.archivado else { throw ErrorOrdenApp(mensaje: t("nada-que-cambiar")) }
            try almacen.archivarConfirmado(antes.id)
        case .reactivar:
            try almacen.reactivar(antes.id)
        case .borrar:
            try almacen.borrarConfirmado(antes.id)
            return Cambio(nombre: antes.nombre, antes: campos(antes, nil).antes)
        }
        return campos(antes, almacen.proyecto(id: antes.id))
    }

    /// Pone lo que trae la petición y deja lo demás como está.
    private static func editar(_ proyecto: ProyectoLocal, _ pedido: Pedido, _ almacen: AlmacenProyectos) throws {
        let color: ColorProyecto? = try opcion(pedido.color, "color")
        let motores = ["directo"] + HarnessChat.allCases.map(\.rawValue)
        if let motor = pedido.motor?.conAlgo, !motores.contains(motor) {
            throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.valor", "motor", motores.joined(separator: ", ")))
        }
        let nuevo = proyecto.con {
            if let nombre = pedido.nombre { $0.nombre = nombre }
            if let detalle = pedido.detalle { $0.descripcion = detalle }
            if let texto = pedido.texto { $0.instrucciones = texto }
            if let color { $0.color = color }
            if let modelo = pedido.modelo { $0.preferencias.modelo = modelo.conAlgo }
            if let motor = pedido.motor { $0.preferencias.harness = motor.conAlgo }
            // El perfil es el de su modelo: si el modelo cambia, el de antes ya no vale.
            let usaPerfil = pedido.perfil ?? ($0.preferencias.perfil != nil && pedido.modelo == nil)
            $0.preferencias.perfil = usaPerfil ? $0.preferencias.modelo : nil
        }
        if pedido.perfil == true, nuevo.preferencias.modelo == nil { throw ErrorOrdenApp(mensaje: t("falta", "modelo")) }
        try almacen.guardarEdicion(nuevo, alAbrir: proyecto, campos: ProyectoLocal.ficha + ProyectoLocal.guia)
    }

    /// Lo generado que tiene enlazado, conste como receta, como trabajo o como artefacto.
    private static func resultados(_ proyecto: ProyectoLocal) -> [String] {
        (proyecto.artefactos + proyecto.recetas + proyecto.trabajos).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Al cambiar una receta se enseña solo esa: con todas, la que cambia podría no caber en la aprobación.
    private static func linea(_ receta: RecetaProyecto) -> String {
        "\(receta.nombre) (\(receta.modalidad.titulo)): \(receta.indicacion)"
    }

    private static func campos(_ antes: ProyectoLocal?, _ ahora: ProyectoLocal?) -> Cambio {
        func recetas(_ proyecto: ProyectoLocal?) -> String? {
            proyecto?.recetasProyecto.map(linea).joined(separator: "\n· ")
        }
        func enlazados(_ proyecto: ProyectoLocal?) -> String? { proyecto.map { resultados($0).joined(separator: ", ") } }
        func documentos(_ proyecto: ProyectoLocal?) -> String? { proyecto?.coleccionesDocumentos.joined(separator: ", ") }
        func motor(_ proyecto: ProyectoLocal?) -> String? {
            proyecto?.preferencias.harness.map { NombreMotorProyecto.titulo($0) }
        }
        func chats(_ proyecto: ProyectoLocal?) -> String? { proyecto.map { String($0.conversaciones.count) } }
        func estado(_ proyecto: ProyectoLocal?) -> String? { proyecto.map { t($0.archivado ? "archivado" : "activo") } }
        return diferencias((antes ?? ahora)?.nombre ?? "", [
            ("nombre", antes?.nombre, ahora?.nombre), ("detalle", antes?.descripcion, ahora?.descripcion),
            ("instrucciones", antes?.instrucciones, ahora?.instrucciones),
            ("modelo", antes?.preferencias.modelo, ahora?.preferencias.modelo),
            ("motor", motor(antes), motor(ahora)), ("perfil", antes?.preferencias.perfil, ahora?.preferencias.perfil),
            ("color", antes?.color.titulo, ahora?.color.titulo), ("recetas", recetas(antes), recetas(ahora)),
            ("resultados", enlazados(antes), enlazados(ahora)), ("documentos", documentos(antes), documentos(ahora)),
            ("chats", chats(antes), chats(ahora)), ("estado", estado(antes), estado(ahora)),
        ])
    }
}

// MARK: - Estilos y glosario del Estudio

extension OrdenPersonal {
    static func verEstilos(_ almacenes: AlmacenesPersonales) throws -> Lista {
        let almacen = try almacenes.estilos()
        return Lista(elementos: almacen.estilos.map { estilo in
            Fila(id: corto(estilo.id), nombre: estilo.nombre, texto: estilo.modificadorPrompt.conAlgo,
                 modalidad: estilo.modalidad.rawValue, negativo: estilo.negativo.conAlgo,
                 aspecto: estilo.relacionAspecto?.rawValue, semilla: estilo.semilla,
                 activo: almacen.estiloActivoPorModalidad[estilo.modalidad] == estilo.id)
        })
    }

    static func cambiarEstilos(_ pedido: Pedido, _ almacenes: AlmacenesPersonales) throws -> Cambio {
        let accion: AccionEstilos = try leerAccion(pedido)
        let almacen = try almacenes.estilos()
        let modalidad: ModalidadEstudio? = try opcion(pedido.modalidad == "3d" ? "tresD" : pedido.modalidad, "modalidad")
        let aspecto: RelacionAspectoEstudio? = try opcion(pedido.aspecto, "aspecto")
        /// El de esa modalidad si se dice; sin ella, el que se llame así.
        func estilo() throws -> EstiloEstudio {
            let suyos = modalidad.map { elegida in almacen.estilos.filter { $0.modalidad == elegida } } ?? almacen.estilos
            return try buscar(pedido.cual, en: suyos, id: { corto($0.id) }, nombre: \.nombre)
        }
        switch accion {
        case .crear:
            guard let modalidad else { throw ErrorOrdenApp(mensaje: t("falta", "modalidad")) }
            let nuevo = try almacen.crearEstilo(EstiloEstudio(
                nombre: try exigir(pedido.nombre, "nombre"), modalidad: modalidad, modificadorPrompt: pedido.texto ?? "",
                negativo: pedido.negativo ?? "", relacionAspecto: aspecto,
                modoSemilla: pedido.semilla == nil ? .conservar : .fija, semilla: pedido.semilla)).get()
            return Cambio(nombre: nuevo.nombre, ahora: campos(nil, nuevo).ahora)
        case .editar:
            let antes = try estilo()
            let politica: (modo: ModoSemillaEstilo, valor: Int?) = switch pedido.semilla {
            case nil: (antes.modoSemilla, antes.semilla)
            case let quitada? where quitada < 0: (.conservar, nil)
            case let fija?: (.fija, fija)
            }
            let ahora = try almacen.actualizarEstilo(EstiloEstudio(
                id: antes.id, nombre: pedido.nombre ?? antes.nombre, modalidad: antes.modalidad,
                modificadorPrompt: pedido.texto ?? antes.modificadorPrompt, negativo: pedido.negativo ?? antes.negativo,
                relacionAspecto: pedido.aspecto == nil ? antes.relacionAspecto : aspecto,
                modoSemilla: politica.modo, semilla: politica.valor), alAbrir: antes).get()
            return campos(antes, ahora)
        case .elegir:
            let elegido = try estilo()
            let antes = almacen.estiloActivo(para: elegido.modalidad)?.nombre
            almacen.seleccionarEstilo(id: elegido.id, para: elegido.modalidad)
            if let error = almacen.ultimoError { throw ErrorOrdenApp(mensaje: error) }
            return Cambio(nombre: elegido.modalidad.titulo, antes: antes ?? t("vacio"), ahora: elegido.nombre)
        case .borrar:
            let antes = try estilo()
            guard almacen.borrarEstilo(id: antes.id) else {
                throw ErrorOrdenApp(mensaje: almacen.ultimoError ?? t("sin-guardar"))
            }
            return Cambio(nombre: antes.nombre, antes: campos(antes, nil).antes)
        }
    }

    private static func campos(_ antes: EstiloEstudio?, _ ahora: EstiloEstudio?) -> Cambio {
        diferencias((antes ?? ahora)?.nombre ?? "", [
            ("nombre", antes?.nombre, ahora?.nombre), ("modalidad", antes?.modalidad.titulo, ahora?.modalidad.titulo),
            ("texto", antes?.modificadorPrompt, ahora?.modificadorPrompt), ("negativo", antes?.negativo, ahora?.negativo),
            ("aspecto", antes?.relacionAspecto?.rawValue, ahora?.relacionAspecto?.rawValue),
            ("semilla", antes?.semilla.map(String.init), ahora?.semilla.map(String.init)),
        ])
    }

    static func verGlosario(_ almacenes: AlmacenesPersonales) throws -> Lista {
        Lista(elementos: try almacenes.glosario().terminos.map {
            Fila(id: corto($0.id), nombre: $0.termino, detalle: $0.nota.conAlgo, categoria: $0.categoria.rawValue,
                 ambito: $0.ambito.rawValue, activo: $0.activo)
        })
    }

    static func cambiarGlosario(_ pedido: Pedido, _ almacenes: AlmacenesPersonales) throws -> Cambio {
        let accion: AccionGlosario = try leerAccion(pedido)
        let almacen = try almacenes.glosario()
        let categoria: CategoriaTerminoGlosario? = try opcion(pedido.categoria, "categoria")
        let ambito: AmbitoGlosarioPrompt? = try opcion(pedido.ambito, "ambito")
        func termino() throws -> TerminoGlosarioPrompt {
            try buscar(pedido.cual, en: almacen.terminos, id: { corto($0.id) }, nombre: \.termino)
        }
        switch accion {
        case .anadir:
            let nuevo = try almacen.anadirTermino(TerminoGlosarioPrompt(
                termino: try exigir(pedido.nombre, "nombre"), categoria: categoria ?? .nombrePropio, ambito: ambito ?? .ambas,
                activo: pedido.activo ?? true, nota: pedido.detalle ?? "")).get()
            return Cambio(nombre: nuevo.termino, ahora: campos(nil, nuevo).ahora)
        case .editar:
            let antes = try termino()
            let ahora = try almacen.actualizarTermino(TerminoGlosarioPrompt(
                id: antes.id, termino: pedido.nombre ?? antes.termino, categoria: categoria ?? antes.categoria,
                ambito: ambito ?? antes.ambito, activo: pedido.activo ?? antes.activo, nota: pedido.detalle ?? antes.nota),
                                                      alAbrir: antes).get()
            return campos(antes, ahora)
        case .borrar:
            let antes = try termino()
            guard almacen.borrarTermino(id: antes.id) else {
                throw ErrorOrdenApp(mensaje: almacen.ultimoError ?? t("sin-guardar"))
            }
            return Cambio(nombre: antes.termino, antes: campos(antes, nil).antes)
        }
    }

    private static func campos(_ antes: TerminoGlosarioPrompt?, _ ahora: TerminoGlosarioPrompt?) -> Cambio {
        func estado(_ termino: TerminoGlosarioPrompt?) -> String? { termino.map { t($0.activo ? "en-uso" : "sin-usar") } }
        return diferencias((antes ?? ahora)?.termino ?? "", [
            ("nombre", antes?.termino, ahora?.termino), ("categoria", antes?.categoria.titulo, ahora?.categoria.titulo),
            ("ambito", antes?.ambito.titulo, ahora?.ambito.titulo), ("detalle", antes?.nota, ahora?.nota),
            ("estado", estado(antes), estado(ahora)),
        ])
    }
}

// MARK: - Prompts guardados y memoria

extension OrdenPersonal {
    static func verPrompts(_ almacenes: AlmacenesPersonales) throws -> Lista {
        Lista(elementos: try almacenes.prompts().presets.map {
            Fila(id: corto($0.id), nombre: $0.nombre, texto: $0.instruccion, detalle: $0.ajustes.systemPrompt.conAlgo)
        })
    }

    static func cambiarPrompts(_ pedido: Pedido, _ almacenes: AlmacenesPersonales) throws -> Cambio {
        let accion: AccionPrompts = try leerAccion(pedido)
        let biblioteca = try almacenes.prompts()
        func guardar(_ nombre: String, _ texto: String, _ ajustes: AjustesConversacionChatVLM) throws {
            guard biblioteca.guardar(nombre: nombre, instruccion: texto, ajustes: ajustes) else {
                throw ErrorOrdenApp(mensaje: biblioteca.error ?? t("sin-guardar"))
            }
        }
        func elegido() throws -> PresetChatVLM {
            try buscar(pedido.cual, en: biblioteca.presets, id: { corto($0.id) }, nombre: \.nombre)
        }
        func elegida(_ nombre: String) -> PresetChatVLM? {
            biblioteca.presets.first { $0.nombre.caseInsensitiveCompare(nombre) == .orderedSame }
        }
        switch accion {
        case .guardar:
            let nombre = try exigir(pedido.nombre, "nombre"), texto = try exigir(pedido.texto, "texto")
            guard elegida(nombre) == nil else { throw ErrorOrdenApp(mensaje: t("ya-existe", nombre)) }
            var ajustes = AjustesConversacionChatVLM.predeterminados
            ajustes.systemPrompt = pedido.detalle ?? ""
            try guardar(nombre, texto, ajustes)
            return Cambio(nombre: nombre, ahora: campos(nil, elegida(nombre)).ahora)
        case .editar:
            let antes = try elegido()
            let nombre = pedido.nombre?.conAlgo ?? antes.nombre, texto = pedido.texto?.conAlgo ?? antes.instruccion
            var ajustes = antes.ajustes
            if let sistema = pedido.detalle { ajustes.systemPrompt = sistema }
            guard biblioteca.cambiar(PresetChatVLM(id: antes.id, nombre: nombre, instruccion: texto, ajustes: ajustes)) else {
                throw ErrorOrdenApp(mensaje: biblioteca.error ?? t("sin-guardar"))
            }
            return campos(antes, elegida(nombre))
        case .borrar:
            let antes = try elegido()
            guard biblioteca.borrar(antes.id) else { throw ErrorOrdenApp(mensaje: biblioteca.error ?? t("sin-guardar")) }
            return Cambio(nombre: antes.nombre, antes: campos(antes, nil).antes)
        }
    }

    private static func campos(_ antes: PresetChatVLM?, _ ahora: PresetChatVLM?) -> Cambio {
        diferencias((antes ?? ahora)?.nombre ?? "", [
            ("nombre", antes?.nombre, ahora?.nombre), ("texto", antes?.instruccion, ahora?.instruccion),
            ("instrucciones", antes?.ajustes.systemPrompt, ahora?.ajustes.systemPrompt),
        ])
    }

    static func verMemoria(_ almacenes: AlmacenesPersonales) throws -> Lista {
        Lista(elementos: try almacenes.memoria().hechos.map {
            Fila(id: corto($0.id), texto: $0.texto, origen: $0.origen?.conversacionTitulo,
                 fecha: dia($0.creado))
        })
    }

    static func cambiarMemoria(_ pedido: Pedido, _ almacenes: AlmacenesPersonales) throws -> Cambio {
        let accion: AccionMemoria = try leerAccion(pedido)
        let almacen = try almacenes.memoria()
        func comprobar(_ hecho: Bool) throws {
            guard hecho else { throw ErrorOrdenApp(mensaje: almacen.error ?? t("sin-guardar")) }
        }
        func dato() throws -> HechoAsistente {
            try buscar(pedido.cual, en: almacen.hechos, id: { corto($0.id) }, nombre: \.texto)
        }
        let nombre = t("memoria")
        switch accion {
        case .recordar:
            let texto = try exigir(pedido.texto, "texto")
            guard !almacen.hechos.contains(where: { ValidacionAliasModelo.clave($0.texto) == ValidacionAliasModelo.clave(texto) })
            else { throw ErrorOrdenApp(mensaje: t("ya-existe", texto)) }
            try comprobar(almacen.recordar(texto, origen: nil))
            return Cambio(nombre: nombre, ahora: texto)
        case .corregir:
            let antes = try dato(), texto = try exigir(pedido.texto, "texto")
            try comprobar(almacen.editarHecho(antes.id, texto: texto, alAbrir: antes.texto))
            return Cambio(nombre: nombre, antes: antes.texto, ahora: texto)
        case .olvidar:
            let antes = try dato()
            try comprobar(almacen.borrarHecho(antes.id))
            return Cambio(nombre: nombre, antes: antes.texto)
        case .olvidarTodo:
            var antes = almacen.hechos.map { "· " + $0.texto }
            if almacen.hayCopiasApartadas { antes.append(t("copias-apartadas")) }
            guard !antes.isEmpty else { throw ErrorOrdenApp(mensaje: t("nada-que-cambiar")) }
            try comprobar(almacen.borrarMemoria())
            return Cambio(nombre: nombre, antes: antes.joined(separator: "\n"))
        }
    }
}

private extension String {
    /// `nil` si no dice nada: un campo vacío no se enseña.
    var conAlgo: String? {
        let limpio = trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.isEmpty ? nil : limpio
    }
}

private extension ProyectoLocal {
    func con(_ cambio: (inout ProyectoLocal) -> Void) -> ProyectoLocal {
        var copia = self
        cambio(&copia)
        return copia
    }
}
