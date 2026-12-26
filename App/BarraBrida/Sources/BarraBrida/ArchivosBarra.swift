//
//  ArchivosBarra.swift — los archivos de estado que el menú ya lee
//
//  Descargas, vigilante, detectados, cuentas y disco
//  son archivos del gestor. Se leen completos y se convierten a los modelos del
//  panel; un archivo ausente deja la sección vacía, nunca rompe la pasada.
//

import Foundation
import GestorModelosCore

public enum ArchivosBarra {
    /// Con qué contexto cargó Brida cada modelo, desde cuándo y cuánta memoria le reservó (`cargas.json`). Lo de un proceso que ya no está
    /// no cuenta, ni las pruebas, como en el backend.
    static func cargas(_ rutas: RutasBarra, procesos: any ProcesosBarra) -> [String: (contexto: Int?, desde: Date?, reservadoGib: Double?)] {
        let raiz = JSONBarra.leer(rutas.estado("cargas.json")) as? [String: Any]
        return (raiz?["cargas"] as? [String: Any] ?? [:]).compactMapValues { valor in
            guard let carga = valor as? [String: Any], carga["prueba"] == nil,
                  let pid = JSONBarra.entero(carga["pid"]), let inicio = JSONBarra.entero64(carga["inicio"]),
                  procesos.inicio(Int32(truncatingIfNeeded: pid)) == inicio else { return nil }
            return (JSONBarra.entero(JSONBarra.objeto(carga["configuracion"])?["contexto"]), JSONBarra.fecha(carga["desde"]),
                    JSONBarra.doble(carga["gib"]))
        }
    }

    /// Los procesos de los modelos que cargó Brida y siguen vivos, también los que aún no contestan y las pruebas.
    static func pidsDeCargas(_ rutas: RutasBarra, procesos: any ProcesosBarra) -> [Int32] {
        let raiz = JSONBarra.leer(rutas.estado("cargas.json")) as? [String: Any]
        return (raiz?["cargas"] as? [String: Any] ?? [:]).values.compactMap { valor in
            guard let carga = valor as? [String: Any], let pid = JSONBarra.entero(carga["pid"]).map({ Int32(truncatingIfNeeded: $0) }),
                  let inicio = JSONBarra.entero64(carga["inicio"]), procesos.inicio(pid) == inicio else { return nil }
            return pid
        }
    }

    public static func descargas(_ rutas: RutasBarra) -> [DescargaBarra] {
        guard let raiz = JSONBarra.leer(rutas.estado("descargas.json")) else { return [] }
        let frases = FrasesServicio.de(control: rutas.control)
        let filas = JSONBarra.listaObjetos(raiz)
            ?? JSONBarra.listaObjetos((raiz as? [String: Any])?["trabajos"])
            ?? []
        return filas.compactMap { d in
            guard let id = JSONBarra.texto(d["id"]),
                  let estado = JSONBarra.texto(d["estado"]) else { return nil }
            let resumen = d["resumen"] as? [String: Any]
            let entrada = d["entrada"] as? [String: Any]
            let plan = d["plan"] as? [String: Any]
            let que = JSONBarra.texto(resumen?["que"])
                ?? JSONBarra.texto(entrada?["repo"])
                ?? "modelo"
            let archivo = JSONBarra.texto(entrada?["archivo"])
                ?? JSONBarra.texto(plan?["archivo"])
                ?? ((plan?["plan"] as? [String: Any])?["archivos"] as? [Any])?.first as? String
            let destino = JSONBarra.texto(plan?["destino"]) ?? JSONBarra.texto(resumen?["destino"])
            let carpeta = JSONBarra.texto((plan?["clasificacion"] as? [String: Any])?["carpeta_comfyui"])
            return DescargaBarra(
                id: id,
                que: que,
                mensaje: JSONBarra.texto(d["mensaje"]).map { frases.t($0) },
                estado: estado,
                bytesTotal: JSONBarra.entero64(d["bytes_total"]),
                bytesHechos: JSONBarra.entero64(d["bytes_hechos"]),
                destino: destino,
                archivo: archivo,
                carpeta: carpeta,
                origen: JSONBarra.texto(entrada?["origen"]),
                creado: JSONBarra.fecha(d["creado"]),
                actualizado: JSONBarra.fecha(d["actualizado"]),
                pausable: JSONBarra.booleano(d["pausable"]) ?? (estado == "descargando"),
                motivoNoPausable: JSONBarra.texto(d["motivo_no_pausable"]).map { frases.t($0) }
            )
        }
    }

    public static func vigilante(_ rutas: RutasBarra, procesos: any ProcesosBarra)
        -> (avisos: [AvisoBarra], historial: [AvisoBarra], sueltos: [SueltoBarra], ultima: Date?) {
        guard let d = JSONBarra.leer(rutas.estado("vigilante.json")) as? [String: Any] else {
            return ([], [], [], nil)
        }
        let frases = FrasesServicio.de(control: rutas.control)
        let avisos = avisos(de: d["avisos"] as? [String: Any] ?? [:], frases)
        let historial = historial(de: d["historial_avisos"] as? [Any], frases)
        let sueltos = (d["sueltos"] as? [Any] ?? []).compactMap { valor -> SueltoBarra? in
            guard let s = valor as? [String: Any],
                  let pid = JSONBarra.entero(s["pid"]), pid > 0 else { return nil }
            let pid32 = Int32(pid)
            if let inicio = JSONBarra.entero64(s["inicio"]) {
                guard procesos.inicio(pid32) == inicio else { return nil }
            } else if !procesos.vivo(pid32) {
                return nil
            }
            let puertos = (s["puertos"] as? [Any] ?? []).compactMap { JSONBarra.entero($0) }
            return SueltoBarra(pid: pid32, ramGib: JSONBarra.doble(s["ram_gib"]),
                               orden: JSONBarra.texto(s["orden"]) ?? TextosZona02e.t("barra.archivos-barra.proceso"), puertos: puertos)
        }
        return (avisos, historial, sueltos, JSONBarra.fecha(d["ultima"]))
    }

    /// Avisos de un archivo de vigilante ya capturado (solo para el estado de
    /// evidencia). La app normal los lee del archivo vivo.
    public static func avisos(_ url: URL) -> [AvisoBarra] {
        guard let d = JSONBarra.leer(url) as? [String: Any] else { return [] }
        return avisos(de: d["avisos"] as? [String: Any] ?? [:])
    }

    /// La actividad reciente del mismo archivo, para el modo de captura.
    public static func historialAvisos(_ url: URL) -> [AvisoBarra] {
        guard let d = JSONBarra.leer(url) as? [String: Any] else { return [] }
        return historial(de: d["historial_avisos"] as? [Any])
    }

    /// Solo los avisos que el menú vivo muestra en el bloque ⚠: `aviso` y `error`.
    static func avisos(de crudo: [String: Any], _ frases: FrasesServicio = .compartidas) -> [AvisoBarra] {
        crudo.compactMap { clave, valor -> AvisoBarra? in
            guard let datos = valor as? [String: Any],
                  let texto = JSONBarra.texto(datos["texto"]), !texto.isEmpty,
                  ["aviso", "error"].contains(JSONBarra.texto(datos["severidad"]) ?? "") else { return nil }
            return AvisoBarra(id: clave, texto: frases.t(texto),
                              severidad: JSONBarra.texto(datos["severidad"]),
                              fecha: JSONBarra.fecha(datos["desde"]),
                              accion: JSONBarra.texto(datos["accion"]),
                              volumen: volumenNombrado(texto))
        }.sorted { izquierda, derecha in
            let f1 = izquierda.fecha?.timeIntervalSince1970 ?? 0
            let f2 = derecha.fecha?.timeIntervalSince1970 ?? 0
            return f1 == f2 ? izquierda.id < derecha.id : f1 > f2
        }
    }

    /// Los `info` que el vigilante guarda para «Actividad reciente», como el menú: los 10 últimos.
    static func historial(de lista: [Any]?, _ frases: FrasesServicio = .compartidas) -> [AvisoBarra] {
        let avisos = (lista ?? []).enumerated().compactMap { indice, valor -> AvisoBarra? in
            guard let datos = valor as? [String: Any],
                  let texto = JSONBarra.texto(datos["texto"]), !texto.isEmpty else { return nil }
            let id = JSONBarra.texto(datos["id"]) ?? "historial:\(indice)"
            return AvisoBarra(id: id, texto: frases.t(texto),
                              severidad: JSONBarra.texto(datos["severidad"]),
                              fecha: JSONBarra.fecha(datos["desde"]),
                              accion: JSONBarra.texto(datos["accion"]),
                              volumen: volumenNombrado(texto))
        }.sorted { izquierda, derecha in
            let f1 = izquierda.fecha?.timeIntervalSince1970 ?? 0
            let f2 = derecha.fecha?.timeIntervalSince1970 ?? 0
            return f1 == f2 ? izquierda.id < derecha.id : f1 > f2
        }
        var vistos = Set<String>()
        var unicos: [AvisoBarra] = []
        for (indice, aviso) in avisos.prefix(10).enumerated() {
            if vistos.insert(aviso.id).inserted {
                unicos.append(aviso)
            } else {
                unicos.append(AvisoBarra(id: "\(aviso.id)#\(indice)", texto: aviso.texto,
                                        severidad: aviso.severidad, fecha: aviso.fecha,
                                        accion: aviso.accion, volumen: aviso.volumen))
            }
        }
        return unicos
    }

    /// El aviso de espacio nombra su volumen al principio («El volumen externo tiene 34 GB libres…»).
    /// Devuelve ese nombre; nil si el aviso no nombra un volumen.
    public nonisolated static func volumenNombrado(_ texto: String) -> String? {
        let patron = try? NSRegularExpression(pattern: #"^\s*([^0-9\n]*?) tiene \d"#)
        guard let patron,
              let coincidencia = patron.firstMatch(in: texto, range: NSRange(texto.startIndex..., in: texto)),
              let rango = Range(coincidencia.range(at: 1), in: texto) else { return nil }
        let nombre = texto[rango].trimmingCharacters(in: .whitespaces)
        guard !nombre.isEmpty else { return nil }
        if nombre.hasPrefix("/Volumes/") {
            let componente = URL(fileURLWithPath: nombre).lastPathComponent
            return componente.isEmpty ? nil : componente
        }
        return nombre
    }

    /// Nombres de los volúmenes montados: los del inventario cuya ruta existe y el de
    /// `disco.json` si está conectado y su volumen existe en `/Volumes`. Nil cuando ninguno
    /// se puede leer: sin conocimiento de volúmenes no se filtra nada. El nombre de
    /// `disco.json` solo prueba el montaje si la ruta existe (el montaje válido).
    public nonisolated static func volumenesMontados(inventario: InventarioAlmacenamientos?, nombreDisco: String?,
                                                     discoConectado: Bool?) -> Set<String>? {
        guard inventario != nil || nombreDisco != nil else { return nil }
        var montados = Set<String>()
        for almacenamiento in inventario?.almacenamientos ?? [] {
            guard FileManager.default.fileExists(atPath: almacenamiento.ruta) else { continue }
            montados.insert(almacenamiento.nombre.lowercased())
        }
        if discoConectado != false, let nombreDisco, volumenExiste(nombreDisco) {
            montados.insert(nombreDisco.lowercased())
        }
        return montados
    }

    /// Un volumen de macOS se monta en `/Volumes/<nombre>`: el nombre solo cuenta como
    /// montado si esa ruta existe. Función pura de existencia para las pruebas.
    nonisolated static func volumenExiste(_ nombre: String) -> Bool {
        FileManager.default.fileExists(atPath: "/Volumes/\(nombre)")
    }

    /// Descarta los avisos que nombran un volumen que no está montado: la barra no muestra
    /// avisos sobre volúmenes que ya no existen.
    public nonisolated static func descartarVolumenMuerto(_ avisos: [AvisoBarra], montados: Set<String>?) -> [AvisoBarra] {
        guard let montados else { return avisos }
        return avisos.filter { aviso in
            guard let volumen = aviso.volumen else { return true }
            return montados.contains(volumen.lowercased())
        }
    }

    /// Con inventario de almacenamientos, lo detectado en un volumen que no está conectado no aparece.
    public static func detectados(_ rutas: RutasBarra,
                                  inventario: InventarioAlmacenamientos? = nil) -> [DetectadoBarra] {
        guard let lista = JSONBarra.listaObjetos(JSONBarra.leer(rutas.estado("detectados.json"))) else {
            return []
        }
        return lista.compactMap { d in
            guard let repo = JSONBarra.texto(d["repo"]) else { return nil }
            if let inventario, let ruta = JSONBarra.texto(d["ruta"]), !inventario.rutaConectada(ruta) { return nil }
            return DetectadoBarra(repo: repo, gib: JSONBarra.doble(d["gib"]) ?? 0,
                                  formato: JSONBarra.texto(d["formato"]) ?? "hf",
                                  vision: JSONBarra.booleano(d["vision"]) ?? false)
        }.sorted { $0.repo < $1.repo }
    }

    public static func cuentas(_ rutas: RutasBarra) -> [CuentaBarra] {
        guard let d = JSONBarra.leer(rutas.estado("cuentas.json")) as? [String: Any] else {
            return [
                CuentaBarra(clave: "hf", nombre: "Hugging Face", vinculada: false),
                CuentaBarra(clave: "civitai", nombre: "Civitai", vinculada: false),
            ]
        }
        return [("hf", "Hugging Face"), ("civitai", "Civitai")].map { clave, nombre in
            let datos = d[clave] as? [String: Any]
            let vinculada = JSONBarra.booleano(datos?["vinculada"]) ?? (datos != nil)
            return CuentaBarra(clave: clave, nombre: nombre, vinculada: vinculada)
        }
    }

    /// Cuándo cambió por última vez algo de los motores: solo entonces se vuelve a preguntar al servicio por ellos.
    static func motoresTocados(_ rutas: RutasBarra) -> Date? {
        [rutas.estado("versiones.json"), rutas.estado("estado.json"), rutas.registroMotores].compactMap {
            try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
        }.max()
    }

    /// `disco.json`: cifras, el volumen al que pertenecen (`nombre`) y si está conectado. Con
    /// `conectado: false` no hay cifras, aunque el archivo trajera alguna.
    public static func disco(_ rutas: RutasBarra) -> (libre: Double?, total: Double?, nombre: String?, conectado: Bool?) {
        guard let d = JSONBarra.leer(rutas.estado("disco.json")) as? [String: Any] else { return (nil, nil, nil, nil) }
        let conectado = JSONBarra.booleano(d["conectado"])
        let nombre = JSONBarra.texto(d["nombre"]).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        guard conectado != false else { return (nil, nil, nombre, false) }
        return (JSONBarra.doble(d["libre_gib"]), JSONBarra.doble(d["total_gib"]), nombre, conectado)
    }

    public static func actualizandoMotores(_ rutas: RutasBarra) -> Bool {
        FileManager.default.fileExists(atPath: rutas.estado("actualizando").path)
    }

    public static func modelosImagen(_ rutas: RutasBarra, red: any RedBarra) async -> [ModeloImagenBarra] {
        guard let raiz = JSONBarra.leer(rutas.catalogoImagen) as? [String: Any] else { return [] }
        let modelos = (raiz["modelos"] as? [String: Any]) ?? raiz
        var resultado: [ModeloImagenBarra] = []
        for (id, valor) in modelos {
            guard let m = valor as? [String: Any],
                  let puerto = JSONBarra.entero(m["puerto"]) else { continue }
            var activo = false
            if red.escucha(puerto) { activo = await red.modelosImagen(puerto) }
            resultado.append(ModeloImagenBarra(
                id: id, puerto: puerto, activo: activo,
                segundosPorImagen: JSONBarra.doble(m["s_por_imagen"])
            ))
        }
        return resultado.sorted { $0.id < $1.id }
    }
}
