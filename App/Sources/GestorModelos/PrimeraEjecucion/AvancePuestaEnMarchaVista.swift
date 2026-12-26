//
//  AvancePuestaEnMarchaVista.swift — cómo va lo aceptado y lo primero que ha salido de cada cosa
//

import GestorModelosCore
import SwiftUI

struct AvancePuestaEnMarchaVista: View {
    let instalacion: AlmacenPuestaEnMarcha
    /// Solo estas capacidades; `nil`, todo lo aceptado.
    var solo: [CapacidadBrida]? = nil
    /// Falso donde «Reintentar» ya es el botón principal de la pantalla.
    var conReintentar = true
    /// Volver a enseñar qué se descarga y qué se acepta para una capacidad que ha cambiado.
    let revisar: (CapacidadBrida) -> Void
    /// La persona se va a otra pantalla a usar lo instalado.
    let alSalir: () -> Void

    private var capacidades: [EstadoPuestaEnMarcha.Capacidad] {
        let todas = instalacion.estado?.capacidades ?? []
        guard let solo else { return todas }
        return todas.filter { solo.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(capacidades, id: \.id) { capacidad in
                    FilaAvanceCapacidad(capacidad: capacidad, instalacion: instalacion,
                                        revisar: revisar, alSalir: alSalir)
                    ReglaBrida()
                }
            }
            if let error = instalacion.error {
                Text(error).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !instalacion.porTerminar.isEmpty {
                if !instalacion.enMarcha {
                    Text(PresentacionAvance.descarte(instalacion.porTerminar)).font(Estilo.descripcion)
                        .foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Estilo.espacioControl) {
                    if conReintentar, instalacion.sePuedeReintentar {
                        Button(TextosZona02b.texto("zona02b.puestaenmarcha.reintentar")) { Task { await instalacion.continuar() } }
                            .buttonStyle(.bridaSecundario)
                            .deshabilitadaPorCondicion(.descargar)
                    }
                    Button(instalacion.enMarcha ? TextosZona02b.texto("zona02b.puestaenmarcha.parar")
                                                : TextosZona02b.texto("zona02b.puestaenmarcha.quitar")) {
                        Task { await instalacion.parar() }
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(PresentacionAvance.descarte(instalacion.porTerminar))
                    .accessibilityHint(PresentacionAvance.descarte(instalacion.porTerminar))
                }
                .disabled(instalacion.ocupado)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: instalacion.sinSitio) { await instalacion.seguirElSitio() }
    }
}

private struct FilaAvanceCapacidad: View {
    let capacidad: EstadoPuestaEnMarcha.Capacidad
    let instalacion: AlmacenPuestaEnMarcha
    let revisar: (CapacidadBrida) -> Void
    let alSalir: () -> Void
    @Environment(EstadoSecciones.self) private var navegacion
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(EstadoPrimeraEjecucion.self) private var inicio: EstadoPrimeraEjecucion?

    var body: some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            IconoPixel(capacidad.id.uso.icono, tamano: .grande)
                .foregroundStyle(capacidad.fase == .lista ? Estilo.acento : Estilo.textoSecundario)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(capacidad.id.uso.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    Text(PresentacionAvance.texto(capacidad, queda: instalacion.queda(capacidad))).font(Estilo.descripcion)
                        .foregroundStyle(capacidad.fase.detenida ? Estilo.estadoError : Estilo.textoCuerpo)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                if capacidad.fase == .descarga, capacidad.totalBytes > 0 {
                    BarraCapacidad(fraccion: Double(capacidad.hechosBytes) / Double(capacidad.totalBytes), tinte: Estilo.acento)
                }
                if capacidad.fase == .lista { resultado }
                // Conversar y entender imágenes pueden ofrecer el mismo: se dice una vez.
                if let app, let inicio, let mejor = inicio.oferta(de: app), instalacion.estado?.capacidades.first(where: { $0.masCapaz != nil })?.id == capacidad.id {
                    OfertaMasCapaz(modelo: mejor, descartar: { inicio.descartar(mejor.repo) }) {
                        alSalir()
                        app.descargar(masCapaz: mejor)
                    }
                }
            }
            Spacer(minLength: Estilo.espacioControl)
            accion
        }
        .padding(.vertical, Estilo.espacioGrupo)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var resultado: some View {
        if let salida = capacidad.resultado {
            switch salida.tipo {
            case "imagen":
                if let url = archivo { MiniaturaRutaGaleria(url: url, descripcion: salida.prompt ?? "").frame(width: 200, height: 200) }
            case "audio_voz", "musica":
                if let url = archivo { ReproductorOndaAudio(url: url, etiqueta: capacidad.id.uso.titulo).frame(maxWidth: 420) }
            case "texto":
                if let texto = salida.texto {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        if let pregunta = salida.prompt {
                            Text(pregunta).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        }
                        Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).lineLimit(6).seleccionBrida()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            default:
                EmptyView()
            }
        }
    }

    private var archivo: URL? {
        guard let ruta = capacidad.resultado?.ruta, FileManager.default.fileExists(atPath: ruta) else { return nil }
        return URL(fileURLWithPath: ruta)
    }

    @ViewBuilder
    private var accion: some View {
        switch capacidad.fase {
        case .lista:
            Button(DestinoCapacidad.titulo(capacidad)) {
                DestinoCapacidad.abrir(capacidad, en: navegacion)
                alSalir()
            }
            .buttonStyle(.bridaSecundario)
        case let .detenida(motivo) where ["cambio", "licencia"].contains(motivo) && !instalacion.enMarcha:
            Button(TextosZona02b.texto("zona02b.puestaenmarcha.revisar")) { revisar(capacidad.id) }
                .buttonStyle(.bridaSecundario)
        case .detenida("pausada"):
            Button(TextosZona02b.texto("zona02b.puestaenmarcha.reanudar")) {
                Task { await instalacion.reanudar(descargas: capacidad.enPausa) }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(instalacion.ocupado)
            .deshabilitadaPorCondicion(.descargar)
        case .detenida("espacio") where !capacidad.sePuedeReintentar:
            BotonLiberarEspacio(navegacion: navegacion, alSalir: alSalir)
        case .detenida("motor_desinstalado"):
            if let motor = capacidad.motor {
                BotonInstalarMotor(motor: motor) { Task { await instalacion.continuar() } }
            }
        case .detenida("vetado"):
            Button(TextosZona02b.texto("zona02b.puestaenmarcha.ver-motores")) {
                if let motores = Seccion.todasPorId["motores"] { navegacion.seleccionar(motores) }
                alSalir()
            }
            .buttonStyle(.bridaSecundario)
        default:
            EmptyView()
        }
    }
}

/// Con el modelo ligero ya funcionando: el que daría mejores respuestas, cuánto ocupa y su botón.
struct OfertaMasCapaz: View {
    let modelo: EstadoPuestaEnMarcha.MasCapaz
    /// «Ahora no»: no se vuelve a ofrecer.
    let descartar: () -> Void
    let descargar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02b.texto("zona02b.puestaenmarcha.mas-capaz", [modelo.modelo, FormatoNumeros.bytes(modelo.bytes)]))
                .font(Estilo.descripcion).foregroundStyle(Estilo.texto).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t("ejecucion.descargar"), action: descargar)
                    .buttonStyle(.bridaSecundario)
                    .deshabilitadaPorCondicion(.descargar)
                    .accessibilityLabel("\(TextosZona02a.t("ejecucion.descargar")): \(modelo.modelo)")
                Button(TextosZona02b.texto("zona02b.puestaenmarcha.ahora-no"), action: descartar).buttonStyle(.bridaSecundario)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("puesta-en-marcha.mas-capaz")
    }
}

extension AlmacenApp {
    /// Enseña el plan de descarga del modelo más capaz; nada baja hasta confirmarlo.
    func descargar(masCapaz modelo: EstadoPuestaEnMarcha.MasCapaz) {
        Task {
            await recomendados.abrirPlan(.hf(repo: modelo.repo, revision: modelo.revision, archivo: nil), titulo: modelo.repo, modalidadClave: nil)
        }
    }
}

/// En Inicio, mientras quede algo por instalar: cómo va y la puerta para volver a verlo.
struct FranjaPuestaEnMarcha: View {
    let avance: String
    let abrir: () -> Void

    var body: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            IconoPixel(.enCurso).foregroundStyle(Estilo.acento).accessibilityHidden(true)
            Text(avance).font(Estilo.descripcion).monospacedDigit().foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02b.texto("zona02b.puestaenmarcha.ver-avance"), action: abrir).buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioGrupo)
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
    }
}

/// La fase de una capacidad en una frase.
enum PresentacionAvance {
    /// `queda`: lo que falta para terminar la descarga, si se sabe.
    static func texto(_ capacidad: EstadoPuestaEnMarcha.Capacidad, queda: String? = nil) -> String {
        let modelo = capacidad.modelo ?? capacidad.id.uso.titulo
        return switch capacidad.fase {
        case .enCola: TextosZona02b.texto("zona02b.puestaenmarcha.fase-cola")
        case .motor: TextosZona02b.texto("zona02b.puestaenmarcha.fase-motor",
                                         [NombreModelo.motorPresentable(capacidad.motor ?? "") ?? capacidad.motor ?? modelo])
        case .descarga: descarga(capacidad, modelo, queda)
        case .preparacion: TextosZona02b.texto("zona02b.puestaenmarcha.fase-preparacion", [modelo])
        case .prueba: TextosZona02b.texto("zona02b.puestaenmarcha.fase-prueba")
        case .lista: lista(capacidad, modelo)
        case .detenida("espacio"): espacio(capacidad.faltanBytes)
        case let .detenida(motivo): causa(motivo, memoria: capacidad.memoria)
        }
    }

    /// Cuánto hay que liberar o, si ya se ha hecho sitio, que se puede seguir.
    private static func espacio(_ faltan: Int64?) -> String {
        guard let faltan else { return causa("espacio") }
        return faltan > 0 ? TextosZona02b.texto("zona02b.puestaenmarcha.causa-espacio-cifra", [FormatoNumeros.bytes(faltan)])
            : TextosZona02b.texto("zona02b.puestaenmarcha.causa-espacio-hecho")
    }

    /// Qué se quita y qué se borra al descartar lo que no se instaló.
    static func descarte(_ capacidades: [EstadoPuestaEnMarcha.Capacidad]) -> String {
        // Un mismo modelo puede servir para dos usos: se nombra y se cuenta una vez.
        var modelos: [String: EstadoPuestaEnMarcha.Capacidad] = [:]
        var nombres: [String] = []
        for capacidad in capacidades {
            let nombre = capacidad.modelo ?? capacidad.id.uso.titulo
            if modelos.updateValue(capacidad, forKey: nombre) == nil { nombres.append(nombre) }
        }
        let bytes = modelos.values.reduce(0) { $0 + $1.aMediasBytes }, enteros = modelos.values.reduce(0) { $0 + $1.enterosBytes }
        let lista = nombres.joined(separator: ", ")
        let quita = bytes > 0 ? TextosZona02b.texto("zona02b.puestaenmarcha.descarte-borra", [lista, FormatoNumeros.bytes(bytes)])
            : TextosZona02b.texto("zona02b.puestaenmarcha.descarte", [lista])
        guard enteros > 0 else { return quita }
        return [quita, TextosZona02b.texto("zona02b.puestaenmarcha.descarte-enteros", [FormatoNumeros.bytes(enteros)])].joined(separator: " ")
    }

    private static func descarga(_ capacidad: EstadoPuestaEnMarcha.Capacidad, _ modelo: String, _ queda: String?) -> String {
        let hecho = [modelo, FormatoNumeros.bytes(capacidad.hechosBytes), FormatoNumeros.bytes(capacidad.totalBytes)]
        return queda.map { TextosZona02b.texto("zona02b.puestaenmarcha.fase-descarga-queda", hecho + [$0]) }
            ?? TextosZona02b.texto("zona02b.puestaenmarcha.fase-descarga", hecho)
    }

    private static func lista(_ capacidad: EstadoPuestaEnMarcha.Capacidad, _ modelo: String) -> String {
        switch (capacidad.id, capacidad.resultado) {
        case (.clonacion, _): TextosZona02b.texto("zona02b.puestaenmarcha.lista-clonacion", [modelo])
        case (.embeddings, _): TextosZona02b.texto("zona02b.puestaenmarcha.lista-documentos", [modelo])
        case (.tresD, nil): TextosZona02b.texto("zona02b.puestaenmarcha.lista-3d", [modelo])
        default: TextosZona02b.texto("zona02b.puestaenmarcha.lista", [modelo])
        }
    }

    static let causas = ["red", "descarga", "motor", "aplazada", "integridad", "licencia", "almacenamiento", "espacio",
                         "cambio", "vetado", "motor_desinstalado", "motor_borrado", "cancelada", "prueba", "memoria", "no_cabe", "pausada"]

    static func causa(_ motivo: String, memoria: EstadoPuestaEnMarcha.Memoria? = nil) -> String {
        if motivo == "memoria", let necesita = memoria?.necesitaGiB, let hay = memoria?.hayGiB {
            return TextosZona02b.texto("zona02b.puestaenmarcha.causa-memoria-cifras",
                                       [FormatoNumeros.gib(necesita), FormatoNumeros.gib(hay)])
        }
        return TextosZona02b.texto("zona02b.puestaenmarcha.causa-\(causas.contains(motivo) ? motivo : "otra")")
    }
}

/// Dónde se usa cada cosa una vez instalada.
enum DestinoCapacidad {
    static func titulo(_ capacidad: EstadoPuestaEnMarcha.Capacidad) -> String {
        switch capacidad.id {
        case .chat, .vlm: TextosZona02b.texto("zona02b.puestaenmarcha.abrir-chat")
        case .embeddings: TextosZona02b.texto("zona02b.puestaenmarcha.abrir-documentos")
        case .clonacion: TextosZona02b.texto("zona02b.puestaenmarcha.grabar-voz")
        case .imagen, .video, .tts, .musica, .tresD, .stt:
            capacidad.resultado?.jobId == nil || capacidad.id == .stt
                ? TextosZona02b.texto("zona02b.puestaenmarcha.abrir-estudio")
                : TextosZona02b.texto("zona02b.puestaenmarcha.ver-galeria")
        }
    }

    @MainActor
    static func abrir(_ capacidad: EstadoPuestaEnMarcha.Capacidad, en navegacion: EstadoSecciones) {
        if capacidad.id != .stt, let salida = capacidad.resultado, let jobId = salida.jobId,
           let pestana = PestanaGaleria.deTipoDeReferencia(salida.tipo) {
            return ir(a: "galeria", pestana: pestana.rawValue,
                      consulta: ReferenciaControlGaleria.consulta(jobId: jobId), navegacion)
        }
        switch capacidad.id {
        case .chat, .vlm:
            AlmacenChatVLM.modeloInicialPendiente = capacidad.resultado?.modelo
            ir(a: "asistente", pestana: ModoVistaAsistente.vision.rawValue, navegacion)
        case .embeddings: ir(a: "asistente", pestana: ModoVistaAsistente.documentos.rawValue, navegacion)
        case .imagen: ir(a: "estudio", pestana: ModalidadEstudio.imagen.rawValue, navegacion)
        case .video: ir(a: "estudio", pestana: ModalidadEstudio.video.rawValue, navegacion)
        case .musica: ir(a: "estudio", pestana: ModalidadEstudio.musica.rawValue, navegacion)
        case .tresD: ir(a: "estudio", pestana: ModalidadEstudio.tresD.rawValue, navegacion)
        case .tts, .clonacion, .stt:
            AlmacenEstudioVoz.compartido.elegir(modo: capacidad.id.rawValue)
            ir(a: "estudio", pestana: ModalidadEstudio.voz.rawValue, navegacion)
        }
    }

    @MainActor
    private static func ir(a seccion: String, pestana: String, consulta: String? = nil, _ navegacion: EstadoSecciones) {
        navegacion.solicitarControl(seccion: seccion, consulta: consulta, pestana: pestana)
        if let destino = Seccion.todasPorId[seccion] { navegacion.seleccionar(destino) }
    }
}
