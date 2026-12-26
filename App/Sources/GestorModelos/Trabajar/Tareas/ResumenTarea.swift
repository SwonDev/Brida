//
//  ResumenTarea.swift — lo que ha dejado hecho una tarea, o lo que le falta, sin leer código ni entrar en el terminal
//

import GestorModelosCore
import SwiftUI

struct ResumenTarea: View {
    let tarea: TareaBrida
    let tareas: AlmacenTareas
    let modelos: ModelosTrabajar
    let encargo: String?
    /// Nil si no tiene ninguna abierta.
    let verConversacion: (() -> Void)?
    let hacer: (GestoTarea) -> Void
    @State private var resultados: [ResultadoVisible] = []
    @State private var visto: ResultadoVisible?

    private var acabo: Bool {
        switch tarea.fase {
        case .lista, .enCarpeta, .descartada: true
        default: false
        }
    }

    /// Se ha quedado a medias con algo hecho: se dice cuánto.
    private var seParo: Bool { if case .parada = tarea.fase { (tarea.cambios?.archivos ?? 0) > 0 } else { false } }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                cabecera
                if case .teEspera("pregunta") = tarea.fase, let pregunta = tarea.preguntas.first {
                    PreguntaDeTarea(pregunta: pregunta, quedan: tarea.preguntas.count - 1, ocupada: tareas.fichas.ocupadas.contains(tarea.id)) { respuesta in
                        await tareas.hacer(.contestar(tarea.id, pregunta: pregunta.id, respuesta: respuesta), con: tarea)
                    }
                    .id(pregunta.id)
                }
                if let terminado = tarea.terminado, acabo { loQueDice(terminado) }
                if acabo || seParo { comprobado }
                pasos
                if !resultados.isEmpty { verlo }
                espera
                loPedido
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, Estilo.espacioMargen)
            .padding(.vertical, Estilo.espacioSeccion)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .barrasBrida()
        .background(Estilo.superficie)
        .task(id: tarea.cambios) { if acabo { await buscarResultados() } }
        .hojaBrida(item: $visto, titulo: visto?.nombre ?? "", anchoMaximo: 1_000) { VisorResultado(resultado: $0) }
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(tarea.titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let verConversacion {
                Button(TextosTareas.t("tarea.ver-conversacion"), action: verConversacion).buttonStyle(.bridaSecundario)
            }
        }
    }

    /// Lo que ha hecho, sin entrar en el terminal. La que no ha empezado no tiene nada que contar.
    @ViewBuilder private var pasos: some View {
        if let suyos = tarea.pasos { apartado(TextosTareas.t("resumen.pasos")) { PasosDeLaTarea(pasos: suyos) } }
    }

    // MARK: Al acabar

    /// Es del agente, y se dice: nadie lo ha comprobado.
    private func loQueDice(_ terminado: TareaBrida.Terminado) -> some View {
        apartado(TextosTareas.t("resumen.dice", NombreCorto.de(tarea.quien(modelos)))) {
            Text(terminado.resumen).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis).fixedSize(horizontal: false, vertical: true).seleccionBrida()
            if let falta = terminado.falta, !falta.isEmpty {
                Text(TextosTareas.t("resumen.falta")).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                Text(falta).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis).fixedSize(horizontal: false, vertical: true).seleccionBrida()
            }
        }
    }

    private var comprobado: some View {
        apartado(TextosTareas.t("resumen.comprobado")) {
            if let cambios = tarea.cambios {
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosTareas.t("resumen.archivos", FormatoNumeros.entero(cambios.archivos)))
                    CuentaLineas.Cifras(mas: cambios.mas, menos: cambios.menos).font(Estilo.mono(12))
                }
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
            }
            DatosDelRepaso(tarea: tarea, modelos: modelos, irA: nil)
        }
    }

    private var verlo: some View {
        apartado(TextosTareas.t("resumen.verlo")) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                ForEach(resultados) { uno in
                    Button { visto = uno } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(uno.clase.icono).accessibilityHidden(true)
                            Text(uno.nombre).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(uno.ruta)
                }
            }
        }
    }

    private func buscarResultados() async {
        guard let copia = tarea.copia, let arbol = tarea.arbol, tarea.fase != .descartada else { return resultados = [] }
        resultados = await tareas.fichas.resultados(copia: copia, arbol: arbol)
    }

    // MARK: Mientras espera

    /// Por qué no ha empezado y cómo cambiarlo.
    @ViewBuilder private var espera: some View {
        if case .enEspera(motivo: "tras") = tarea.fase, let anterior = PresentacionTareas.anterior(a: tarea, entre: tareas.tareas) {
            apartado(TextosTareas.t("cadena.titulo")) {
                Button(TextosTareas.entreComillas(anterior.titulo)) { hacer(.irA(anterior.id)) }.buttonStyle(EnlaceRevision())
                CasillaSeguirSola(sola: tarea.sigueSola, anterior: anterior.titulo,
                                  motivo: OpcionesTarea.porQueNoSola(tras: tarea.tras, carpeta: tarea.carpeta, entre: tareas.tareas)) { sola in
                    hacer(sola ? .seguirSola : .esperar)
                }
            }
        }
    }

    @ViewBuilder private var loPedido: some View {
        if let encargo, encargo != tarea.titulo {
            apartado(TextosTareas.t("resumen.pedido")) {
                // Solo el principio: medir un texto enorme pararía la ventana.
                Text(encargo.prefix(4_000)).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true).seleccionBrida()
            }
        }
    }

    private func apartado(_ titulo: String, @ViewBuilder _ contenido: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
            contenido()
        }
    }
}

/// Los pasos que ha dado una tarea, del más antiguo al último.
struct PasosDeLaTarea: View {
    let pasos: TareaBrida.Pasos
    /// En la columna caben menos, y en una línea.
    var enColumna = false

    private static let enLaColumna = 8
    private var visibles: [TareaBrida.Pasos.Paso] { enColumna ? pasos.lista.suffix(Self.enLaColumna) : pasos.lista }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if !pasos.cuenta || pasos.lista.isEmpty {
                Text(PresentacionPasos.ultimo(pasos)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
            } else {
                if pasos.hayMas || visibles.count < pasos.lista.count {
                    Text(TextosTareas.t("pasos.recorte", FormatoNumeros.entero(visibles.count))).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                // No tienen otra identidad que su sitio.
                ForEach(Array(visibles.enumerated()), id: \.offset) { _, paso in fila(paso) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func fila(_ paso: TareaBrida.Pasos.Paso) -> some View {
        let detalle = PresentacionPasos.detalle(paso)
        return HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(PresentacionPasos.verbo(paso)).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .frame(width: Estilo.escalado(64), alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(detalle).font(Estilo.mono(12)).foregroundStyle(Estilo.textoCuerpo)
                    .lineLimit(enColumna ? 1 : 3).truncationMode(.middle).tooltipBrida(detalle).seleccionBrida()
                if paso.mal { Text(TextosTareas.t("paso.mal")).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PresentacionPasos.frase(paso))
    }
}

/// Las pruebas y la lectura de otro modelo, con cada pega en su sitio.
struct DatosDelRepaso: View {
    let tarea: TareaBrida
    let modelos: ModelosTrabajar
    /// Va a un archivo y, si se dice, a su línea. Nil donde no se ven los cambios.
    let irA: ((String, Int?) -> Void)?
    /// Los archivos a los que se puede ir.
    var cambiados: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let pruebas = tarea.repaso?.pruebas { deLasPruebas(pruebas) }
            if let lectura = tarea.repaso?.lectura { deLaLectura(lectura) }
            if tarea.repaso == nil {
                frase(TextosTareas.t(tarea.conRepaso ? "repaso.aun-no" : "repaso.apagado"), .neutro)
            }
        }
    }

    @ViewBuilder private func deLasPruebas(_ pruebas: RepasoTarea.Pruebas) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if let dicho = PresentacionTareas.pruebas(pruebas) {
                frase(dicho, PresentacionTareas.tono(pruebas))
            }
            if let matiz = PresentacionTareas.matiz(pruebas) { frase(matiz, .espera) }
            if let irA {
                ForEach(pruebas.cambiadas.filter(cambiados.contains), id: \.self) { ruta in
                    Button(PresentacionComentario.nombreVisible(RutaRevision.nombre(ruta))) { irA(ruta, nil) }.buttonStyle(EnlaceRevision()).tooltipBrida(ruta)
                }
            }
            if let orden = pruebas.orden {
                Text(orden).font(Estilo.codigo(11)).foregroundStyle(Estilo.textoSecundario).lineLimit(2).truncationMode(.middle).tooltipBrida(orden)
            }
            if pruebas.de == .tarea { frase(TextosTareas.t("pruebas.de-la-tarea"), .espera) }
            if let salida = pruebas.salida, !salida.isEmpty {
                DesplegableBrida(TextosTareas.t("pruebas.salida"), secundario: true) {
                    Text(salida.suffix(4_000)).font(Estilo.codigo(11)).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
                        .seleccionBrida()
                        .padding(Estilo.espacioControl)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Estilo.relleno, in: Estilo.forma(.control))
                }
            }
        }
    }

    @ViewBuilder private func deLaLectura(_ lectura: RepasoTarea.Lectura) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let dicho = PresentacionTareas.lectura(lectura, nombre: modelos.nombre) { frase(dicho, PresentacionTareas.tono(lectura)) }
            // Le tocaba a otro modelo y no se ha podido.
            if lectura.resumen != nil || !lectura.pegas.isEmpty, let porque = lectura.frase { frase(porque, .neutro) }
            if lectura.mismo { frase(TextosTareas.t("lectura.mismo"), .neutro) }
            ForEach(Array(lectura.pegas.enumerated()), id: \.offset) { _, pega in
                VStack(alignment: .leading, spacing: 2) {
                    Text(pega.que).font(Estilo.descripcion).foregroundStyle(Estilo.textoEnfasis).fixedSize(horizontal: false, vertical: true)
                    let sitio = TextosTareas.t("lectura.sitio", PresentacionComentario.nombreVisible(RutaRevision.nombre(pega.archivo)), FormatoNumeros.entero(pega.linea))
                    HStack(spacing: Estilo.espacioControl) {
                        if pega.grave { Text(TextosTareas.t("lectura.grave")).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError) }
                        if let irA {
                            Button(sitio) { irA(pega.archivo, pega.linea) }.buttonStyle(EnlaceRevision())
                        } else {
                            Text(sitio).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func frase(_ texto: String, _ tono: EstadoTarea.Tono) -> some View {
        Text(texto).font(Estilo.descripcion)
            .foregroundStyle(tono == .neutro ? Estilo.textoCuerpo : EstadoTarea(titulo: "", tono: tono, icono: .informacion).color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Lo que pregunta el agente: sus respuestas a un clic, o la que escriba la persona.
struct PreguntaDeTarea: View {
    let pregunta: TareaBrida.Pregunta
    let quedan: Int
    let ocupada: Bool
    /// `true` si la respuesta ha llegado.
    let contestar: (String) async -> Bool
    @State private var texto = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(pregunta.texto).font(Estilo.cuerpo).foregroundStyle(Estilo.texto).fixedSize(horizontal: false, vertical: true).seleccionBrida()
            if !pregunta.opciones.isEmpty {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    ForEach(pregunta.opciones, id: \.self) { opcion in
                        Button(opcion) { mandar(opcion) }.buttonStyle(.bridaSecundario).disabled(ocupada)
                    }
                }
            }
            CampoMultilineaBrida(TextosTareas.t(pregunta.opciones.isEmpty ? "pregunta.indicacion" : "pregunta.otra"), texto: $texto, maximoLineas: 6, tomaElFoco: true) { mandar(texto) }
                .accessibilityLabel(TextosTareas.t("pregunta.indicacion"))
            HStack {
                if quedan > 0 { Text(TextosTareas.t("pregunta.quedan", FormatoNumeros.entero(quedan))).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario) }
                Spacer(minLength: 0)
                Button(TextosTareas.t("pregunta.mandar")) { mandar(texto) }.buttonStyle(.bridaPrimario).disabled(ocupada || texto.allSatisfy(\.isWhitespace))
            }
        }
        .padding(Estilo.espacioTarjeta)
        .cajaBrida(borde: Estilo.estadoTrabajando)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosTareas.t("estado.pregunta"))
    }

    private func mandar(_ respuesta: String) {
        guard !ocupada, !respuesta.allSatisfy(\.isWhitespace) else { return }
        Task { if await contestar(respuesta) { texto = "" } }
    }
}

/// «Seguir sola», con lo que pasará en cada caso. Si no puede, por qué.
struct CasillaSeguirSola: View {
    let sola: Bool
    let anterior: String
    let motivo: String?
    let cambiar: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            InterruptorBrida(TextosTareas.t("cadena.casilla"), activo: Binding(get: { sola && motivo == nil }, set: cambiar)).disabled(motivo != nil)
            Text(motivo ?? TextosTareas.t(sola ? "cadena.casilla.si" : "cadena.casilla.no", NombreCorto.de(anterior, letras: 48)))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension OpcionesTarea {
    /// Por qué no puede empezar desde la copia de la anterior, o nil si puede.
    static func porQueNoSola(tras: [UUID], carpeta: String, entre todas: [TareaBrida]) -> String? {
        if tras.count > 1 { return TextosTareas.t("cadena.casilla.varias") }
        if let anterior = tras.first.flatMap({ id in todas.first { $0.id == id } }), !CarpetaDeVerdad.son(anterior.carpeta, carpeta) { return TextosTareas.t("cadena.casilla.otra-carpeta") }
        return nil
    }
}
