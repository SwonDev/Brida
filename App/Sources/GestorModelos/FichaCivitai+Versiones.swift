//
//  FichaCivitai+Versiones.swift — versión, archivos, palabras, datos y plan
//
//  Cambiar de versión actualiza archivos y palabras sin recargar. Un archivo
//  sin escaneo limpio se marca y dice por qué. «Planificar descarga» usa el
//  flujo de `planificar` existente con la versión y el archivo elegidos: el
//  backend revalida ese mismo archivo y no avisa de diferencias.
//

import GestorModelosCore
import SwiftUI

struct VersionesCivitai: View {
    let item: ItemCatalogo
    let version: VersionCivitai?
    let archivo: ArchivoVersionCivitai?
    @Binding var versionElegida: String?
    @Binding var archivoElegido: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            TituloBloqueCivitai(titulo: TextosZona02a.t("zona02a.fichacivitaiversionesswift.001"),
                                detalle: item.versionesCivitai.count > 1
                                    ? TextosZona02a.t("civitai.versiones.contador", FormatoNumeros.entero(item.versionesCivitai.count)) : nil)
            if item.versionesCivitai.isEmpty {
                Text(TextosZona02a.t("civitai.versiones.vacio"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            } else {
                if item.versionesCivitai.count > 1 {
                    MenuBrida(TextosZona02a.t("zona02a.fichacivitaiversionesswift.049"), opciones: Self.opciones(item.versionesCivitai),
                              seleccion: $versionElegida, ajustaAlAncho: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let version {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        if version.instalado == true {
                            InsigniaEstadoImagen(TextosZona02a.t("zona02a.fichacivitaiversionesswift.062"), color: Estilo.estadoActivo)
                                .accessibilityLabel(TextosZona02a.t("civitai.version.instalada"))
                        }
                        FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.002"), version.nombre ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.003"), anchoClave: 104)
                        FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.007"), version.baseModel ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.050"), anchoClave: 104)
                        FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.008"), PresentacionCatalogo.fecha(version.publicada), anchoClave: 104)
                        FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.009"), version.availability ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.051"), anchoClave: 104)
                        FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.010"),
                                       version.accesoAnticipado.map { $0 ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.011") : TextosZona02a.t("zona02a.fichacivitaiversionesswift.052") } ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.051"),
                                       anchoClave: 104)
                        if version.accesoAnticipado == true {
                            FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.012"), FormatoNumeros.fecha(texto: version.accesoAnticipadoHasta),
                                           anchoClave: 104)
                        }
                    }
                    DescripcionVersionCivitaiVista(item: item, version: version)
                    palabras(version.palabrasEntrenadas)
                    archivos(version)
                }
            }
        }
    }

    /// Títulos únicos (el menú los usa como identidad): si dos se repiten, llevan su id.
    static func opciones(_ versiones: [VersionCivitai]) -> [(valor: String?, titulo: String)] {
        var vistos: [String: Int] = [:]
        for version in versiones { vistos[titulo(version), default: 0] += 1 }
        var emitidos: [String: Int] = [:]
        return versiones.map { version in
            let base = titulo(version)
            emitidos[base, default: 0] += 1
            return (version.id as String?, (vistos[base] ?? 0) > 1 ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.013", String(describing: (base)), String(describing: (emitidos[base, default: 0]))) : base)
        }
    }

    /// Palabras sin repetir y como mucho 40: identidad estable para `ForEach`.
    static func unicas(_ lista: [String]) -> [String] {
        var vistas = Set<String>()
        return Array(lista.filter { !$0.isEmpty && vistas.insert($0).inserted }.prefix(40))
    }

    static func titulo(_ version: VersionCivitai) -> String {
        [version.nombre ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.014"), version.baseModel].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func palabras(_ lista: [String]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("zona02a.fichacivitaiversionesswift.015"))
            if lista.isEmpty {
                Text(TextosZona02a.t("civitai.version.palabras-vacio"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    ForEach(Self.unicas(lista), id: \.self) { palabra in
                        FichaPalabraCivitai(palabra: palabra)
                    }
                }
            }
        }
    }

    private func archivos(_ version: VersionCivitai) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02a.t("zona02a.fichacivitaiversionesswift.016")).padding(.bottom, Estilo.espacioControl)
            if version.archivos.isEmpty {
                Text(TextosZona02a.t("civitai.version.sin-archivos")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            ForEach(version.archivos) { archivo in
                ReglaBrida()
                FilaArchivoCivitai(archivo: archivo, elegido: archivo.id == self.archivo?.id) {
                    archivoElegido = archivo.id
                }
            }
            if !version.archivos.isEmpty { ReglaBrida() }
        }
    }
}

private struct FichaPalabraCivitai: View {
    let palabra: String
    @State private var copiada = false
    @State private var encima = false
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(palabra, forType: .string)
            ReproductorSonidos.compartido.reproducir(.copiado)
            withAnimation(reducirMovimiento ? nil : MovimientoBrida.muelle(.rapido)) { copiada = true }
        } label: {
            HStack(spacing: 6) {
                IconoPixel(copiada ? .aplicado : .copiar)
                Text(verbatim: palabra).lineLimit(1).truncationMode(.middle)
            }
            .font(Estilo.mono(12))
            .foregroundStyle(copiada ? Estilo.estadoActivo : Estilo.textoEnfasis)
            .padding(.horizontal, Estilo.espacioControl)
            .frame(minHeight: 24)
            .frame(maxWidth: 320, alignment: .leading)
            .background { CaraControl(encima: encima, reposo: Estilo.relleno) }
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { encima = $0 }
        .tooltipBrida(copiada ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.059") : TextosZona02a.t("zona02a.fichacivitaiversionesswift.017", String(describing: (palabra))))
        .accessibilityLabel(copiada ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.060", String(describing: (palabra))) : TextosZona02a.t("zona02a.fichacivitaiversionesswift.018", String(describing: (palabra))))
        .task(id: copiada) {
            guard copiada else { return }
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(reducirMovimiento ? nil : MovimientoBrida.muelle(.salida)) { copiada = false }
        }
    }
}

struct FilaArchivoCivitai: View {
    let archivo: ArchivoVersionCivitai
    let elegido: Bool
    let elegir: () -> Void
    @State private var encima = false

    /// Formato, precisión, tamaño declarado y bytes reales del archivo principal.
    static func detalle(_ archivo: ArchivoVersionCivitai) -> String {
        let tamano: String
        switch archivo.tamano?.lowercased() {
        case "pruned": tamano = TextosZona02a.t("zona02a.fichacivitaiversionesswift.tamano.recortado")
        case "full": tamano = TextosZona02a.t("zona02a.fichacivitaiversionesswift.tamano.completo")
        default: tamano = archivo.tamano ?? ""
        }
        return [archivo.formato, archivo.fp, tamano, archivo.bytes.map(FormatoNumeros.bytes)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Vista corta del hash; el completo queda en el tooltip y en VoiceOver.
    static func hash(_ archivo: ArchivoVersionCivitai) -> String? {
        guard let sha = archivo.sha256, !sha.isEmpty else { return nil }
        return TextosZona02a.t("zona02a.fichacivitaiversionesswift.019", String(describing: (sha.prefix(12))), String(describing: (sha.suffix(6))))
    }

    private var detalle: String { Self.detalle(archivo) }

    private var escaneo: String {
        if archivo.escaneoLimpio { return TextosZona02a.t("zona02a.fichacivitaiversionesswift.053") }
        return TextosZona02a.t("zona02a.fichacivitaiversionesswift.020", String(describing: (Self.estado(archivo.pickleScan))), String(describing: (Self.estado(archivo.virusScan))))
    }

    static func estado(_ valor: String?) -> String {
        switch valor?.lowercased() {
        case "success": return TextosZona02a.t("zona02a.fichacivitaiversionesswift.estado.limpio")
        case "pending": return TextosZona02a.t("zona02a.fichacivitaiversionesswift.estado.pendiente")
        case "danger": return TextosZona02a.t("zona02a.fichacivitaiversionesswift.estado.peligroso")
        case "error": return TextosZona02a.t("zona02a.fichacivitaiversionesswift.021")
        case nil: return TextosZona02a.t("zona02a.fichacivitaiversionesswift.022")
        default: return valor ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.054")
        }
    }

    var body: some View {
        Button(action: elegir) {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                IconoPixel(elegido ? .casillaMarcada : .casillaVacia)
                    .foregroundStyle(elegido ? Estilo.texto : Estilo.iconoTerciario)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        Text(archivo.nombre ?? TextosZona02a.t("civitai.archivo.sin-nombre"))
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                            .lineLimit(2).truncationMode(.middle)
                            .tooltipBrida(archivo.nombre)
                        if let rol = archivo.rolVisible {
                            InsigniaImagen(rol)
                        } else if archivo.principal == true {
                            InsigniaImagen(TextosZona02a.t("zona02a.fichacivitaiversionesswift.061"))
                        }
                        if archivo.instalado == true {
                            InsigniaEstadoImagen(TextosZona02a.t("zona02a.fichacivitaiversionesswift.063"), color: Estilo.estadoActivo)
                        }
                    }
                    Text(detalle.isEmpty ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.023") : detalle)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                    if let sha = archivo.sha256, !sha.isEmpty, let rotulo = Self.hash(archivo) {
                        // Huella abreviada a la vista (sin «SHA-256»); la completa se copia con su botón.
                        HStack(spacing: Estilo.espacioControl) {
                            Text(verbatim: rotulo)
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                                .tooltipBrida(sha)
                            BotonCopiarCivitai(texto: sha, etiqueta: TextosZona02a.t("zona02a.fichacivitaiversionesswift.024"), titulo: TextosZona02a.t("zona02a.fichacivitaiversionesswift.025"))
                        }
                    }
                    HStack(spacing: 4) {
                        IconoPixel(archivo.escaneoLimpio ? .escaneoLimpio : .aviso)
                        Text(escaneo).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Estilo.ayuda)
                    .foregroundStyle(archivo.escaneoLimpio ? Estilo.estadoActivo : Estilo.estadoTrabajando)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, Estilo.espacioControl)
            .padding(.horizontal, Estilo.espacioMicro)
            .fondoDeFila(elegido || encima)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { encima = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02a.t("civitai.archivo.etiqueta", archivo.nombre ?? TextosZona02a.t("civitai.archivo.generico"), detalle, escaneo, archivo.instalado == true ? TextosZona02a.t("civitai.archivo.instalado-sufijo") : ""))
        .accessibilityAddTraits(elegido ? [.isButton, .isSelected] : .isButton)
    }
}

struct PlanFichaCivitai: View {
    let item: ItemCatalogo
    let version: VersionCivitai?
    let archivo: ArchivoVersionCivitai?
    let cerrar: () -> Void
    var confirmarDescarga: ((RespuestaPlan) -> Void)? = nil
    /// Elige una versión en la ficha: «Planificar la actualización» la fija y
    /// pide su plan de `planificar`. Sin este enlace, solo se ofrece la versión
    /// actual.
    var versionElegidaExterna: ((String) -> Void)? = nil
    @Environment(AlmacenExplorador.self) private var almacen

    /// Un borrador, mmproj o auxiliar nunca va como archivo principal del plan.
    private var archivoPlan: ArchivoVersionCivitai? {
        guard let archivo, archivo.esAuxiliar else { return archivo }
        return version?.archivoPrincipal
    }

    private var bloqueado: Bool { archivoPlan.map { !$0.escaneoLimpio } ?? false }

    /// Lo que se sabe de si cabe es del archivo principal de la versión que enseña la tarjeta: de otra no se dice nada.
    private var noCabe: Bool {
        item.encaje?.noCabeNinguna == true && item.instaladoItem != true && version?.id == item.versionActual?.id
            && archivoPlan?.id == version?.archivoPrincipal?.id
    }

    private var sidecar: SidecarPlan? {
        guard let version else { return nil }
        return SidecarPlan(
            fuente: "civitai", modeloId: item.id, versionId: version.id,
            palabrasEntrenadas: version.palabrasEntrenadas,
            sha256: archivoPlan?.sha256, base: version.baseModel, archivo: archivoPlan?.nombre
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            TituloBloqueCivitai(titulo: TextosZona02a.t("zona02a.fichacivitaiversionesswift.026"))
            if InsigniasCivitai.tieneActualizacion(item), let nueva = InsigniasCivitai.versionDisponible(item) {
                // La ficha enlaza el aviso de actualización con su plan de
                // `planificar`.
                actualizacion(nueva)
            }
            Text(resumen).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let archivo, archivo.esAuxiliar {
                Text(TextosZona02a.t(
                    "civitai.archivo.auxiliar",
                    archivo.nombre ?? TextosZona02a.t("civitai.archivo.este"),
                    archivo.rolVisible?.lowercased() ?? TextosZona02a.t("civitai.auxiliar"),
                    archivoPlan?.nombre.map { TextosZona02a.t("civitai.archivo.citado", $0) }
                        ?? TextosZona02a.t("civitai.principal.version")))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if bloqueado {
                Text(TextosZona02a.t("civitai.archivo.sin-escaneo"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if noCabe { AvisoNoCabeEnEsteMac() }
            Button {
                Task { await planificar() }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.planificarDescarga)
                    Text(TextosZona02a.t("comun.descargar"))
                }
            }
            .buttonStyle(.bridaPrimario)
            .disabled(bloqueado || version == nil || archivoPlan == nil || almacen.plan.fase == .cargando)
            .accessibilityLabel(TextosZona02a.t("civitai.descargar.etiqueta"))
            .accessibilityHint(TextosZona02a.t("civitai.descargar.pista"))
            .deshabilitadaPorCondicion(.descargar, ayuda: TextosZona02a.t("civitai.descargar.condicion"))
            VistaPlanCatalogo(plan: almacen.plan, sidecar: sidecar,
                              modalidadClave: item.modalidad,
                              tipoArtefacto: TipoArtefactoCivitai.desde(item.tipo),
                              cerrar: cerrar,
                              confirmarDescargaDesdeFicha: confirmarDescarga,
                              tituloLegible: item.nombre)
        }
        .task {
            // Solo capturas: `--planificar` prepara el plan (solo `planificar`, no
            // descarga nada).
            guard ArgumentosCaptura.esCaptura, ArgumentosCaptura.valor("planificar") != nil,
                  almacen.plan.fase == .inicial, !bloqueado, version != nil, archivoPlan != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            await planificar()
        }
    }

    /// Aviso de actualización con su salida: elige la versión nueva y prepara su
    /// plan de `planificar` sin descargar nada. Mientras no se confirme en
    /// Descargas, no se instala nada.
    @ViewBuilder
    private func actualizacion(_ nueva: VersionCivitai) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InsigniaEstadoImagen(TextosZona02a.t("zona02a.fichacivitaiversionesswift.027"), color: Estilo.estadoTrabajando)
                Text(InsigniasCivitai.resumenActualizacion(item))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            Button {
                versionElegidaExterna?(nueva.id)
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.planificarDescarga)
                    Text(TextosZona02a.t("civitai.actualizacion.titulo"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(almacen.plan.fase == .cargando || nueva.archivoPrincipal == nil)
            .accessibilityLabel(TextosZona02a.t("civitai.actualizacion.preparar", VersionesCivitai.titulo(nueva)))
            Text(TextosZona02a.t("civitai.actualizacion.disponible", VersionesCivitai.titulo(nueva)))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func planificar() async {
        var elegido = item
        elegido.revision = version?.idVersion ?? item.revision
        await almacen.planificar(proveedor: .civitai, item: elegido, archivo: archivoPlan?.id)
    }

    private var resumen: String {
        let nombreVersion = version.map(VersionesCivitai.titulo) ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.028")
        let nombreArchivo = archivoPlan?.nombre ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.029")
        return TextosZona02a.t("zona02a.fichacivitaiversionesswift.030", String(describing: (nombreVersion)), String(describing: (nombreArchivo)))
    }
}

struct DatosModeloCivitai: View {
    let item: ItemCatalogo

    /// Etiquetas visibles antes del «+N».
    static let etiquetasVisibles = 4

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            TituloBloqueCivitai(titulo: TextosZona02a.t("zona02a.fichacivitaiversionesswift.064"))
            let stats = item.estadisticas
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.031"), PresentacionCatalogo.numero(stats?.descargas ?? item.descargas), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.032"), PresentacionCatalogo.numero(stats?.meGusta), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.033"), PresentacionCatalogo.numero(stats?.noMeGusta), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.034"), PresentacionCatalogo.numero(stats?.comentarios), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.035"), PresentacionCatalogo.numero(stats?.propinas), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.036"), PresentacionCatalogo.numero(stats?.favoritos), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.037"), stats?.valoracion.map { FormatoNumeros.decimal($0, fraccion: 2...2) } ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.050"), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.004"),
                               InsigniasCivitai.tieneActualizacion(item) ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.055") : TextosZona02a.t("zona02a.fichacivitaiversionesswift.051"),
                               anchoClave: 140)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.056"),
                               InsigniasCivitai.tieneAccesoAnticipado(item) ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.055") : TextosZona02a.t("zona02a.fichacivitaiversionesswift.051"),
                               anchoClave: 140)
                if InsigniasCivitai.accesoAnticipadoDetalle(item) != nil, let hasta = item.accesoAnticipadoHasta {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.hasta"), FormatoNumeros.fecha(texto: hasta),
                                   anchoClave: 104)
                }
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.039"), item.creador?.nombre ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.050"), anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.005"), item.modalidad.map(etiquetaModalidad) ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.040"), anchoClave: 104)
            }
            if ModalidadBrida.desdeClave(item.modalidad) == .tresD {
                DatosTresDCivitai(item: item)
            }
            DescripcionModeloCivitaiVista(item: item)
            TituloBloqueCivitai(titulo: TextosZona02a.t("zona02a.fichacivitaiversionesswift.065"))
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ForEach(PresentacionLicenciaCivitai.matriz(item.permisosCivitai)) { fila in
                    FilaClaveValor(fila.titulo, fila.valor, anchoClave: 156)
                }
                ForEach(PresentacionLicenciaCivitai.condiciones(item.permisosCivitai)) { fila in
                    FilaClaveValor(fila.titulo, fila.valor, anchoClave: 156)
                }
                if let resumen = PresentacionLicenciaCivitai.resumen(item.permisosCivitai) {
                    Text(resumen).font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo)
                        .fixedSize(horizontal: false, vertical: true)
                } else if PresentacionLicenciaCivitai.algunaNiega(item.permisosCivitai) {
                    // Nunca se resume como «libre» si una fila lo niega.
                    Text(TextosZona02a.t("civitai.licencia.uso-comercial"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !item.tags.isEmpty {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02a.t("zona02a.fichacivitaiversionesswift.041"))
                    EtiquetasCivitaiVista(etiquetas: item.tags)
                }
            }
        }
    }

    private func etiquetaModalidad(_ valor: String) -> String {
        let fuente = item.modalidadFuente.map { " (\($0))" } ?? ""
        return PresentacionModalidad.titulo(valor) + fuente
    }

    /// Ficha 3D: formato, pesos y motor tal como los declara el backend. El
    /// motor no se deduce del nombre ni de la extensión del archivo.
    private struct DatosTresDCivitai: View {
        let item: ItemCatalogo

        private var archivos: [ArchivoVersionCivitai] {
            item.versiones?.flatMap(\.archivos) ?? []
        }

        private var formatos: [String] {
            Array(Set(archivos.compactMap(\.formato).filter { !$0.isEmpty })).sorted()
        }

        var body: some View {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                TituloBloqueCivitai(titulo: "3D")
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02a.t("zona02a.fichacivitaiversionesswift.066"))
                    InsigniaModalidad(clave: item.modalidad)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.042"), formatos.isEmpty ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.050") : formatos.joined(separator: ", "),
                               anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichacivitaiversionesswift.043"), TextosZona02a.t("zona02a.fichacivitaiversionesswift.050"), anchoClave: 104)
                    .tooltipBrida(TextosZona02a.t("zona02a.fichacivitaiversionesswift.044"))
                VStack(alignment: .leading, spacing: 2) {
                    EtiquetaBrida(TextosZona02a.t("zona02a.fichacivitaiversionesswift.045"))
                    if archivos.isEmpty {
                        Text(TextosZona02a.t("comun.sin-dato")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    } else {
                        ForEach(archivos) { archivo in
                            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                                Text(archivo.nombre ?? archivo.idArchivo ?? TextosZona02a.t("civitai.sin-nombre"))
                                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Text(archivo.bytes.map(FormatoNumeros.bytes)
                                     ?? archivo.tamano ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.050"))
                                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            }
                        }
                    }
                }
                Text(TextosZona02a.t("civitai.formato.pesos"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Matriz de uso en lenguaje claro. Nunca se resume como «libre» si una fila lo
    /// niega; y una lista vacía de usos comerciales es «Sin dato», no un veto. Se
    /// conserva la forma `(clave, valor)` para las pruebas y la exportación.
    static func licencia(_ permisos: PermisosCivitai?) -> [(String, String)] {
        PresentacionLicenciaCivitai.matriz(permisos).map { ($0.titulo, $0.valor) }
    }
}

/// Etiquetas de Civitai: cuatro visibles y «+N» que las despliega.
struct EtiquetasCivitaiVista: View {
    let etiquetas: [String]
    @State private var desplegadas = false

    private var visibles: [String] {
        desplegadas ? etiquetas : Array(etiquetas.prefix(DatosModeloCivitai.etiquetasVisibles))
    }
    private var restantes: Int { max(0, etiquetas.count - DatosModeloCivitai.etiquetasVisibles) }

    var body: some View {
        FlujoBrida(espacio: Estilo.espacioMicro) {
            ForEach(visibles, id: \.self) { etiqueta in
                InsigniaImagen(etiqueta)
            }
            if restantes > 0 {
                Button {
                    desplegadas.toggle()
                } label: {
                    InsigniaImagen(desplegadas ? "" : "\(restantes)",
                                   icono: desplegadas ? .plegarEtiquetas : .desplegarEtiquetas)
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                .accessibilityLabel(desplegadas
                    ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.046") : TextosZona02a.t("zona02a.fichacivitaiversionesswift.047", String(describing: (restantes))))
                .tooltipBrida(desplegadas ? TextosZona02a.t("zona02a.fichacivitaiversionesswift.057")
                               : TextosZona02a.t("zona02a.fichacivitaiversionesswift.058", String(describing: (restantes))))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("civitai.etiquetas.etiqueta"))
    }
}

/// Descripción de Civitai saneada: texto plano no confiable y, aparte, los
/// enlaces que el backend publicó y pasan la lista de hosts.
struct DescripcionModeloCivitaiVista: View {
    let item: ItemCatalogo
    var maximoLineas = 40

    private var enlacesSeguros: [(texto: String, url: URL)] {
        (item.descripcionEnlaces ?? []).compactMap { enlace in
            guard let destino = EnlacesBrida.seguro(enlace.url, hosts: Self.hostsPermitidos) else { return nil }
            let texto = TextoBackendSaneado.linea(enlace.texto, maximoCaracteres: 120)
                ?? destino.host ?? TextosZona02a.t("zona02a.fichacivitaiversionesswift.048")
            return (texto, destino)
        }
    }

    var body: some View {
        let lineas = MarkdownSaneado.lineas(item.descripcion)
        let enlaces = enlacesSeguros
        if !lineas.isEmpty || !enlaces.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                TituloBloqueCivitai(titulo: TextosZona02a.t("zona02a.fichacivitaiversionesswift.006"))
                if !lineas.isEmpty {
                    LectorMarkdownBrida(lineas: Array(lineas.prefix(maximoLineas)))
                }
                if !enlaces.isEmpty {
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        ForEach(Array(enlaces.enumerated()), id: \.offset) { _, enlace in
                            Link(destination: enlace.url) {
                                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                                    IconoPixel(.abrirFuera)
                                    Text(verbatim: enlace.texto)
                                        .font(Estilo.procedencia)
                                        .lineLimit(1)
                                }
                            }
                            .accessibilityLabel(TextosZona02a.t("civitai.enlace.etiqueta", enlace.texto))
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Solo https de la lista cerrada; se reutilizan los hosts del contrato.
    static let hostsPermitidos: Set<String> = [
        "civitai.com", "huggingface.co", "patreon.com", "snipfeed.co", "ko-fi.com",
        "discord.gg", "mage.space", "sinkin.ai", "randomseed.co", "rendernet.ai", "tensor.art",
    ]
}
