//
//  VistaAlmacenamiento+Detalle.swift — «Más detalles»: carpetas, repositorios y archivos, uno a uno
//
//  Para quien quiera saber dónde está cada cosa: rutas, archivos, versiones y quién los usa. Las listas van
//  ordenadas por tamaño, con barra proporcional a la mayor. Desde aquí no se borra nada.
//

import GestorModelosCore
import SwiftUI

/// Entrada de lista ya preparada para pintar: una sola fila para todos los bloques.
private struct EntradaFila: Identifiable {
    let id: String
    let titulo: String
    let subtitulo: String?
    let bytes: Int64
    let detalle: String?
    var huerfano = false
    /// Texto largo para el `.help` de la fila (p. ej. los nombres de archivo agrupados).
    var ayuda: String?
}

extension VistaAlmacenamiento {
    func bloqueCarpetas(_ carpetas: [EntradaAlmacenamiento]) -> some View {
        let ordenadas = carpetas.sorted { $0.bytes > $1.bytes }
        let vacias = ordenadas.filter { $0.bytes == 0 }.count
        let visibles = mostrarVacias ? ordenadas : ordenadas.filter { $0.bytes > 0 }
        return PanelBrida(titulo: TextosZona02d.t("almacenamiento.carpetas-primer-nivel"),
                          detalle: TextosZona02d.t("almacenamiento.carpetas-detalle")) {
            lista(visibles.map { carpeta in
                EntradaFila(
                    id: carpeta.id, titulo: PresentacionEvento.motorPresentado(carpeta.titulo) ?? carpeta.titulo,
                    subtitulo: nil,
                    bytes: carpeta.bytes,
                    detalle: [
                        carpeta.tipo.flatMap { $0.lowercased() == carpeta.titulo.lowercased() ? nil : $0 },
                        carpeta.archivos.map(FormatoNumeros.archivos) ?? TextosZona02d.t("almacenamiento.archivos-sin-dato"),
                        FormatoAlmacenamiento.fecha(carpeta.modificado),
                    ].compactMap { $0 }.joined(separator: " · "))
            })
            if vacias > 0 {
                InterruptorBrida(TextosZona02d.t("almacenamiento.mostrar-vacias", "\(vacias)"), activo: $mostrarVacias)
            }
        }
    }

    func bloqueReposHF(_ repos: [EntradaAlmacenamiento]) -> some View {
        PanelBrida(titulo: TextosZona02d.t("almacenamiento.repos-hf"),
                   detalle: TextosZona02d.t("almacenamiento.repos-hf-detalle")) {
            lista(repos.sorted { $0.bytes > $1.bytes }.map { repo in
                var partes = [
                    repo.archivos.map(FormatoNumeros.archivos) ?? TextosZona02d.t("almacenamiento.archivos-sin-dato-mayus"),
                    FormatoAlmacenamiento.fecha(repo.modificado),
                ]
                if let revisiones = repo.revisiones, !revisiones.isEmpty {
                    let enUso = revisiones.filter(\.enUso).count
                    partes.append(TextosZona02d.t(
                        "almacenamiento.revisiones-en-uso",
                        TextosZona02d.cantidad(revisiones.count, uno: "almacenamiento.revision-uno", varios: "almacenamiento.revision-otros"),
                        FormatoNumeros.entero(enUso)))
                }
                let usos = Self.usos(repo.usadoPor)
                if let resumen = usos.resumen { partes.append(TextosZona02d.t("almacenamiento.en-uso-por", "\(resumen)")) }
                // Un repositorio de motor se titula con su id («omlx»): mismo nombre que en el resto de la app.
                return EntradaFila(id: repo.id, titulo: PresentacionEvento.motorPresentado(repo.titulo) ?? repo.titulo,
                                   subtitulo: nil, bytes: repo.bytes,
                                   detalle: partes.joined(separator: " · "), huerfano: repo.esHuerfano,
                                   ayuda: usos.completo)
            })
        }
    }

    func bloquePesos(modelos: [EntradaAlmacenamiento], packs: [EntradaAlmacenamiento],
                    ollama: [EntradaAlmacenamiento]) -> some View {
        PanelBrida(titulo: TextosZona02d.t("almacenamiento.pesos-instalados")) {
            grupoPesos(TextosZona02d.t("datos.modelos"), modelos)
            grupoPesos(TextosZona02d.t("almacenamiento.packs"), packs)
            grupoPesos("Ollama", ollama)
        }
    }

    @ViewBuilder
    private func grupoPesos(_ titulo: String, _ entradas: [EntradaAlmacenamiento]) -> some View {
        if !entradas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(titulo)
                lista(entradas.sorted { $0.bytes > $1.bytes }.map { entrada in
                    EntradaFila(id: "\(titulo)|\(entrada.id)", titulo: entrada.titulo,
                                subtitulo: entrada.ruta.isEmpty ? nil : entrada.ruta.abreviandoCarpetaPersonal,
                                bytes: entrada.bytes, detalle: Self.detallePeso(entrada),
                                huerfano: entrada.esHuerfano, ayuda: Self.usos(entrada.usadoPor).completo)
                })
            }
        }
    }

    private static func detallePeso(_ entrada: EntradaAlmacenamiento) -> String {
        var partes: [String] = []
        if let capas = entrada.capas {
            partes.append(TextosZona02d.cantidad(capas, uno: "almacenamiento.capa-uno", varios: "almacenamiento.capa-otros"))
        }
        if let archivos = entrada.archivos { partes.append(FormatoNumeros.archivos(archivos)) }
        partes.append(FormatoAlmacenamiento.fecha(entrada.modificado))
        if let resumen = usos(entrada.usadoPor).resumen {
            partes.append(TextosZona02d.t("almacenamiento.en-uso-por", "\(resumen)"))
        }
        return partes.joined(separator: " · ")
    }

    /// Consumidores sin repetir. Los modelos se nombran («modelo (motor)»); los archivos de
    /// configuración o de código nunca salen sueltos: se agrupan por tipo («2 servicios»)
    /// y la lista completa queda en `completo`, para el tooltip.
    static func usos(_ lista: [ConsumidorAlmacenamiento]) -> (resumen: String?, completo: String?) {
        var modelos: [String] = []
        var archivos: [String] = []
        for consumidor in lista {
            if let modelo = consumidor.modelo {
                let texto = consumidor.motor.map { TextosZona02d.t("modalidad.texto", modelo, $0) } ?? modelo
                if !modelos.contains(texto) { modelos.append(texto) }
            } else {
                let nombre = (consumidor.consumidor ?? TextosZona02d.t("comun.sin-dato-minuscula")).split(separator: "/").last.map(String.init) ?? TextosZona02d.t("comun.sin-dato-minuscula")
                if !archivos.contains(nombre) { archivos.append(nombre) }
            }
        }
        var porTipo: [(String, String, [String])] = []
        for nombre in archivos {
            let (singular, plural) = tipoArchivo(nombre)
            if let i = porTipo.firstIndex(where: { $0.0 == singular }) {
                porTipo[i].2.append(nombre)
            } else {
                porTipo.append((singular, plural, [nombre]))
            }
        }
        let grupos = porTipo.map { TextosZona02d.cantidad($0.2.count, uno: $0.0, varios: $0.1) }
        let partes = modelos + grupos
        guard !partes.isEmpty else { return (nil, nil) }
        return (partes.joined(separator: ", "), (modelos + archivos).joined(separator: ", "))
    }

    /// Devuelve las claves del catálogo de la forma singular y plural de cada tipo de archivo.
    private static func tipoArchivo(_ nombre: String) -> (String, String) {
        switch nombre.split(separator: ".").last?.lowercased() ?? "" {
        case "plist": return ("almacenamiento.tipo-servicio-uno", "almacenamiento.tipo-servicio-otros")
        case "py", "sh", "js", "ts", "swift": return ("almacenamiento.tipo-script-uno", "almacenamiento.tipo-script-otros")
        case "md", "txt": return ("almacenamiento.tipo-documento-uno", "almacenamiento.tipo-documento-otros")
        case "json", "toml", "yaml", "yml", "env", "cfg", "ini": return ("almacenamiento.tipo-configuracion-uno", "almacenamiento.tipo-configuracion-otros")
        default: return ("almacenamiento.tipo-archivo-uno", "almacenamiento.tipo-archivo-otros")
        }
    }

    func bloqueHuerfanos(_ huerfanos: [HuerfanoAlmacenamiento]) -> some View {
        PanelBrida(titulo: TextosZona02d.t("almacenamiento.pesos-sin-uso"),
                   detalle: TextosZona02d.t("almacenamiento.pesos-sin-uso-detalle")) {
            lista(huerfanos.sorted { $0.bytes > $1.bytes }.map {
                EntradaFila(id: $0.id, titulo: EscalaTipoLimpieza.etiqueta($0.tipo), subtitulo: $0.ruta.abreviandoCarpetaPersonal,
                            bytes: $0.bytes, detalle: nil)
            })
        }
    }

    /// Cómo se ha medido, con las palabras del servicio y lo que tardó.
    func notaLimites(_ limites: LimitesAlmacenamiento) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TextosZona02d.t("almacenamiento.nota-tamanos"))
            Text(TextosZona02d.t("almacenamiento.la-lectura-tardo", FormatoNumeros.duracion(limites.duracionS.rounded(.up))))
        }
        .font(Estilo.ayuda)
        .foregroundStyle(Estilo.textoSecundario)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Lista con barra proporcional

    private func lista(_ entradas: [EntradaFila]) -> some View {
        let maximo = max(1, entradas.map(\.bytes).max() ?? 1)
        return ListaBrida(entradas) { entrada in
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        Text(entrada.titulo)
                            .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            .lineLimit(2).truncationMode(.middle)
                            .tooltipBrida(entrada.titulo)
                        if entrada.huerfano { InsigniaBrida(TextosZona02d.t("almacenamiento.sin-uso"), tono: .neutro) }
                    }
                    if let subtitulo = entrada.subtitulo {
                        Text(subtitulo)
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(1).truncationMode(.middle).tooltipBrida(subtitulo)
                    }
                    if let detalle = entrada.detalle {
                        Text(detalle)
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .tooltipBrida(entrada.ayuda.map { TextosZona02d.t("almacenamiento.en-uso-por-prefijo", "\($0)") } ?? "")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if ancho / Estilo.escalaLetra >= 760 {
                    BarraCapacidad(fraccion: Double(entrada.bytes) / Double(maximo),
                                   tinte: Estilo.acento, altura: 4)
                        .frame(width: 96)
                        .accessibilityHidden(true)
                }
                Text(FormatoNumeros.bytes(entrada.bytes))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .monospacedDigit().lineLimit(1)
                    .frame(width: Estilo.escalado(84), alignment: .trailing)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
