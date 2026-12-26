//
//  VistaComparar.swift — comparar respuestas al mismo prompt, lado a lado
//
//  2–4 columnas con combinación propia de modelo y perfil, streaming simultáneo,
//  métricas reales por columna (indicando cuándo las calcula Brida), parada
//  independiente, copia, votación, nota y guardado automático en el historial
//  con la etiqueta «comparación».
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaComparar: View {
    @Environment(AlmacenApp.self) private var almacenApp
    @Bindable var almacen: AlmacenComparacion
    @State private var mostrandoHistorial = false
    @State private var copiado: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            barraSuperior
            ReglaBrida()
            zonaColumnas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let bloqueo = almacen.bloqueoRAM {
                ReglaBrida()
                avisoBloqueoRAM(bloqueo)
            }
            ReglaBrida()
            compositor
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            configurarCargadorSiFalta()
            sincronizarInventario()
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.capturaComparar() {
                almacen.prepararCaptura(escenario: escenario)
                return
            }
#endif
            await almacen.cargar()
        }
        .onChange(of: almacenApp.inventario.valor?.count ?? 0) { _, _ in sincronizarInventario() }
        .onChange(of: almacenApp.filasPerfiles.count) { _, _ in sincronizarInventario() }
        .hojaBrida(isPresented: Binding(
            get: { almacen.confirmacionPendiente != nil },
            set: { if !$0 { almacen.cancelarConfirmacionCarga() } }
        ), titulo: TextosZona02a.t("zona02a.compararvistacompararswift.001")) {
            if let confirmacion = almacen.confirmacionPendiente {
                hojaConfirmacionCarga(confirmacion)
            }
        }
        .hojaBrida(isPresented: $mostrandoHistorial, titulo: TextosZona02a.t("zona02a.compararvistacompararswift.027"), anchoMaximo: 760) {
            hojaHistorialComparaciones
        }
    }

    // MARK: - Sincronización con AlmacenApp y cargador confirmado

    private func configurarCargadorSiFalta() {
        guard almacen.cargadorModeloConfirmado == nil else { return }
        let app = almacenApp
        almacen.cargadorModeloConfirmado = { modeloId in
            let preparada = try await app.clienteAcciones.prepararCarga(.cargar, id: modeloId)
            guard let huella = preparada.respuesta.confirmacion?.huella, !huella.isEmpty else {
                throw ErrorComparacion.transporte(TextosZona02a.t("zona02a.compararvistacompararswift.002", String(describing: (NombreModelo.presentable(modeloId)))))
            }
            let accion = AccionFirmableBrida.modeloCargar.rawValue
            let humana = ConfirmacionHumana.trasClicExplicito(accion: accion, huella: huella)
            let firma = try await app.firmador.firmar(accion: accion, huella: huella, confirmacion: humana)
            let trabajo = try await app.clienteAcciones.confirmarCarga(.cargar, id: modeloId, huella: huella, firma: firma)
            if let jobId = trabajo.jobId, !jobId.isEmpty {
                await app.seguirCarga()
                let limite = Date().addingTimeInterval(600)
                while Date() < limite {
                    let estado = try await app.clienteAcciones.estadoTrabajo(jobId: jobId)
                    await app.leerEstadoCargas()
                    switch estado.estado {
                    case .completado:
                        if let aplazado = estado.aplazado, !aplazado.motivo.isEmpty {
                            throw ErrorComparacion.transporte(aplazado.motivo)
                        }
                        await app.refrescarTrasCarga()
                        return
                    case .fallido, .cancelado, .error:
                        let detalle = estado.paso ?? TextosZona02a.t("zona02a.compararvistacompararswift.003", String(describing: (NombreModelo.presentable(modeloId))))
                        throw ErrorComparacion.transporte(detalle)
                    case .aceptado, .ejecutando, .cancelando:
                        try await Task.sleep(for: .seconds(2))
                    }
                }
                throw ErrorComparacion.transporte(TextosZona02a.t("zona02a.compararvistacompararswift.004", String(describing: (NombreModelo.presentable(modeloId)))))
            }
            await app.refrescarTrasCarga()
        }
    }

    private func sincronizarInventario() {
        let filas = almacenApp.inventario.valor ?? []
        let entradas = filas.map { fila in
            GuardiaCargaComparacion.EntradaModelo(
                id: fila.id,
                nombre: NombreModelo.presentable(fila.id),
                activo: fila.modelo.activo,
                memoriaPrevistaGib: fila.memoriaPrevistaGib,
                motor: fila.modelo.motor
            )
        }
        var perfiles: [String: ParametrosChatPerfil] = [:]
        for fila in almacenApp.filasPerfiles {
            if let params = almacenApp.parametrosParaChat(modelo: fila.id) {
                perfiles[fila.id] = params
            }
        }
        let ramLibre: Double? = almacenApp.inicio.valor.flatMap { salud in
            salud.memoriaUsadaGib.map { max(0, salud.ramTotalGib - $0) }
        }
        var servicios: [String] = []
        if let servidores = almacenApp.ultimasFuentesInventario?.estado.endpointsVivos {
            for srv in servidores where srv.origen == "compartido" {
                servicios.append("\(NombreModelo.presentable(srv.idModelo)) (:\(srv.puerto))")
            }
        }
        if !almacen.modelosGateway.isEmpty {
            servicios.append(TextosZona02a.t("zona02a.compararvistacompararswift.028", String(ServidorGestor.vigente("omp").puerto)))
        }
        almacen.sincronizarConInventario(
            inventario: entradas,
            ramDisponibleGib: ramLibre,
            serviciosCompartidos: servicios,
            perfiles: perfiles
        )
    }

    // MARK: - Barra superior

    private var barraSuperior: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(resumenGateway)
                .font(Estilo.procedencia)
                .foregroundStyle(almacen.errorGateway != nil ? Estilo.estadoTrabajando : Estilo.textoSecundario)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Estilo.espacioControl)
            if almacen.guardadaEnHistorial {
                Text(TextosZona02a.t("comparar.etiqueta"))
                    .font(Estilo.etiqueta)
                    .foregroundStyle(Estilo.textoEnfasis)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityLabel(TextosZona02a.t("comparar.etiqueta.accesible"))
            }
            Button {
                almacen.cargarComparacionesDelHistorial()
                mostrandoHistorial = true
            } label: {
                Text(TextosZona02a.t("comparar.guardadas", String(almacen.comparacionesGuardadas.count)))
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02a.t("comparar.abrir-historial"))

            Button {
                almacen.anadirColumna()
            } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.anadirElemento)
                    Text(TextosZona02a.t("zona02a.compararvistacompararswift.005", String(describing: (almacen.columnas.count)), String(describing: (AlmacenComparacion.maximoColumnas))))
                }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(!almacen.puedeAnadirColumna)
            .accessibilityLabel(TextosZona02a.t("comparar.anadir-columna"))

            if almacen.hayStreamingEnCurso {
                Button {
                    almacen.detenerTodas()
                } label: {
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.detenerTrabajo)
                        Text(TextosZona02a.t("comparar.detener-todo"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("comparar.detener-todo.etiqueta"))
            } else if !almacen.ultimoPromptEnviado.isEmpty {
                Button(TextosZona02a.t("comparar.nueva")) {
                    almacen.nuevaComparacion()
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("comparar.nueva.etiqueta"))
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
    }

    private var resumenGateway: String {
        if almacen.cargandoModelos {
            return TextosZona02a.t("zona02a.compararvistacompararswift.006")
        }
        if let error = almacen.errorGateway {
            return TextosZona02a.t("zona02a.compararvistacompararswift.007", String(describing: (error)))
        }
        if almacen.modelosGateway.isEmpty {
            return TextosZona02a.t("zona02a.compararvistacompararswift.008")
        }
        return TextosZona02a.t("zona02a.compararvistacompararswift.009", String(describing: (FormatoNumeros.plural(almacen.modelosGateway.count, TextosZona02a.t("zona02a.compararvistacompararswift.033"), TextosZona02a.t("zona02a.compararvistacompararswift.034")))))
    }

    // MARK: - Rejilla responsiva de 2–4 columnas

    private var zonaColumnas: some View {
        GeometryReader { geo in
            let anchoUtil = max(320, geo.size.width - Estilo.espacioMargen * 2)
            let numCols = Self.columnasPorFila(total: almacen.columnas.count, anchoDisponible: anchoUtil)
            let filas = Self.agruparEnFilas(almacen.columnas, porFila: numCols)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    if !almacen.ultimoPromptEnviado.isEmpty {
                        bandaPromptEnviado
                    }
                    ForEach(Array(filas.enumerated()), id: \.offset) { indiceFila, fila in
                        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                            ForEach(fila) { columna in
                                let numero = (almacen.columnas.firstIndex(where: { $0.id == columna.id }) ?? 0) + 1
                                ColumnaComparacionVista(
                                    numero: numero,
                                    columna: bindingColumna(columna.id),
                                    modelos: almacen.modelosParaSelector,
                                    perfilActivoModelo: almacen.perfilesPorModelo[columna.modeloId],
                                    puedeQuitar: almacen.puedeQuitarColumna,
                                    copiado: copiado,
                                    alQuitar: { almacen.quitarColumna(id: columna.id) },
                                    alDetener: { almacen.detener(columnaID: columna.id) },
                                    alCopiar: { clave, texto in copiarAlPortapapeles(clave: clave, texto: texto) },
                                    alVotar: { voto in almacen.votar(columnaID: columna.id, voto: voto) },
                                    alCambiarNota: { nota in almacen.actualizarNota(columnaID: columna.id, nota: nota) }
                                )
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .id(indiceFila)
                    }
                }
                .padding(.horizontal, Estilo.espacioMargen)
                .padding(.vertical, Estilo.espacioTarjeta)
            }
            .barrasBrida()
        }
    }

    /// 2 columnas siempre lado a lado; 3–4 columnas lado a lado si caben ≥ 250 pt por columna
    /// (1440 y 1920), o en 2 columnas por fila en anchos estrechos (1100) para evitar recortes.
    static func columnasPorFila(total: Int, anchoDisponible: CGFloat) -> Int {
        guard total > 2 else { return max(1, total) }
        let minimoPorColumna: CGFloat = 250
        let espacio: CGFloat = Estilo.espacioGrupo
        let necesario = CGFloat(total) * minimoPorColumna + CGFloat(total - 1) * espacio
        return anchoDisponible >= necesario ? total : 2
    }

    private static func agruparEnFilas(_ columnas: [ColumnaComparacion], porFila: Int) -> [[ColumnaComparacion]] {
        let paso = max(1, porFila)
        return stride(from: 0, to: columnas.count, by: paso).map { i in
            Array(columnas[i..<min(i + paso, columnas.count)])
        }
    }

    private var bandaPromptEnviado: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("zona02a.compararvistacompararswift.010"))
            Text(almacen.ultimoPromptEnviado)
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.texto)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .seleccionBrida()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Estilo.espacioGrupo)
        .padding(.vertical, Estilo.espacioControl)
        .cajaBrida()
    }

    private func bindingColumna(_ id: UUID) -> Binding<ColumnaComparacion> {
        Binding(
            get: {
                almacen.columnas.first(where: { $0.id == id })
                    ?? ColumnaComparacion(id: id, modeloId: "")
            },
            set: { nuevo in
                guard let i = almacen.columnas.firstIndex(where: { $0.id == id }) else { return }
                almacen.columnas[i] = nuevo
            }
        )
    }

    // MARK: - Aviso de bloqueo por RAM

    private func avisoBloqueoRAM(_ bloqueo: BloqueoRAMComparacion) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
            Text(bloqueo.motivo)
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.estadoTrabajando)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
        .background(Estilo.superficie)
    }

    // MARK: - Compositor inferior fijo

    private var compositor: some View {
        HStack(alignment: .bottom, spacing: Estilo.espacioControl) {
            CampoMultilineaBrida(
                TextosZona02a.t("zona02a.compararvistacompararswift.011"),
                texto: $almacen.prompt,
                alEnviar: { almacen.solicitarEnvio() }
            )
            .accessibilityLabel(TextosZona02a.t("comparar.prompt.etiqueta"))
            Button(TextosZona02a.t("comparar.comparar")) {
                almacen.solicitarEnvio()
            }
            .buttonStyle(.bridaPrimario)
            .disabled(!almacen.puedeEnviar)
            .accessibilityLabel(TextosZona02a.t("comparar.enviar.etiqueta"))
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioGrupo)
    }

    // MARK: - Hoja de confirmación de carga (memoria + servicios compartidos)

    private func hojaConfirmacionCarga(_ confirmacion: ConfirmacionCargaComparacion) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02a.t("comparar.confirmar-carga"))
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ForEach(confirmacion.modelos) { modelo in
                    HStack {
                        Text(NombreModelo.visible(modelo.nombre).nombre)
                            .font(Estilo.mono(13))
                            .foregroundStyle(Estilo.textoEnfasis)
                        Spacer(minLength: Estilo.espacioControl)
                        Text(modelo.memoriaEstimadaGib.map(FormatoNumeros.gib) ?? TextosZona02a.t("zona02a.compararvistacompararswift.012"))
                            .font(Estilo.procedencia)
                            .foregroundStyle(Estilo.textoSecundario)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)
                    ReglaBrida()
                }
            }

            HStack(spacing: Estilo.espacioTarjeta) {
                if let total = confirmacion.memoriaTotalEstimadaGib {
                    Text(TextosZona02a.t("comparar.memoria-estimada", FormatoNumeros.gib(total)))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoEnfasis)
                        .monospacedDigit()
                }
                if let libre = confirmacion.ramDisponibleGib {
                    Text(TextosZona02a.t("zona02a.compararvistacompararswift.013", String(describing: (FormatoNumeros.gib(libre)))))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .monospacedDigit()
                }
            }

            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                Text(confirmacion.avisoServiciosCompartidos)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Estilo.espacioControl)
            .background(Estilo.relleno, in: Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }

            HStack {
                Button(TextosZona02a.t("comun.cancelar")) {
                    almacen.cancelarConfirmacionCarga()
                }
                .buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comparar.confirmar-cargar")) {
                    Task { await almacen.confirmarCargaYEnviar() }
                }
                .buttonStyle(.bridaPrimario)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(minWidth: 440, maxWidth: 540, alignment: .topLeading)
    }

    // MARK: - Hoja de comparaciones guardadas

    private var hojaHistorialComparaciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if almacen.comparacionesGuardadas.isEmpty {
                Text(TextosZona02a.t("comparar.sin-historial"))
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Estilo.espacioTarjeta)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(almacen.comparacionesGuardadas) { item in
                            Button {
                                almacen.restaurar(item)
                                mostrandoHistorial = false
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: Estilo.espacioControl) {
                                        Text(item.titulo)
                                            .font(Estilo.mono(13))
                                            .foregroundStyle(Estilo.textoEnfasis)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        Text(TextosZona02a.t("zona02a.compararvistacompararswift.014", String(describing: (item.comparacion?.columnas.count ?? 2))))
                                            .font(Estilo.procedencia)
                                            .foregroundStyle(Estilo.textoSecundario)
                                            .monospacedDigit()
                                    }
                                    Text(FormatoNumeros.fechaAbreviada(item.actualizada))
                                        .font(Estilo.procedencia)
                                        .foregroundStyle(Estilo.textoSecundario)
                                }
                                .padding(.vertical, Estilo.espacioControl)
                                .padding(.horizontal, Estilo.espacioTarjeta)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                            ReglaBrida()
                        }
                    }
                }
                .barrasEnMargenBrida()
                .frame(maxHeight: 420)
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cerrar")) { mostrandoHistorial = false }
                    .buttonStyle(.bridaSecundario)
            }
            .padding(.horizontal, Estilo.espacioTarjeta)
            .padding(.bottom, Estilo.espacioTarjeta)
        }
        .frame(minWidth: 460, maxWidth: 680, alignment: .topLeading)
    }

    private func copiarAlPortapapeles(clave: String, texto: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
        copiado = clave
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiado == clave { copiado = nil }
        }
    }
}

// MARK: - Columna individual (límite de invalidación por columna)

private struct ColumnaComparacionVista: View {
    let numero: Int
    @Binding var columna: ColumnaComparacion
    let modelos: [ModeloGatewayComparacion]
    let perfilActivoModelo: ParametrosChatPerfil?
    let puedeQuitar: Bool
    let copiado: String?
    let alQuitar: () -> Void
    let alDetener: () -> Void
    let alCopiar: (_ clave: String, _ contenido: String) -> Void
    let alVotar: (VotoColumnaComparacion) -> Void
    let alCambiarNota: (String) -> Void

    @State private var mostrandoNota = false

    private var opcionesModelos: [(String, String)] {
        if modelos.isEmpty {
            return columna.modeloId.isEmpty ? [] : [(columna.modeloId, NombreModelo.presentable(columna.modeloId))]
        }
        var lista = modelos.map { ($0.id, NombreModelo.visible($0.nombre).conInsignias) }
        if !columna.modeloId.isEmpty, !lista.contains(where: { $0.0 == columna.modeloId }) {
            lista.insert((columna.modeloId, NombreModelo.presentable(columna.modeloId)), at: 0)
        }
        return lista
    }

    private var claveCopiaColumna: String { "comp-\(columna.id.uuidString)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cabecera
            ReglaBrida()
            barraMetricasYEstado
            ReglaBrida()
            cuerpoRespuesta
                .frame(maxHeight: .infinity, alignment: .topLeading)
            ReglaBrida()
            pieAcciones
        }
        .background(Estilo.superficie, in: Estilo.forma(.control))
        .overlay {
            Estilo.forma(.control).strokeBorder(
                columna.voto == .positiva ? Estilo.acento : Estilo.linea,
                lineWidth: columna.voto == .positiva ? 2 : 1
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("zona02a.compararvistacompararswift.015", String(describing: (numero)), String(describing: (NombreModelo.presentable(columna.modeloId))), String(describing: (columna.perfil.titulo))))
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioMicro) {
                Text(String(format: "%02d", numero))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
                MenuBrida(
                    TextosZona02a.t("zona02a.compararvistacompararswift.016"),
                    opciones: opcionesModelos,
                    seleccion: Binding(
                        get: { columna.modeloId },
                        set: { columna.modeloId = $0 }
                    ),
                    mostrarEtiqueta: false
                )
                .disabled(columna.estado.enCurso)
                .accessibilityLabel(TextosZona02a.t("comparar.modelo-columna", String(numero)))
                Spacer(minLength: 0)
                if puedeQuitar {
                    Button(action: alQuitar) {
                        IconoPixel(.quitarElemento)
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02a.t("comparar.quitar-columna", String(numero)))
                    .accessibilityLabel(TextosZona02a.t("comparar.quitar-columna", String(numero)))
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                MenuBrida(
                    TextosZona02a.t("zona02a.compararvistacompararswift.017"),
                    opciones: PerfilColumnaComparacion.opcionesMenu,
                    seleccion: Binding(
                        get: { columna.perfil.clave },
                        set: { columna.perfil = PerfilColumnaComparacion(clave: $0) }
                    ),
                    mostrarEtiqueta: false
                )
                .disabled(columna.estado.enCurso)
                .accessibilityLabel(TextosZona02a.t("comparar.perfil-columna", String(numero)))
                Text(columna.perfil.resumenCorto(perfilActivo: perfilActivoModelo))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(Estilo.espacioGrupo)
    }

    private var barraMetricasYEstado: some View {
        HStack(spacing: Estilo.espacioControl) {
            if columna.estado.enCurso {
                InsigniaBrida(TextosZona02a.t("zona02a.compararvistacompararswift.018"), tono: .trabajando)
                Spacer(minLength: 0)
                Button(action: alDetener) {
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.detenerTrabajo)
                        Text(TextosZona02a.t("zona02a.compararvistacompararswift.019"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("comparar.parar-columna", String(numero)))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(TextosZona02a.t("zona02a.compararvistacompararswift.020", String(describing: (columna.metricas?.textoTTFTComparacion ?? FilasMetricasChatVLM.sinDato))))
                            .font(Estilo.procedencia)
                            .foregroundStyle(Estilo.textoEnfasis)
                            .monospacedDigit()
                        Text("·")
                            .font(Estilo.procedencia)
                            .foregroundStyle(Estilo.textoSecundario)
                        Text(columna.metricas?.textoDecodeComparacion ?? FilasMetricasChatVLM.sinDato)
                            .font(Estilo.procedencia)
                            .foregroundStyle(Estilo.textoEnfasis)
                            .monospacedDigit()
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(FilasMetricasChatVLM.descripcionAccesible(FilasMetricasChatVLM.filas(columna.metricas)))
                    if columna.estado == .detenido {
                        Text(TextosZona02a.t("comparar.detenida"))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.estadoTrabajando)
                    } else if columna.truncado {
                        Text(TextosZona02a.t("comparar.truncada"))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.estadoTrabajando)
                    } else if case let .error(msg) = columna.estado {
                        Text(msg)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.estadoError)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Estilo.espacioGrupo)
        .padding(.vertical, Estilo.espacioControl)
        .background(Estilo.relleno)
    }

    private var cuerpoRespuesta: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if !columna.razonamiento.isEmpty {
                    DesplegableBrida(TextosZona02a.t("zona02a.compararvistacompararswift.021")) {
                        Text(columna.razonamiento)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .seleccionBrida()
                    }
                }
                if !columna.texto.isEmpty {
                    VistaMarkdownChatVLM(
                        texto: columna.texto,
                        clave: claveCopiaColumna,
                        enCurso: columna.estado.enCurso,
                        copiado: copiado,
                        copiar: alCopiar
                    )
                } else if columna.estado.enCurso {
                    Text(TextosZona02a.t("zona02a.compararvistacompararswift.022"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                } else if case let .error(msg) = columna.estado {
                    Text(msg)
                        .font(Estilo.cuerpo)
                        .foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                } else if columna.estado == .esperandoConfirmacion {
                    Text(TextosZona02a.t("comparar.requiere-confirmacion"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !columna.razonamiento.isEmpty {
                    Text(TextosZona02a.t("comparar.agotada-razonamiento"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(TextosZona02a.t("comparar.escribe-prompt"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Estilo.espacioGrupo)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .barrasBrida()
        .frame(minHeight: 220, maxHeight: 380)
    }

    private var pieAcciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioMicro) {
                    botonCopiar.fixedSize(horizontal: true, vertical: false)
                    botonPreferida.fixedSize(horizontal: true, vertical: false)
                    botonDescartar.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: Estilo.espacioMicro)
                    botonNota.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    HStack(spacing: Estilo.espacioMicro) {
                        botonCopiar.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: Estilo.espacioMicro)
                        botonNota.fixedSize(horizontal: true, vertical: false)
                    }
                    HStack(spacing: Estilo.espacioMicro) {
                        botonPreferida.fixedSize(horizontal: true, vertical: false)
                        botonDescartar.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                    }
                }
            }

            if mostrandoNota || !columna.nota.isEmpty {
                // Multilínea: en 4 columnas a 1440 una sola línea recortaba la nota.
                CampoTextoBrida(
                    TextosZona02a.t("zona02a.compararvistacompararswift.023"),
                    texto: Binding(get: { columna.nota }, set: { alCambiarNota($0) }),
                    lineas: 1...4
                )
                .accessibilityLabel(TextosZona02a.t("comparar.nota-columna", String(numero)))
            }
        }
        .padding(Estilo.espacioGrupo)
    }

    private var botonCopiar: some View {
        Button {
            alCopiar(claveCopiaColumna, columna.texto)
        } label: {
            HStack(spacing: Estilo.espacioMicro) {
                IconoPixel(.copiar)
                Text(copiado == claveCopiaColumna ? TextosZona02a.t("zona02a.compararvistacompararswift.026") : TextosZona02a.t("zona02a.compararvistacompararswift.024"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(columna.texto.isEmpty)
        .accessibilityLabel(TextosZona02a.t("comparar.copiar-columna", String(numero)))
    }

    private var botonPreferida: some View {
        Button {
            alVotar(.positiva)
        } label: {
            HStack(spacing: Estilo.espacioMicro) {
                IconoPixel(.meGusta)
                Text(columna.voto == .positiva ? TextosZona02a.t("zona02a.compararvistacompararswift.029") : TextosZona02a.t("zona02a.compararvistacompararswift.030"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .foregroundStyle(columna.voto == .positiva ? Estilo.estadoActivo : Estilo.texto)
        .disabled(columna.texto.isEmpty && !columna.estado.enCurso)
        .accessibilityLabel(TextosZona02a.t("zona02a.compararvistacompararswift.025", String(describing: (numero))))
    }

    private var botonDescartar: some View {
        Button {
            alVotar(.negativa)
        } label: {
            Text(columna.voto == .negativa ? TextosZona02a.t("zona02a.compararvistacompararswift.031") : TextosZona02a.t("zona02a.compararvistacompararswift.032"))
        }
        .buttonStyle(.bridaSecundario)
        .foregroundStyle(columna.voto == .negativa ? Estilo.estadoError : Estilo.texto)
        .disabled(columna.texto.isEmpty && !columna.estado.enCurso)
        .accessibilityLabel(TextosZona02a.t("comparar.descartar-columna", String(numero)))
    }

    private var botonNota: some View {
        Button {
            mostrandoNota.toggle()
        } label: {
            Text(columna.nota.isEmpty ? TextosZona02a.t("comparar.nota") : TextosZona02a.t("comparar.nota-con-marca"))
        }
        .buttonStyle(.bridaSecundario)
        .accessibilityLabel(TextosZona02a.t("comparar.nota-columna.etiqueta", String(numero)))
    }
}
