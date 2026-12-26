//
//  VistaInspectorComfyUI.swift — flujos oficiales de ComfyUI e informe de un archivo
//
//  Vive dentro de Estudio. Una zona usa los flujos oficiales (`VistaFlujosComfyUI`);
//  la otra inspecciona un archivo elegido por la persona. Su informe muestra versión y esquema, grafo legible de nodos y
//  conexiones, nodos desconocidos, modelos contrastados con el inventario de Brida,
//  parámetros reconocidos/no reconocidos y recursos ausentes. Sin red, sin ejecución
//  y sin escritura salvo exportación explícita.
//

import GestorModelosCore
import SwiftUI

struct VistaInspectorComfyUI: View {
    @Bindable var almacen: AlmacenInspectorComfyUI
    var flujos: AlmacenFlujosComfyUI = .compartido
    let inventario: () -> [EntradaInventarioComfyUI]

    @Environment(EstadoSecciones.self) private var secciones
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }
    /// Modelo cuyo formulario de plan de `planificar` está abierto (su nombre de archivo), y los datos del
    /// origen.
    @State private var modeloB2Abierto: String?
    @State private var origenB2: AlmacenInspectorComfyUI.OrigenComfyUI = .huggingFace
    @State private var repoB2 = ""
    @State private var revisionB2 = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            SelectorBrida(opciones: [(ZonaComfyUI.oficiales, TextosZona02d.t("comfyui.flujo.zona-oficiales")),
                                     (ZonaComfyUI.archivo, TextosZona02d.t("comfyui.flujo.zona-archivo"))],
                          seleccion: $almacen.zona, etiquetaAccesible: TextosZona02d.t("comfyui.flujo.zona"))
            switch almacen.zona {
            case .oficiales:
                VistaFlujosComfyUI(almacen: flujos)
            case .archivo:
                if let mensajeError = almacen.error {
                    bloqueError(mensajeError)
                }
                if let informe = almacen.informe {
                    vistaInforme(informe)
                } else {
                    estadoVacio
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("estudio.comfyui-ayuda"))
        .task { await almacen.cargarListaCurada() }
    }

    // MARK: - Estado vacío

    private var estadoVacio: some View {
        PanelBrida(
            titulo: TextosZona02d.t("estudio.inspector-comfyui"),
            detalle: TextosZona02d.t("comfyui.vacio-detalle")
        ) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                HStack(spacing: Estilo.espacioControl) {
                    Button {
                        almacen.importarConPanel(inventario: inventario())
                    } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(.usarReceta)
                            Text(TextosZona02d.t("comfyui.importar-archivo"))
                        }
                    }
                    .buttonStyle(.bridaPrimario)
                    .accessibilityIdentifier("comfyui-importar-boton")

                    Text(TextosZona02d.t("comfyui.limites-resumen", FormatoNumeros.bytes(LimitesInspectorComfyUI.estandar.maxBytes)))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                }

                DesplegableBrida(TextosZona02d.t("comfyui.privacidad")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        Text(TextosZona02d.t("comfyui.privacidad-detalle"))
                            .font(Estilo.descripcion)
                            .foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(TextosZona02d.t("comfyui.formatos-detalle", FormatoNumeros.bytes(LimitesInspectorComfyUI.estandar.maxBytes)))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Error

    private func bloqueError(_ mensaje: String) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(.error)
                .foregroundStyle(Estilo.estadoError)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02d.t("comfyui.no-se-pudo-inspeccionar"))
                    .font(Estilo.mono(12))
                    .foregroundStyle(Estilo.texto)
                Text(mensaje)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02d.t("comfyui.importar-otro-archivo")) {
                almacen.importarConPanel(inventario: inventario())
            }
            .buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioGrupo)
        .cajaBrida(borde: Estilo.estadoError)
    }

    // MARK: - Informe de solo lectura

    @ViewBuilder
    private func vistaInforme(_ informe: InformeWorkflowComfyUI) -> some View {
        cabeceraInforme(informe)

        if informe.estadoEsquema == .parcial, !informe.motivosParcial.isEmpty {
            avisoParcial(informe.motivosParcial)
        }

        if let aviso = almacen.avisoExportacion {
            franjaMensaje(aviso, tono: Estilo.estadoActivo, icono: .aplicado)
        }
        if let errExp = almacen.errorExportacion {
            franjaMensaje(errExp, tono: Estilo.estadoError, icono: .error)
        }

        RejillaFilasIguales(minimo: 380, espacio: Estilo.espacioGrupo, maximoColumnas: 2) {
            panelModelos(informe)
            panelRecursosAusentes(informe)
        }

        if informe.modelos.contains(where: { $0.estado == .ausente }) {
            panelAcciones(informe)
        }

        panelGrafo(informe)
        panelParametros(informe)
    }

    private func cabeceraInforme(_ informe: InformeWorkflowComfyUI) -> some View {
        let presentes = informe.modelos.filter(\.estado.estaPresente).count
        let modelosAusentes = informe.recursosAusentes.filter { $0.tipo == .modeloAusente }.count
        let versionTexto = informe.versionDeclarada.map { TextosZona02d.t("comfyui.version", "\($0)") } ?? TextosZona02d.t("comfyui.sin-version")

        return PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        HStack(spacing: Estilo.espacioControl) {
                            Text(informe.nombreArchivo)
                                .font(Estilo.mono(15))
                                .foregroundStyle(Estilo.texto)
                                .lineLimit(1)
                                .tooltipBrida(informe.nombreArchivo)
                                .seleccionBrida()
                            InsigniaBrida(
                                informe.estadoEsquema.etiqueta,
                                tono: informe.estadoEsquema == .reconocido ? .activo : .aviso
                            )
                        }
                        HStack(spacing: Estilo.espacioControl) {
                            Text(TextosZona02d.t("comun.formato-dos-partes", "\(informe.formato.etiqueta)", "\(versionTexto)"))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                            Text("·")
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                            Text(TextosZona02d.t("comfyui.solo-lectura"))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                        }
                        // El aviso de redactados va en línea propia: junto a «Solo lectura» se
                        // partía a 900 pt y dejaba el separador suelto.
                        if informe.cadenasRedactadas > 0 {
                            Text(TextosZona02d.cantidad(informe.cadenasRedactadas,
                                                        uno: "comfyui.redactado-uno",
                                                        varios: "comfyui.redactado-otros"))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.estadoTrabajando)
                        }
                    }

                    Spacer(minLength: Estilo.espacioControl)

                    HStack(spacing: Estilo.espacioControl) {
                        Button(TextosZona02d.t("comfyui.importar-otro")) {
                            almacen.importarConPanel(inventario: inventario())
                        }
                        .buttonStyle(.bridaSecundario)

                        Button(TextosZona02d.t("comfyui.exportar-informe")) {
                            almacen.exportarInformeConPanel()
                        }
                        .buttonStyle(.bridaPrimario)
                        .accessibilityIdentifier("comfyui-exportar-boton")

                        Button(TextosZona02d.t("historial.limpiar")) {
                            almacen.limpiar()
                        }
                        .buttonStyle(.bridaSecundario)
                    }
                    // A 900 pt un nombre de archivo largo recortaba «Exportar informe…»; cede el nombre.
                    .fixedSize()
                }

                ReglaBrida()

                BarraCifrasBrida(cifras: [
                    CifraBarra(etiqueta: TextosZona02d.t("comfyui.nodos"), valor: "\(informe.nodos.count)"),
                    CifraBarra(etiqueta: TextosZona02d.t("harness.conexiones"), valor: "\(informe.conexiones.count)"),
                    CifraBarra(etiqueta: TextosZona02d.t("comfyui.desconocidos"), valor: "\(informe.nodosDesconocidos.count)"),
                    CifraBarra(etiqueta: TextosZona02d.t("comfyui.modelos-en-brida"), valor: "\(presentes)/\(informe.modelos.count)"),
                    CifraBarra(etiqueta: TextosZona02d.t("comfyui.ausentes"), valor: "\(modelosAusentes)"),
                ])
                ReglaBrida()
                bloquePlantilla(informe)
            }
        }
    }

    // MARK: - Acciones sobre modelos ausentes y plantilla

    private func panelAcciones(_ informe: InformeWorkflowComfyUI) -> some View {
        let ausentes = informe.modelos.filter { $0.estado == .ausente }
        return PanelBrida(
            titulo: TextosZona02d.t("comfyui.modelos-ausentes", "\(ausentes.count)"),
            detalle: TextosZona02d.t("comfyui.modelos-ausentes-detalle")
        ) {
            ListaBrida(ausentes) { modelo in
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(alignment: .center, spacing: Estilo.espacioControl) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(modelo.nombre)
                                .font(Estilo.mono(12))
                                .foregroundStyle(Estilo.texto)
                                .lineLimit(1)
                                .tooltipBrida(modelo.nombre)
                                .seleccionBrida()
                            Text(TextosZona02d.t("comfyui.modelo-rol", "\(modelo.rol)", "\(modelo.nodoTipo)", "\(modelo.nodoId)"))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                        }
                        Spacer(minLength: Estilo.espacioControl)
                        Button(TextosZona02d.t("comun.buscar")) { buscar(modelo) }
                            .buttonStyle(.bridaSecundario)
                        Button(TextosZona02d.t("comfyui.preparar-plan-b2")) { alternarPlanB2(modelo) }
                            .buttonStyle(.bridaSecundario)
                    }
                    if modeloB2Abierto == modelo.nombre {
                        formularioPlanB2(modelo)
                    }
                }
            }
        }
    }

    private func buscar(_ modelo: ModeloNombradoComfyUI) {
        secciones.solicitudControlUI = SolicitudControlUI(
            id: UUID(),
            seccion: ProveedorCatalogo.civitai.rawValue,
            consulta: modelo.terminoBusqueda,
            pestana: nil
        )
        if let destino = Seccion.todasPorId[ProveedorCatalogo.civitai.rawValue] {
            secciones.seleccionar(destino)
        }
    }

    private func alternarPlanB2(_ modelo: ModeloNombradoComfyUI) {
        if modeloB2Abierto == modelo.nombre {
            modeloB2Abierto = nil
        } else {
            modeloB2Abierto = modelo.nombre
            repoB2 = ""
            revisionB2 = ""
        }
    }

    private func formularioPlanB2(_ modelo: ModeloNombradoComfyUI) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            MenuBrida(
                TextosZona02d.t("comun.origen"),
                opciones: AlmacenInspectorComfyUI.OrigenComfyUI.allCases.map { (valor: $0, titulo: $0.etiqueta) },
                seleccion: $origenB2
            )
            CampoTextoBrida(
                origenB2 == .huggingFace ? TextosZona02d.t("comfyui.repo-hf") : TextosZona02d.t("comfyui.id-civitai"),
                texto: $repoB2
            )
            CampoTextoBrida(TextosZona02d.t("comfyui.revision-opcional"), texto: $revisionB2)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("comfyui.preparar")) {
                    Task { await prepararPlanB2(modelo) }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(almacen.preparandoPlanB2 || repoB2.trimmingCharacters(in: .whitespaces).isEmpty)
                if almacen.preparandoPlanB2 {
                    EtiquetaBrida(TextosZona02d.t("voz.preparando"))
                }
            }
            if let error = almacen.errorPlanB2 {
                franjaMensaje(error, tono: Estilo.estadoError, icono: .error)
            }
        }
    }

    private func prepararPlanB2(_ modelo: ModeloNombradoComfyUI) async {
        guard let resultado = await almacen.prepararPlanB2(
            modelo,
            origen: origenB2,
            repo: repoB2,
            revision: revisionB2
        ) else { return }
        descargas.registrarPlan(resultado.plan, entrada: resultado.entrada, titulo: modelo.nombre)
        modeloB2Abierto = nil
        if let destino = Seccion.todasPorId["descargas"] { secciones.seleccionar(destino) }
    }

    private func bloquePlantilla(_ informe: InformeWorkflowComfyUI) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let aviso = almacen.errorListaCurada {
                franjaMensaje(aviso, tono: Estilo.estadoTrabajando, icono: .aviso)
            }
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(informe.validado ? TextosZona02d.t("comfyui.listo-plantilla") : TextosZona02d.t("comfyui.no-listo-plantilla"))
                        .font(Estilo.cuerpo)
                        .foregroundStyle(Estilo.texto)
                    Text(textoMotivosPlantilla(informe))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Estilo.espacioControl)
                Button(TextosZona02d.t("comfyui.guardar-plantilla")) {
                    Task { await almacen.guardarComoPlantilla() }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(!informe.validado || almacen.listaCurada == nil || almacen.datosOriginales == nil || almacen.guardandoPlantilla)
            }
            if let guardada = almacen.plantillaGuardada {
                franjaMensaje(TextosZona02d.t("comfyui.plantilla-guardada", almacenamiento.enFrase, guardada), tono: Estilo.estadoActivo, icono: .aplicado)
            }
            if let error = almacen.errorPlantilla {
                franjaMensaje(error, tono: Estilo.estadoError, icono: .error)
            }
        }
    }

    private func textoMotivosPlantilla(_ informe: InformeWorkflowComfyUI) -> String {
        if informe.validado {
            return TextosZona02d.t("comfyui.copia-privada", almacenamiento.enFrase)
        }
        var motivos: [String] = []
        if informe.formato == .desconocido || informe.estadoEsquema != .reconocido {
            motivos.append(TextosZona02d.t("comfyui.motivo-esquema"))
        }
        let sinResolver = informe.nodosSinResolver.count
        if sinResolver > 0 {
            motivos.append(TextosZona02d.cantidad(sinResolver, uno: "comfyui.motivos-nodos-uno", varios: "comfyui.motivos-nodos-otros"))
        }
        let ausentes = informe.modelos.filter { $0.estado == .ausente }.count
        if ausentes > 0 {
            motivos.append(TextosZona02d.cantidad(ausentes, uno: "comfyui.motivos-modelos-uno", varios: "comfyui.motivos-modelos-otros"))
        }
        if informe.cadenasRedactadas > 0 { motivos.append(TextosZona02d.t("comfyui.motivo-redactados")) }
        if almacen.listaCurada == nil { motivos.append(TextosZona02d.t("comfyui.motivo-lista-curada")) }
        return TextosZona02d.t("comfyui.faltan", motivos.joined(separator: "; "))
    }

    private func avisoParcial(_ motivos: [String]) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso)
                .foregroundStyle(Estilo.estadoTrabajando)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02d.t("comfyui.lectura-parcial"))
                    .font(Estilo.mono(12))
                    .foregroundStyle(Estilo.texto)
                ForEach(motivos, id: \.self) { motivo in
                    Text(TextosZona02d.t("historial.vineta", "\(motivo)"))
                        .font(Estilo.descripcion)
                        .foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Estilo.espacioGrupo)
        .cajaBrida(borde: Estilo.estadoTrabajando)
    }

    private func franjaMensaje(_ texto: String, tono: Color, icono: IconoBrida) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(icono).foregroundStyle(tono)
            Text(texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoEnfasis)
            Spacer(minLength: 0)
        }
        .padding(Estilo.espacioGrupo)
        .cajaBrida(borde: tono)
    }

    // MARK: - Modelos y recursos ausentes

    private func panelModelos(_ informe: InformeWorkflowComfyUI) -> some View {
        PanelBrida(
            titulo: TextosZona02d.t("comfyui.modelos-nombrados", "\(informe.modelos.count)"),
            detalle: TextosZona02d.t("comfyui.modelos-nombrados-detalle")
        ) {
            if informe.modelos.isEmpty {
                Text(TextosZona02d.t("comfyui.sin-modelos"))
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                ListaBrida(informe.modelos) { modelo in
                    HStack(alignment: .center, spacing: Estilo.espacioControl) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(modelo.nombre)
                                .font(Estilo.mono(12))
                                .foregroundStyle(Estilo.texto)
                                .lineLimit(1)
                                .tooltipBrida(modelo.nombre)
                                .seleccionBrida()
                            Text(TextosZona02d.t("comfyui.modelo-rol", "\(modelo.rol)", "\(modelo.nodoTipo)", "\(modelo.nodoId)"))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                            if let coincidencia = modelo.estado.coincidencia {
                                Text(modelo.estado.estaPresente
                                     ? TextosZona02d.t("comfyui.inventario", "\(coincidencia)")
                                     : TextosZona02d.t("comfyui.raiz-similar", "\(coincidencia)"))
                                    .font(Estilo.ayuda)
                                    .foregroundStyle(modelo.estado.estaPresente ? Estilo.estadoActivo : Estilo.estadoTrabajando)
                            }
                        }
                        Spacer(minLength: Estilo.espacioControl)
                        InsigniaBrida(modelo.estado.etiqueta, tono: modelo.estado.estaPresente ? .activo : (modelo.estado == .ausente ? .error : .trabajando))
                    }
                }
            }
        }
    }

    private func panelRecursosAusentes(_ informe: InformeWorkflowComfyUI) -> some View {
        PanelBrida(
            titulo: TextosZona02d.t("comfyui.recursos-ausentes", "\(informe.recursosAusentes.count)"),
            detalle: TextosZona02d.t("comfyui.recursos-ausentes-detalle")
        ) {
            if informe.recursosAusentes.isEmpty {
                Text(TextosZona02d.t("comfyui.sin-recursos"))
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                ListaBrida(informe.recursosAusentes) { recurso in
                    HStack(alignment: .top, spacing: Estilo.espacioControl) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recurso.nombre)
                                .font(Estilo.mono(12))
                                .foregroundStyle(Estilo.texto)
                                .seleccionBrida()
                            Text(recurso.detalle)
                                .font(Estilo.ayuda)
                                .foregroundStyle(Estilo.textoSecundario)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Estilo.espacioControl)
                        InsigniaBrida(
                            recurso.tipo.etiqueta,
                            tono: recurso.tipo == .modeloAusente ? .error : .aviso
                        )
                    }
                }
            }
        }
    }

    // MARK: - Grafo legible

    private func panelGrafo(_ informe: InformeWorkflowComfyUI) -> some View {
        PanelBrida(
            titulo: TextosZona02d.t("comfyui.grafo-titulo"),
            detalle: TextosZona02d.t("comfyui.grafo-detalle")
        ) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                SelectorBrida(
                    opciones: [
                        (VistaGrafoComfyUI.conexiones, TextosZona02d.t("comfyui.conexiones", "\(informe.conexiones.count)")),
                        (VistaGrafoComfyUI.nodos, TextosZona02d.t("comfyui.nodos-conteo", "\(informe.nodos.count)")),
                        (VistaGrafoComfyUI.desconocidos, TextosZona02d.t("comfyui.desconocidos-conteo", "\(informe.nodosDesconocidos.count)")),
                    ],
                    seleccion: $almacen.vistaGrafo,
                    etiquetaAccesible: TextosZona02d.t("comfyui.grafo-accesible")
                )

                switch almacen.vistaGrafo {
                case .conexiones:
                    if informe.conexiones.isEmpty {
                        Text(TextosZona02d.t("comfyui.sin-conexiones"))
                            .font(Estilo.descripcion)
                            .foregroundStyle(Estilo.textoSecundario)
                    } else {
                        ListaBrida(informe.conexiones) { conexion in
                            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                                Text(TextosZona02d.t("comfyui.numero", "\(conexion.id)"))
                                    .font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.textoSecundario)
                                    .frame(minWidth: 36, alignment: .leading)
                                Text(conexion.resumenLegible)
                                    .font(Estilo.mono(12))
                                    .foregroundStyle(Estilo.textoEnfasis)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .seleccionBrida()
                                Spacer(minLength: 0)
                            }
                        }
                    }

                case .nodos:
                    ListaBrida(informe.nodos) { nodo in
                        HStack(alignment: .center, spacing: Estilo.espacioControl) {
                            Text(TextosZona02d.t("comfyui.numero", "\(nodo.id)"))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                                .frame(minWidth: 36, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: Estilo.espacioControl) {
                                    Text(nodo.tipo)
                                        .font(Estilo.mono(12))
                                        .foregroundStyle(Estilo.texto)
                                        .seleccionBrida()
                                    if let titulo = nodo.titulo, titulo != nodo.tipo {
                                        Text(TextosZona02d.t("motores.paso", "\(titulo)"))
                                            .font(Estilo.descripcion)
                                            .foregroundStyle(Estilo.textoSecundario)
                                    }
                                }
                                Text(TextosZona02d.t("comfyui.nodo-linea", "\(nodo.categoria)", "\(nodo.entradas)", "\(nodo.salidas)"))
                                    .font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.textoSecundario)
                            }
                            Spacer(minLength: Estilo.espacioControl)
                            if !nodo.conocido {
                                InsigniaBrida(TextosZona02d.t("x.estado.desconocido"), tono: .desconocido)
                            }
                        }
                    }

                case .desconocidos:
                    if informe.nodosDesconocidos.isEmpty {
                        Text(TextosZona02d.t("comfyui.todos-estandar"))
                            .font(Estilo.descripcion)
                            .foregroundStyle(Estilo.textoSecundario)
                    } else {
                        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                            Text(TextosZona02d.t("comfyui.nodos-personalizados"))
                                .font(Estilo.ayuda)
                                .foregroundStyle(Estilo.textoSecundario)
                            ForEach(informe.nodosDesconocidos, id: \.self) { tipo in
                                HStack(spacing: Estilo.espacioControl) {
                                    Text(tipo)
                                        .font(Estilo.mono(12))
                                        .foregroundStyle(Estilo.texto)
                                        .seleccionBrida()
                                    Spacer(minLength: 0)
                                    InsigniaBrida(TextosZona02d.t("x.estado.desconocido"), tono: .desconocido)
                                }
                                .padding(.vertical, Estilo.espacioMicro)
                                ReglaBrida()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Parámetros

    private func panelParametros(_ informe: InformeWorkflowComfyUI) -> some View {
        PanelBrida(
            titulo: TextosZona02d.t("comun.parametros"),
            detalle: TextosZona02d.t("comfyui.parametros-detalle")
        ) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                SelectorBrida(
                    opciones: [
                        (VistaParametrosComfyUI.reconocidos, TextosZona02d.t("comfyui.reconocidos", "\(informe.parametrosReconocidos.count)")),
                        (VistaParametrosComfyUI.noReconocidos, TextosZona02d.t("comfyui.no-reconocidos", "\(informe.parametrosNoReconocidos.count)")),
                    ],
                    seleccion: $almacen.vistaParametros,
                    etiquetaAccesible: TextosZona02d.t("comfyui.parametros-accesible")
                )

                let lista = almacen.vistaParametros == .reconocidos
                    ? informe.parametrosReconocidos
                    : informe.parametrosNoReconocidos

                if lista.isEmpty {
                    Text(almacen.vistaParametros == .reconocidos
                         ? TextosZona02d.t("comfyui.sin-parametros-reconocidos")
                         : TextosZona02d.t("comfyui.sin-parametros-desconocidos"))
                        .font(Estilo.descripcion)
                        .foregroundStyle(Estilo.textoSecundario)
                } else {
                    ListaBrida(lista) { param in
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(param.nombre)
                                    .font(Estilo.mono(12))
                                    .foregroundStyle(Estilo.texto)
                                Text(TextosZona02d.t("comfyui.param-nodo", "\(param.nodoTipo)", "\(param.nodoId)"))
                                    .font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.textoSecundario)
                            }
                            .frame(minWidth: 160, alignment: .leading)

                            Text(param.valor)
                                .font(Estilo.mono(12))
                                .foregroundStyle(Estilo.textoEnfasis)
                                .fixedSize(horizontal: false, vertical: true)
                                .seleccionBrida()
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }
}
