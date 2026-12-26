import Foundation
import GestorModelosCore

/// Lo que Brida sabe de un modelo y qué se puede hacer con cada cosa: sus motores, quién lo usa, qué le falta, qué se dice de él, sus medidas, lo
/// aprendido al usarlo y sus fallos con lo que los arregló. De lo que falta dice por qué falta.
enum PresentacionHechosModelo {
    enum Grupo: CaseIterable {
        case motores, modelos, loUsan, usa, mejoras, hallazgos, medidas, ajustes, historial, generaciones
        case componentes, archivos

        var clave: String {
            switch self {
            case .motores: "ficha.mapa.motores"
            case .modelos: "ficha.mapa.modelos"
            case .generaciones: "ficha.mapa.generaciones"
            case .componentes: "ficha.mapa.componentes"
            case .archivos: "ficha.mapa.archivos"
            case .loUsan: "ficha.hechos.lo-usan"
            case .usa: "ficha.hechos.usa"
            case .mejoras: "ficha.hechos.mejoras"
            case .hallazgos: "ficha.hechos.hallazgos"
            case .medidas: "ficha.hechos.medidas"
            case .ajustes: "ficha.hechos.ajustes"
            case .historial: "ficha.hechos.historial"
            }
        }

        var icono: IconoBrida {
            switch self {
            case .motores: .motores
            case .modelos, .usa: .inventario
            case .loUsan: .harnesses
            case .mejoras: .desactualizado
            case .hallazgos: .guardadosX
            case .medidas: .rendimiento
            case .ajustes: .contextoYAjustes
            case .historial: .actividad
            case .generaciones: .galeriaGeneraciones
            case .componentes: .anadirElemento
            case .archivos: .almacenamiento
            }
        }

        /// Para qué se usa el modelo y qué se ha visto al usarlo; lo demás es con qué funciona.
        var esDeUso: Bool {
            switch self {
            case .loUsan, .usa, .modelos, .hallazgos, .historial, .ajustes, .generaciones: true
            case .motores, .mejoras, .medidas, .componentes, .archivos: false
            }
        }
    }

    /// Lo que merece verse antes de leer.
    enum Marca { case activo, pendiente, fallo }

    enum Accion: Equatable {
        case abrirFicha, fichaHF(repo: String), fichaMotor(String), mostrarArchivo(String), medir, actividad
        /// `usar`: además de instalarlo, pasa a ser el motor del modelo; el que ya es el elegido solo se instala.
        case usarMotor(String), instalarMotor(String, usar: Bool), actualizar, comprobar, memoria, enSuFicha
        case programa, descargas, almacenamiento, motores
        case conectar, seccionX, explorador, publicacion(URL)
        /// La clase de la mejora; solo `descargarMejora` trae algo de Internet, y antes dice cuánto.
        case activarMejora(String), descargarMejora(String), quitarMejora(String), cancelarMejora(String)

        var clave: String {
            switch self {
            case .abrirFicha, .enSuFicha: "ficha.hechos.ver"
            case .memoria: "ficha.mapa.memoria"
            case .usarMotor: "ficha.mapa.usar-motor"
            case let .instalarMotor(_, usar): usar ? "ficha.mapa.instalar-motor" : "ficha.mapa.instalar"
            case .actualizar: "ficha.mapa.actualizar"
            case .comprobar: "ficha.mapa.comprobar"
            case .explorador: "ficha.modelo.abrir-explorador"
            case .programa: "ficha.mapa.programa"
            case .descargas: "ficha.mapa.descargas"
            case .almacenamiento: "ficha.mapa.almacenamiento"
            case .motores: "ficha.mapa.ver-motores"
            case .fichaHF: "ficha.hechos.ver-repositorio"
            case .fichaMotor: "ficha.hechos.ver-motor"
            case .mostrarArchivo: "ficha.hechos.mostrar-archivo"
            case .medir: "ficha.hechos.medir"
            case .actividad: "ficha.hechos.ver-actividad"
            case .conectar: "ficha.hechos.conectar"
            case .seccionX: "ficha.hechos.abrir-x"
            case .publicacion: "ficha.hechos.ver-publicacion"
            case .activarMejora: "ficha.mejora.activar"
            case .descargarMejora: "ficha.mejora.descargar"
            case .quitarMejora: "ficha.mejora.quitar"
            case .cancelarMejora: "ficha.mejora.no-activar"
            }
        }

        /// Prepara un cambio en el propio modelo: solo puede haber uno a la vez.
        var cambiaElModelo: Bool {
            switch self {
            case .usarMotor, .instalarMotor, .actualizar, .activarMejora, .descargarMejora, .quitarMejora, .cancelarMejora: true
            default: false
            }
        }
    }

    /// Lo que se dice cuando no hay: que no se sabe todavía o que se ha mirado y no hay ninguno.
    static func claveAusente(_ relacion: RelacionGrafoConsulta) -> String? {
        guard relacion.sentido == "saliente" else { return nil }
        switch (relacion.tipo, relacion.estado) {
        case ("motor_compatible", "desconocido"): return "ficha.mapa.sin-motor"
        case ("harness", "desconocido"): return "ficha.hechos.sin-uso"
        case ("mejora", "desconocido"): return claveSinComprobar(relacion.nodo.datos?.motivo)
        case ("mejora", "ninguno"): return "ficha.hechos.ninguna-mejora"
        case ("hallazgo", "desconocido"): return "ficha.hechos.sin-hallazgos"
        case ("hallazgo", "ninguno"): return "ficha.hechos.ningun-hallazgo"
        case ("medida", "desconocido"): return "ficha.hechos.sin-medidas"
        case ("ajuste", "desconocido"): return "ficha.hechos.sin-ajustes"
        default: return nil
        }
    }

    /// Por qué no se sabe si al modelo le falta algo: lo que dijo la última comprobación, si la hubo.
    private static func claveSinComprobar(_ motivo: String?) -> String {
        switch motivo {
        case nil, "nunca": "ficha.hechos.sin-mejoras"
        case let motivo? where ["desconocido", "caducada", "otra_version", "sin_origen", "retirado", "requiere_cuenta", "ausente"]
            .contains(motivo): "ficha.mapa.sin-comprobar.\(motivo)"
        default: "ficha.mapa.sin-comprobar.error"
        }
    }

    /// La última comprobación no vale para decir que no le falta nada.
    static func sinComprobar(_ relacion: RelacionGrafoConsulta) -> Bool {
        relacion.tipo == "mejora" && relacion.sentido == "saliente" && relacion.estado == "desconocido"
    }

    /// El modelo no tiene todos sus archivos: eso sí se sabe, y hay que arreglarlo.
    static func faltanArchivos(_ relacion: RelacionGrafoConsulta) -> Bool {
        sinComprobar(relacion) && relacion.nodo.datos?.motivo == "ausente"
    }

    /// Lo que cambió Brida sola por el uso, que la ficha del modelo ya enseña con su botón de deshacer.
    static func esAprendidoDelUso(_ relacion: RelacionGrafoConsulta) -> Bool {
        relacion.tipo == "ajuste" && relacion.nodo.datos?.motivo != nil
    }

    /// `nil`: la relación no es un hecho comprobado y va con las demás relaciones.
    static func grupo(_ relacion: RelacionGrafoConsulta) -> Grupo? {
        guard relacion.estado == "verificado" || claveAusente(relacion) != nil else { return nil }
        let saliente = relacion.sentido == "saliente"
        switch relacion.tipo {
        case _ where !saliente && relacion.nodo.tipo == "modelo": return relacion.tipo == "harness" ? .usa : .modelos
        case "motor_compatible" where saliente: return .motores
        case "generacion" where saliente: return .generaciones
        case "extra" where saliente: return .componentes
        case "archivo" where saliente, "almacenamiento" where saliente: return .archivos
        case "harness": return saliente ? .loUsan : .usa
        case "mejora" where saliente: return .mejoras
        case "hallazgo" where saliente: return .hallazgos
        case "medida" where saliente: return .medidas
        case "ajuste" where saliente: return .ajustes
        case "incidencia" where saliente, "reparacion" where saliente: return .historial
        default: return nil
        }
    }

    static func grupos(_ relaciones: [RelacionGrafoConsulta]) -> [(grupo: Grupo, filas: [RelacionGrafoConsulta])] {
        let porGrupo = Dictionary(grouping: relaciones, by: grupo)
        return Grupo.allCases.compactMap { grupo in
            guard let filas = porGrupo[grupo] else { return nil }
            return (grupo, ordenadas(filas, grupo))
        }
    }

    /// Lo que importa ahora, primero: el motor y los programas en uso, lo que sigue sin arreglar, lo último.
    private static func ordenadas(_ filas: [RelacionGrafoConsulta], _ grupo: Grupo) -> [RelacionGrafoConsulta] {
        func peso(_ r: RelacionGrafoConsulta) -> Int {
            switch grupo {
            case .motores: r.datos?.elegido == true || r.datos?.enUso == true ? 0
                : r.datos?.bloqueo != nil ? 3 : r.datos?.instalado == false ? 2 : 1
            case .loUsan, .usa: r.datos?.enUso == true ? 0 : r.datos?.conectado == true ? 1 : 2
            case .historial: r.nodo.datos?.resuelta == false ? 0 : 1
            case .archivos: r.tipo == "almacenamiento" ? 0 : 1
            case .mejoras: r.estado == "ninguno" ? 3 : r.nodo.datos?.aplicada == true ? 2 : claveAusente(r) != nil ? 1 : 0
            default: 0
            }
        }
        func desempate(_ r: RelacionGrafoConsulta) -> String {
            r.datos?.ultima ?? ([.historial, .generaciones, .hallazgos].contains(grupo) ? r.nodo.datos?.fecha : nil) ?? ""
        }
        return filas.enumerated().sorted { a, b in
            let (x, y) = (peso(a.element), peso(b.element))
            if x != y { return x < y }
            let (m, n) = (desempate(a.element), desempate(b.element))
            return m == n ? a.offset < b.offset : m > n
        }.map(\.element)
    }

    static func esMotorElegido(_ relacion: RelacionGrafoConsulta) -> Bool {
        relacion.tipo == "motor_compatible" && relacion.sentido == "saliente" && relacion.datos?.elegido == true
    }

    /// El motor elegido no puede servir el modelo: falta instalarlo, está bloqueado o ha tenido que arrancar otro.
    static func motorSinListo(_ relacion: RelacionGrafoConsulta) -> Bool {
        esMotorElegido(relacion)
            && (relacion.datos?.instalado == false || relacion.datos?.bloqueo != nil || relacion.datos?.enUso == false)
    }

    static func marca(_ relacion: RelacionGrafoConsulta) -> Marca? {
        switch relacion.tipo {
        case "motor_compatible" where motorSinListo(relacion): .fallo
        case "mejora" where relacion.nodo.datos?.aplicada == true: .activo
        case "mejora" where faltanArchivos(relacion): .fallo
        case "motor_compatible" where relacion.datos?.elegido == true || relacion.datos?.enUso == true,
             "harness" where relacion.datos?.enUso == true: .activo
        case "mejora" where claveAusente(relacion) == nil: .pendiente
        case "incidencia" where relacion.nodo.datos?.resuelta == false: .fallo
        default: nil
        }
    }

    /// La ficha del otro extremo, para seguir recorriendo el grafo. Una medida o un fallo no tienen más que contar.
    static func ficha(_ relacion: RelacionGrafoConsulta, titulo: String) -> IdFichaUniversal? {
        guard claveAusente(relacion) == nil else { return nil }
        let id = relacion.nodo.id, resto = id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        let ficha: IdFichaUniversal? = switch relacion.nodo.tipo {
        case "motor": IdFichaUniversal(tipo: .motor, referencia: resto, titulo: titulo)
        case "generacion": IdFichaUniversal(tipo: .generacion, referencia: resto, titulo: titulo,
                                             pestanaGaleria: relacion.nodo.etiqueta.flatMap { PestanaGaleria.deTipoDeReferencia($0)?.rawValue })
        case "modelo", "harness", "almacenamiento", "extra": IdFichaUniversal(tipo: .grafo, referencia: id, titulo: titulo)
        default: nil
        }
        return ficha?.valido == true ? ficha : nil
    }

    static func titulo(_ relacion: RelacionGrafoConsulta, locale: Locale = IdiomaApp.localeActiva) -> String {
        if let ausente = claveAusente(relacion) { return TextosZona02a.t(ausente, locale: locale) }
        let nodo = relacion.nodo
        let etiqueta = PresentacionGrafoFicha.etiquetaNodo(
            nodo.etiqueta, id: nodo.id, reserva: TextosZona02a.t("ficha.grafo.entidad", locale: locale))
        switch relacion.tipo {
        case "harness" where relacion.sentido == "saliente":
            // De los que conecta la app, el backend solo conoce el identificador.
            return nodo.etiqueta.flatMap { CatalogoHarnesses.buscar(id: $0)?.nombre } ?? etiqueta
        case "ajuste" where esAprendidoDelUso(relacion): return nodo.datos?.motivo ?? etiqueta
        case "mejora":
            switch nodo.datos?.clase {
            case "vision": return TextosZona02a.t("ficha.hechos.vision", locale: locale)
            case "borrador": return TextosZona02a.t("ficha.hechos.borrador", locale: locale)
            case "actualizacion": return TextosZona02a.t("ficha.mapa.version-nueva", locale: locale)
            default: return TextosZona02a.t("ficha.hechos.acelerador", nodo.datos?.archivo ?? etiqueta, locale: locale)
            }
        case "generacion" where relacion.sentido == "saliente":
            let clave = switch nodo.etiqueta {
            case "imagen": "022"
            case "video": "023"
            case "musica", "audio_musica": "024"
            case "3d", "modelo_3d": "025"
            case "voz", "audio_voz", "audio", "sfx": "047"
            default: "046"
            }
            return TextosZona02a.t("zona02a.fichaentidaduniversalswift.\(clave)", locale: locale)
        case "medida": return "\(etiqueta) · \(prueba(nodo.datos?.prueba, locale: locale))"
        case "incidencia":
            return TextosZona02a.t("ficha.hechos.fallo", operacion(nodo.datos?.operacion, locale: locale), locale: locale)
        case "reparacion":
            return TextosZona02a.t("ficha.hechos.arreglo", operacion(nodo.datos?.operacion, locale: locale), locale: locale)
        default: return etiqueta
        }
    }

    static func detalle(_ relacion: RelacionGrafoConsulta, locale: Locale = IdiomaApp.localeActiva) -> String {
        func t(_ clave: String, _ valor: String? = nil) -> String {
            valor.map { TextosZona02a.t(clave, $0, locale: locale) } ?? TextosZona02a.t(clave, locale: locale)
        }
        let datos = relacion.nodo.datos
        let gib = { (valor: Double?) in valor.map { FormatoNumeros.gib($0, locale: locale) } }
        let fecha = datos?.fecha.map { FormatoNumeros.fecha(texto: $0, locale: locale) }
        if claveAusente(relacion) != nil {
            // Con estos motivos la comprobación sí terminó; con los demás solo se intentó.
            let termino = !sinComprobar(relacion) || ["caducada", "otra_version"].contains(datos?.motivo)
            return fecha.map { t(termino ? "ficha.hechos.comprobado" : "ficha.mapa.ultimo-intento", $0) } ?? ""
        }
        let partes: [String?]
        switch relacion.tipo {
        case "harness":
            let uso = relacion.datos
            partes = [
                uso?.enUso == true ? t("ficha.hechos.en-uso") : nil,
                uso?.conectado == true ? t("ficha.hechos.conectado") : nil,
                uso?.peticiones.flatMap { $0 > 0 ? t("ficha.hechos.peticiones", FormatoNumeros.entero($0, locale: locale)) : nil },
                uso?.ultima.map { t("ficha.hechos.ultima", FormatoNumeros.fecha(texto: $0, locale: locale)) }
            ]
        case "motor_compatible" where relacion.sentido == "entrante":
            partes = [
                relacion.datos?.elegido.map { t($0 ? "ficha.mapa.usa-este-motor" : "ficha.mapa.puede-usarlo") },
                relacion.datos?.tokS.map { FormatoNumeros.tokS($0, locale: locale) }
            ]
        case "motor_compatible":
            let motor = relacion.datos
            let uso: String? = if let causa = motor?.causaRespaldo {
                t("ficha.mapa.respaldo", t("ficha.mapa.respaldo.\(causasRespaldo.contains(causa) ? causa : "manual")"))
            } else if motor?.elegido == true, motor?.enUso == false {
                t("ficha.mapa.motor-elegido-parado")
            } else if motorSinListo(relacion) {
                t("ficha.mapa.motor-elegido")
            } else if motor?.enUso == true || motor?.elegido == true {
                t("ficha.mapa.motor-actual")
            } else { nil }
            let bloqueo = motor?.bloqueo.map { causa in
                causasBloqueo.contains(motor?.causaBloqueo ?? "") ? t("ficha.mapa.bloqueo.\(motor?.causaBloqueo ?? "")")
                    : "\(t("ficha.mapa.motor-bloqueado")): \(causa)"
            }
            partes = [
                uso,
                motor?.instalado == false
                    ? t(motor?.instalable == true ? "ficha.mapa.motor-sin-instalar" : "ficha.mapa.motor-no-instalable") : nil,
                bloqueo,
                motor?.tokS.map { FormatoNumeros.tokS($0, locale: locale) }
            ]
        case "archivo", "extra": partes = [relacion.nodo.bytes.map { FormatoNumeros.bytes($0, locale: locale) }]
        case "almacenamiento": partes = [t("ficha.mapa.donde-esta")]
        case "mejora" where datos?.clase == "actualizacion":
            partes = [fecha.map { t("ficha.mapa.publicada", $0) }]
        case "mejora" where datos?.aplicada == true: partes = velocidad(datos, locale: locale)
        case "mejora" where datos?.enEspera == true: partes = [t("ficha.mejora.en-espera")]
        case "mejora":
            let vision = datos?.clase == "vision", borrador = datos?.clase == "borrador"
            partes = [
                vision ? t("ficha.hechos.vision-ayuda") : borrador ? t("ficha.hechos.borrador-ayuda") : t("ficha.hechos.acelerador-ayuda"),
                datos?.enDisco == true ? t("ficha.hechos.en-disco") : datos?.bytes.map { FormatoNumeros.bytes($0, locale: locale) },
                datos?.otroMotor == true ? t("ficha.mejora.otro-motor") : nil
            ]
        case "medida":
            partes = [
                datos?.tokS.map { FormatoNumeros.tokS($0, locale: locale) },
                datos?.ttftS.map { t("ficha.hechos.primera-respuesta", FormatoNumeros.segundos($0, locale: locale)) },
                datos?.contexto.map { t("ficha.hechos.contexto", FormatoNumeros.contexto($0, locale: locale)) },
                fecha
            ]
        case "hallazgo":
            partes = [   // el texto va al final: es lo único que se puede cortar
                fecha, t(datos?.guardado == true ? "ficha.hechos.hallazgo-guardado" : "ficha.hechos.hallazgo-recogido"),
                datos?.texto
            ]
        case "incidencia":
            partes = [datos?.resuelta.map { t($0 ? "ficha.mapa.fallo-resuelto" : "ficha.mapa.fallo-pendiente") }, fecha]
        case "ajuste" where esAprendidoDelUso(relacion): partes = [datos?.medida, fecha]
        case "ajuste":
            partes = [
                gib(datos?.baseGib).map { t("ficha.hechos.base", $0) },
                gib(datos?.kvKibPorToken.map { $0 * 8192 / 1_048_576 }).map { t("ficha.hechos.por-contexto", $0) },
                gib(datos?.picoGib).map { t("ficha.hechos.pico", $0) },
                fecha
            ]
        default: partes = [fecha]
        }
        return partes.compactMap { $0 }.joined(separator: " · ")
    }

    /// `nil`: no hay nada que hacer; lo que falta ya dice en su frase cuándo se sabrá.
    static func accion(_ relacion: RelacionGrafoConsulta) -> Accion? {
        switch relacion.tipo {
        case _ where relacion.sentido == "entrante": return .abrirFicha
        case "motor_compatible" where claveAusente(relacion) != nil: return .motores
        case "motor_compatible":
            guard let motor = relacion.nodo.id.split(separator: ":", maxSplits: 1).last.map(String.init) else { return nil }
            let datos = relacion.datos
            if datos?.instalado == false, datos?.instalable == true {
                return .instalarMotor(motor, usar: datos?.elegido != true)
            }
            // Sin saber si está (su disco no responde) o si Brida lo puede instalar, su ficha explica qué pasa.
            return datos?.instalado == true && datos?.elegido == false && datos?.enUso != true ? .usarMotor(motor) : .fichaMotor(motor)
        case "generacion": return .abrirFicha
        case "almacenamiento": return .almacenamiento
        case "harness" where claveAusente(relacion) != nil: return .conectar
        case "hallazgo" where claveAusente(relacion) != nil: return .seccionX
        case "hallazgo":
            return EnlacesBrida.seguro(relacion.nodo.accion?.url, hosts: ["x.com"]).map(Accion.publicacion)
        case "harness": return .programa
        case "medida": return .medir
        case "ajuste" where claveAusente(relacion) == nil: return esAprendidoDelUso(relacion) ? .enSuFicha : .memoria
        case "incidencia" where relacion.nodo.datos?.resuelta == false:
            switch relacion.nodo.datos?.operacion {
            // Solo si sigue habiendo una versión que aplicar: repetirla sin ella acabaría en otro fallo.
            case "actualizacion_modelo": return relacion.nodo.accion?.tipo == "actualizar" ? .actualizar : .actividad
            case "benchmark": return .medir
            case "descarga": return .descargas
            default: return .actividad
            }
        case "incidencia", "reparacion": return .actividad
        case "mejora", "archivo", "extra":
            let accion = relacion.nodo.accion
            switch accion?.tipo {
            case "cambiar_mejora":
                guard let clase = accion?.clase else { return nil }
                if accion?.activar == true { return relacion.nodo.datos?.enDisco == true ? .activarMejora(clase) : .descargarMejora(clase) }
                return relacion.nodo.datos?.enEspera == true ? .cancelarMejora(clase) : .quitarMejora(clase)
            case "actualizar": return .actualizar
            case "comprobar": return .comprobar
            case "buscar_origen": return .explorador
            case "ficha_hf": return accion?.repo.map { .fichaHF(repo: $0) }
            case "ficha_motor": return accion?.motor.map(Accion.fichaMotor)
            case "mostrar_archivo": return accion?.ruta.map(Accion.mostrarArchivo)
            default: return nil
            }
        default: return nil
        }
    }

    /// Lo que ha cambiado al activarla, y que sale de una prueba corta y de cuándo: con otro texto la mejora puede ser otra.
    /// Lo que no se pudo medir se dice; si va más lento, también.
    private static func velocidad(_ datos: NodoGrafoConsulta.Datos?, locale: Locale) -> [String?] {
        let (antes, ahora) = (datos?.antesTokS, datos?.ahoraTokS)
        let activada = TextosZona02a.t("ficha.mejora.activada", locale: locale)
        guard antes != nil || ahora != nil else { return [activada, TextosZona02a.t("ficha.mejora.sin-medir", locale: locale)] }
        func cifra(_ valor: Double?) -> String {
            valor.map { FormatoNumeros.tokS($0, locale: locale) } ?? TextosZona02a.t("ficha.mejora.sin-medir-corto", locale: locale)
        }
        let masLento = antes.flatMap { a in ahora.map { $0 < a * 0.95 } } ?? false
        return [activada, TextosZona02a.t("ficha.mejora.antes-y-ahora", cifra(antes), cifra(ahora), locale: locale),
                masLento ? TextosZona02a.t("ficha.mejora.mas-lento", locale: locale) : nil,
                (datos?.fecha).map {   // el día basta
                    TextosZona02a.t("ficha.mejora.prueba-corta", FormatoNumeros.fecha(texto: String($0.prefix(10)), locale: locale), locale: locale)
                } ?? TextosZona02a.t("ficha.mejora.prueba-corta-sin-fecha", locale: locale)]
    }

    private static let causasRespaldo: Set = [
        "motor_no_cabe", "motor_no_responde", "motor_no_arranca", "vigilante_reinicios", "manual"
    ]
    private static let causasBloqueo: Set = ["fabricante", "sintomas", "sin_probar", "sin_respuesta"]

    private static func prueba(_ tipo: String?, locale: Locale) -> String {
        switch tipo {
        case "benchmark": TextosZona02a.t("zona02a.fichamodeloswift.073", locale: locale)
        case "uso-real-derivado": TextosZona02a.t("zona02a.fichamodeloswift.084", locale: locale)
        default: TextosZona02a.t("ficha.hechos.otra-medida", locale: locale)
        }
    }

    private static func operacion(_ tipo: String?, locale: Locale) -> String {
        let clave = switch tipo {
        case "actualizacion_modelo": "ficha.hechos.op-actualizacion"
        case "gestion_modelo": "ficha.hechos.op-archivos"
        case "descarga": "ficha.hechos.op-descarga"
        case "benchmark": "ficha.hechos.op-medida"
        case "prueba", "verificacion": "ficha.hechos.op-comprobacion"
        case "generacion": "ficha.hechos.op-generacion"
        default: "ficha.hechos.op-otra"
        }
        return TextosZona02a.t(clave, locale: locale)
    }
}
