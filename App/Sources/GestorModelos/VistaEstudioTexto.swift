//
//  VistaEstudioTexto.swift — Estudio de texto con los LLM locales instalados.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct EstudioTexto: View {
    @Bindable var almacen: AlmacenTextoEstudio
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextoEstudioTexto.texto(
                    "carga.modelos", respaldo: "los modelos de texto locales"))
            case .error(let causa):
                EstadoSinDatos(titulo: TextoEstudioTexto.texto(
                    "inventario.error.titulo", respaldo: "No se pudo leer el inventario de texto"),
                               causa: causa, esError: true) {
                    Task { await almacen.cargar(forzar: true) }
                }
            case .listo:
                if almacen.modelos.isEmpty {
                    FaltaCapacidadEstudio(frase: TextosZona02c.t("estudio.falta.texto"), capacidades: [.chat],
                                          pregunta: TextosZona02c.t("estudio.pregunta.texto"), ejemplos: EjemplosEstudio.texto) { almacen.prompt = $0 }
                } else {
                    LienzoConMandos {
                        ResultadoTexto(almacen: almacen)
                    } mandos: {
                        formulario
                    }
                }
            }
        }
        .task {
            if ArgumentosCaptura.valor("estudio")?.hasPrefix("texto") == true { return }
            await almacen.cargar(cargados: app?.modelosCargados ?? [])
        }
        // Si el modelo está cargado lo dice la misma lectura que Inicio y el Inventario.
        .onChange(of: app?.enMarcha, initial: true) { _, nueva in almacen.enMarcha = nueva }
        .task { await app?.ponerseAlDia()
        }
    }

    private var formulario: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                bloqueModelo
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextoEstudioTexto.texto(
                        "sistema.label", respaldo: "Instrucción de sistema (opcional)"))
                    CampoPromptBrida(indicacion: TextoEstudioTexto.texto(
                        "sistema.placeholder",
                        respaldo: "Responde en español, en frases breves."),
                                     texto: $almacen.sistema, lineas: 2...4)
                }
                ReglaBrida()
                AvanzadoEstudio {
                    parametros
                    DatosEstudio([
                        (TextosZona02d.t("comun.motor"), almacen.modelo.flatMap { PresentacionEvento.motorPresentado($0.motor) }),
                        (TextosZona02c.t("estudio.contexto"), almacen.modelo.flatMap { modelo in
                            modelo.contexto.map { app?.contextoVisible(de: modelo.ident) ?? FormatoNumeros.contexto($0) }
                        }),
                        (TextosZona02c.t("estudio.peso-archivo"), almacen.modelo?.pesosGib.map { FormatoNumeros.bytes(gib: $0) }),
                    ])
                }
            }
        }
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            let etiquetaModelo = TextoEstudioTexto.texto("modelo.label", respaldo: "Modelo local")
            EtiquetaBrida(etiquetaModelo)
            MenuBrida(etiquetaModelo, opciones: almacen.modelos.map {
                ($0.ident, NombreModelo.visible($0.nombre).conInsignias)
            }, seleccion: Binding(get: { almacen.modeloId }, set: { almacen.elegirModelo($0) }),
                      mostrarEtiqueta: false, ajustaAlAncho: true)
            if let modelo = almacen.modelo {
                if !modelo.cargado {
                    Text(TextoEstudioTexto.texto("modelo.se-enciende", respaldo: "Se enciende solo al generar."))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                } else if modelo.enVuelo > 0 {
                    HStack(spacing: Estilo.espacioControl) {
                        InsigniaBrida(TextoEstudioTexto.texto(
                            "modelo.ocupado", respaldo: "Respondiendo ahora mismo"), tono: .trabajando)
                    }
                } else {
                    InsigniaBrida(TextoEstudioTexto.texto(
                        "modelo.cargado", respaldo: "Cargado y listo"), tono: .activo)
                }
            }
        }
    }

    private var parametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextoEstudioTexto.texto("parametros", respaldo: "Parámetros"))
            let temperatura = TextoEstudioTexto.texto("temperatura", respaldo: "Temperatura")
            fila(temperatura) {
                CampoNumeroBrida(titulo: temperatura, valor: almacen.temperatura,
                                 paso: almacen.pasoTemperatura, rango: almacen.rangoTemperatura,
                                 decimales: 2) { almacen.temperatura = $0 }
            }
            let topP = TextoEstudioTexto.texto("top_p", respaldo: "top-p")
            fila(topP) {
                CampoNumeroBrida(titulo: topP, valor: almacen.topP,
                                 paso: almacen.pasoTopP, rango: almacen.rangoTopP,
                                 decimales: 2) { almacen.topP = $0 }
            }
            let maxTokens = TextoEstudioTexto.texto("max_tokens", respaldo: "Tokens máximos")
            fila(maxTokens) {
                CampoNumeroBrida(titulo: maxTokens, valor: Double(almacen.maxTokens), paso: 1,
                                 rango: almacen.rangoMaxTokens, decimales: 0) {
                    almacen.maxTokens = Int($0.rounded())
                }
            }
        }
    }

    private func fila<C: View>(_ titulo: String, @ViewBuilder _ control: () -> C) -> some View {
        FilaMandoEstudio(titulo: titulo, anchoTitulo: 112) { control() }
        .accessibilityElement(children: .contain)
    }
}

struct BarraAccionTexto: View {
    @Bindable var almacen: AlmacenTextoEstudio

    var body: some View {
        FranjaCrearEstudio(
            pregunta: TextosZona02c.t("estudio.pregunta.texto"),
            prompt: $almacen.prompt,
            indicacion: TextoEstudioTexto.texto(
                "prompt.placeholder", respaldo: "Escribe una lista de tres ideas para ahorrar batería…"),
            actividad: almacen.generando,
            modelo: AnyView(MenuBrida(TextoEstudioTexto.texto("modelo.label", respaldo: "Modelo local"), opciones: almacen.modelos.map {
                ($0.ident, NombreModelo.visible($0.nombre).conInsignias)
            }, seleccion: Binding(get: { almacen.modeloId }, set: { almacen.elegirModelo($0) }), mostrarEtiqueta: false)),
            etiquetaAccesible: TextoEstudioTexto.texto(
                "acciones.accesible", respaldo: "Acciones del estudio de texto")
        ) {
            Button { almacen.empezar() } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.generarTexto)
                    Text(TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextoEstudioTexto.texto("atajo.retorno", respaldo: "⌘ Retorno"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueoTexto != nil)
            .accessibilityIdentifier("b4.estudio.generar.texto")
            .accessibilityHint(almacen.motivoBloqueoTexto ?? TextoEstudioTexto.texto(
                "generar.accesible", respaldo: "Genera texto con un modelo local"))
        } detalle: {
            // El modelo ya se lee en su menú, al lado.
            if let motivo = almacen.motivoBloqueoTexto, !almacen.generando {
                Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ResultadoTexto: View {
    @Bindable var almacen: AlmacenTextoEstudio
    @State private var bloqueCopiado: String?

    private var fallo: FalloCreacion? {
        if let error = almacen.error { return FalloCreacion(causa: mensajeError(error), detalle: error.mensaje) }
        return almacen.errorEnvio.map { FalloCreacion(causa: $0) }
    }

    var body: some View {
        LienzoCreacion(modalidad: .texto, avance: almacen.generando ? AvanceCreacion(frase: almacen.textoFase, parando: almacen.parando) : nil,
                       fallo: fallo, vacio: almacen.texto?.isEmpty != false,
                       momento: MomentoCreacion(enMarcha: almacen.generando, acabada: almacen.texto?.isEmpty == false),
                       parar: { almacen.parar() }, reintentar: { almacen.empezar() }) {
            estadoVacio
        } resultado: {
            if let texto = almacen.texto { bloqueResultado(texto) }
        }
    }

    private func bloqueResultado(_ texto: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            // El texto crece con el lienzo: una respuesta larga se lee seguida, sin una ventana dentro de otra.
            VistaMarkdownChatVLM(texto: texto, clave: "estudio-texto", copiado: bloqueCopiado) { clave, contenido in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(contenido, forType: .string)
                bloqueCopiado = clave
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("b4.estudio.resultado.texto")
            .onChange(of: texto) { bloqueCopiado = nil }
            HStack(spacing: Estilo.espacioControl) {
                Button {
                    almacen.copiar()
                } label: {
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.copiar)
                        Text(almacen.copiado
                             ? TextoEstudioTexto.texto("resultado.copiado", respaldo: "Copiado")
                             : TextoEstudioTexto.texto("resultado.copiar", respaldo: "Copiar texto"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityIdentifier("b4.estudio.copiar.texto")
                .accessibilityLabel(TextoEstudioTexto.texto(
                    "resultado.copiar", respaldo: "Copiar texto"))
                Spacer(minLength: 0)
            }
            if let metricas = almacen.metricas {
                Text(metricasTexto(metricas))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let usado = almacen.modeloUsado {
                Text(TextoEstudioTexto.formato(
                    "resultado.modelo", respaldo: "Generado con %@ (%@)",
                    NombreModelo.visible(usado.ident).nombre as NSString,
                    (PresentacionEvento.motorPresentado(usado.motor) ?? usado.motor) as NSString))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private var estadoVacio: some View {
        VacioLienzoEstudio(icono: .generarTexto, texto: TextoEstudioTexto.texto(
            "resultado.vacio", respaldo: "Escribe un prompt y pulsa Generar texto"),
            pregunta: TextosZona02c.t("estudio.pregunta.texto"), ejemplos: EjemplosEstudio.texto) { almacen.prompt = $0 }
    }

    private func metricasTexto(_ metricas: MetricasTextoEstudio) -> String {
        let base = TextoEstudioTexto.formato(
            "resultado.metricas", respaldo: "%@ palabras · %@ caracteres · %@",
            metricas.palabras.formatted(.number.locale(IdiomaApp.localeActiva)) as NSString,
            metricas.caracteres.formatted(.number.locale(IdiomaApp.localeActiva)) as NSString,
            FormatoNumeros.segundos(metricas.duracionS) as NSString)
        guard let tokens = metricas.tokensSalida else {
            return base + " · " + TextoEstudioTexto.texto(
                "resultado.sin_tokens", respaldo: "Sin recuento de tokens")
        }
        let textoTokens = TextoEstudioTexto.formato(
            "resultado.metricas.tokens", respaldo: "%@ tokens",
            tokens.formatted(.number.locale(IdiomaApp.localeActiva)) as NSString)
        return base + " · " + textoTokens
    }

    private func mensajeError(_ error: ErrorTextoEstudio) -> String {
        switch error.codigo {
        case "ocupado":
            return TextoEstudioTexto.texto(
                "error.ocupado",
                respaldo: "El modelo está respondiendo ahora mismo; espera a que termine.")
        case "salida-vacia":
            return TextoEstudioTexto.texto(
                "error.salida_vacia", respaldo: "El modelo no devolvió texto.")
        case "contenido":
            return TextoEstudioTexto.texto(
                "error.contenido", respaldo: "El contenido del prompt no es válido.")
        case "entrada":
            return TextoEstudioTexto.texto(
                "error.entrada", respaldo: "La petición de texto no es válida.")
        case "motor":
            return TextoEstudioTexto.texto(
                "error.motor", respaldo: "El motor de texto devolvió un error.")
        case "orden":
            return TextoEstudioTexto.texto(
                "error.orden", respaldo: "La petición llegó al servicio de texto en un orden no admitido.")
        default:
            return error.mensaje.isEmpty
                ? TextoEstudioTexto.texto(
                    "error.desconocido",
                    respaldo: "El servicio de texto no devolvió un resultado válido.")
                : error.mensaje
        }
    }
}
