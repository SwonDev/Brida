//
//  VistaEstudio+LoRA.swift — biblioteca, pila y avisos por plantilla
//
//  Base y compatibilidad proceden de `generar-recursos`; la vista no infiere
//  compatibilidad por nombres. La misma pila se usa en Imagen y Vídeo.
//

import GestorModelosCore
import SwiftUI

/// Acceso a buscar o descargar LoRAs cuando no hay ninguna compatible.
struct AccionesBuscarLoRA: View {
    var consulta: String?

    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02c.t("estudio.lora.buscar-civitai")) { abrir("civitai") }
                .buttonStyle(.bridaSecundario)
                .disabled(secciones == nil)
            Button(TextosZona02c.t("estudio.lora.explorar-hf")) { abrir("hf") }
                .buttonStyle(.bridaSecundario)
                .disabled(secciones == nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("estudio.lora.buscar-accesible"))
    }

    private func abrir(_ id: String) {
        guard let destino = Seccion.todasPorId[id] else { return }
        secciones?.seleccionar(destino)
        if let consulta, !consulta.isEmpty {
            secciones?.solicitarControl(seccion: id, consulta: consulta)
        }
    }
}

enum GeometriaFilaLoRAEstudio {
    static let anchoMetadatos: CGFloat = 96
    static let separacion: CGFloat = 8
    static let anchoAccion: CGFloat = 34
    /// Margen interior derecho que separa los steppers del borde de la tarjeta.
    static let margenDerecho: CGFloat = 12
    static let anchoControlNumerico = CampoNumeroBrida.anchoMinimo

    static func anchoControles(muestraClip: Bool) -> CGFloat {
        anchoControlNumerico * (muestraClip ? 2 : 1) + (muestraClip ? separacion : 0)
    }

    static func anchoMinimoEnLinea(muestraClip: Bool) -> CGFloat {
        anchoMetadatos + separacion + anchoControles(muestraClip: muestraClip)
    }

}

enum ResolucionAdaptadorPublicado {
    case aviso(String)
    case disponible(RecursoGenerar)

    var debeCerrarHoja: Bool {
        if case .disponible = self { return true }
        return false
    }

    static func evaluar(_ recurso: RecursoGenerar?) -> Self {
        guard let recurso else {
            return .aviso(TextosZona02c.t("estudio.lora.adaptador-no-biblioteca"))
        }
        return .disponible(recurso)
    }
}

/// Aviso vivo de la hoja «Entrenar LoRA»: el contenido de la capa se evalúa una vez
/// al abrirse, así que el aviso se lee de aquí para repintarse con la hoja abierta.
@Observable
@MainActor
final class AvisoEntrenamientoLoRA {
    var texto: String?
}

/// Una LoRA de la pila: controles en dos niveles para que las columnas no compitan.
struct FilaLoRAEstudio: View {
    let lora: LoRAEnPila
    let modelo: RecursoGenerar?
    var posicion: Int?
    var total: Int = 0
    var muestraPesoClip = false
    let alCambiarPeso: (Double) -> Void
    var alCambiarPesoClip: ((Double) -> Void)?
    var alCambiarActivo: (@MainActor @Sendable (Bool) -> Void)?
    var alReordenar: ((Int) -> Void)?
    var alInsertarTrigger: ((String) -> Void)?
    let alQuitar: () -> Void

    private var compatibilidad: CompatibilidadLoRA {
        PlanEstudio.compatibilidad(lora, con: modelo)
    }

    private var colorCompatibilidad: Color {
        switch compatibilidad {
        case .compatible: Estilo.textoSecundario
        case .incompatible: Estilo.estadoError
        case .sinConfirmar: Estilo.estadoTrabajando
        }
    }

    private var clipVisible: Bool { muestraPesoClip && alCambiarPesoClip != nil }
    private var triggersUnicos: [String] {
        var vistos = Set<String>()
        return lora.palabras.compactMap { palabra in
            let limpia = palabra.trimmingCharacters(in: .whitespacesAndNewlines)
            let clave = limpia.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard !limpia.isEmpty, vistos.insert(clave).inserted else { return nil }
            return limpia
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GeometriaFilaLoRAEstudio.separacion) {
            HStack(alignment: .center, spacing: GeometriaFilaLoRAEstudio.separacion) {
                if let posicion {
                    Text("\(posicion + 1)").font(Estilo.mono(11)).monospacedDigit()
                        .foregroundStyle(Estilo.textoSecundario).frame(width: 18, alignment: .leading)
                }
                Text(verbatim: lora.nombre)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1).minimumScaleFactor(0.92).allowsTightening(true)
                    .truncationMode(.middle)
                    .frame(minWidth: 72, maxWidth: .infinity, alignment: .leading)
                    .tooltipBrida(lora.nombre)
                BotonFichaUniversal(
                    entidad: IdFichaUniversal(tipo: .lora, referencia: lora.id, titulo: lora.nombre),
                    compacto: true)
                if let alCambiarActivo {
                    InterruptorBrida(lora.activo ? TextosZona02c.t("estudio.lora.activa") : TextosZona02c.t("estudio.lora.inactiva"), activo: Binding(
                        get: { lora.activo }, set: { nuevoValor in alCambiarActivo(nuevoValor) }
                    ))
                    .fixedSize()
                }
                if let posicion, let alReordenar {
                    HStack(spacing: 4) {
                        botonIcono(.ordenAscendente, etiqueta: TextosZona02c.t("estudio.lora.mover-arriba"), habilitado: posicion > 0) {
                            alReordenar(-1)
                        }
                        botonIcono(.ordenDescendente, etiqueta: TextosZona02c.t("estudio.lora.mover-abajo"), habilitado: posicion < total - 1) {
                            alReordenar(1)
                        }
                    }
                }
                botonIcono(.quitarElemento, etiqueta: TextosZona02c.t("estudio.lora.quitar-pila", lora.nombre), accion: alQuitar)
            }
            resumenYControles
            if !triggersUnicos.isEmpty {
                DesplegableBrida(TextosZona02c.t("estudio.lora.palabras-clave", String(triggersUnicos.count))) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)],
                              alignment: .leading, spacing: 4) {
                        ForEach(triggersUnicos, id: \.self) { palabra in
                            Button {
                                alInsertarTrigger?(palabra)
                            } label: {
                                Text(palabra).lineLimit(1).truncationMode(.middle)
                                    .tooltipBrida(TextosZona02c.t("estudio.lora.insertar-palabra", palabra))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 5).padding(.vertical, 3)
                            }
                                .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                                .accessibilityLabel(TextosZona02c.t("estudio.lora.insertar-palabra", palabra))
                        }
                    }
                    .padding(.top, Estilo.espacioMicro)
                }
            }
        }
        .padding(Estilo.espacioControl)
        .padding(.trailing, GeometriaFilaLoRAEstudio.margenDerecho)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var partes = [String]()
        if let posicion { partes.append(TextosZona02c.t("estudio.lora.accesible-posicion", String(posicion + 1), lora.nombre)) }
        else { partes.append(TextosZona02c.t("estudio.lora.accesible-sin-posicion", lora.nombre)) }
        partes.append(lora.activo ? TextosZona02c.t("estudio.lora.accesible-activa") : TextosZona02c.t("estudio.lora.accesible-inactiva"))
        partes.append(TextosZona02c.t("estudio.lora.accesible-tamano", PlanEstudio.textoTamanoLoRA(lora)))
        partes.append(TextosZona02c.t("estudio.lora.accesible-peso", PlanEstudio.formatear(lora.peso, decimales: 2)))
        if clipVisible { partes.append("CLIP " + PlanEstudio.formatear(lora.pesoClip, decimales: 2)) }
        partes.append(PlanEstudio.textoCompatibilidad(lora, modelo: modelo))
        return partes.joined(separator: TextosZona02c.t("estudio.lora.separador"))
    }

    private var resumenYControles: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: GeometriaFilaLoRAEstudio.separacion) {
                resumen
                    .frame(minWidth: GeometriaFilaLoRAEstudio.anchoMetadatos,
                           maxWidth: .infinity, alignment: .leading)
                controlesPeso
            }
            .frame(minWidth: GeometriaFilaLoRAEstudio.anchoMinimoEnLinea(muestraClip: clipVisible),
                   alignment: .leading)

            VStack(alignment: .leading, spacing: GeometriaFilaLoRAEstudio.separacion) {
                resumen
                controlesPeso
            }
        }
    }

    private var resumen: some View {
        HStack(spacing: 6) {
            Text(PlanEstudio.textoTamanoLoRA(lora)).monospacedDigit()
            Text("·")
            Text(estadoCompatibilidad)
                .foregroundStyle(colorCompatibilidad)
                .fixedSize()
        }
        .font(Estilo.procedencia)
        .foregroundStyle(Estilo.textoSecundario)
        .accessibilityHidden(true)
    }

    private var estadoCompatibilidad: String {
        switch compatibilidad {
        case .compatible: TextosZona02c.t("estudio.lora.compatible")
        case .incompatible: TextosZona02c.t("estudio.lora.incompatible")
        case .sinConfirmar: TextosZona02c.t("estudio.lora.sin-confirmar")
        }
    }

    @ViewBuilder
    private var controlesPeso: some View {
        if clipVisible, let alCambiarPesoClip {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: GeometriaFilaLoRAEstudio.separacion) {
                    campoPeso(titulo: TextosZona02c.t("estudio.lora.peso"), valor: lora.peso, accion: alCambiarPeso)
                    campoPeso(titulo: "CLIP", valor: lora.pesoClip, accion: alCambiarPesoClip)
                }
                .frame(minWidth: GeometriaFilaLoRAEstudio.anchoControles(muestraClip: true))

                VStack(alignment: .leading, spacing: GeometriaFilaLoRAEstudio.separacion) {
                    campoPeso(titulo: TextosZona02c.t("estudio.lora.peso"), valor: lora.peso, accion: alCambiarPeso)
                    campoPeso(titulo: "CLIP", valor: lora.pesoClip, accion: alCambiarPesoClip)
                }
            }
        } else {
            campoPeso(titulo: TextosZona02c.t("estudio.lora.peso"), valor: lora.peso, accion: alCambiarPeso)
        }
    }

    private func campoPeso(titulo: String, valor: Double, accion: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titulo).font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
            CampoNumeroBrida(titulo: titulo, valor: valor, paso: 0.05,
                             rango: -2...2, decimales: 2, alCambiar: accion)
                .frame(width: GeometriaFilaLoRAEstudio.anchoControlNumerico)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func botonIcono(
        _ icono: IconoBrida,
        etiqueta: String,
        habilitado: Bool = true,
        accion: @escaping () -> Void
    ) -> some View {
        Button(action: accion) {
            IconoPixel(icono)
                .foregroundStyle(Estilo.textoSecundario)
                .frame(width: GeometriaFilaLoRAEstudio.anchoAccion,
                       height: GeometriaFilaLoRAEstudio.anchoAccion)
                .background { CaraControl(reposo: Estilo.relleno) }
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -1))
        .disabled(!habilitado)
        .accessibilityLabel(etiqueta)
        .tooltipBrida(etiqueta)
    }
}

struct LoRAEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    var video = false
    /// El almacén de entrenamiento se puede inyectar (pruebas y capturas offscreen).
    var entrenamiento: AlmacenEntrenamientoLoRA? = nil

    @Environment(AlmacenGestion.self) private var gestion: AlmacenGestion?
    @State private var mostrandoCatalogo = false
    @State private var mostrandoEntrenamiento = false
    @State private var consulta = ""
    @State private var soloCompatibles = true
    @State private var detalleID: String?
    @State private var avisoLoRA = AvisoEntrenamientoLoRA()
    @State private var loraEnEliminacion: String?

    private var modelo: RecursoGenerar? { video ? almacen.modeloVideo : almacen.modelo }
    private var plantilla: PlantillaRecursoGenerar? { video ? almacen.plantillaVideo : almacen.plantilla }
    private var pila: [LoRAEnPila] { video ? almacen.lorasVideo : almacen.loras }
    private var aceleradoraActiva: LoRAEnPila? { pila.first { $0.activo && $0.esAceleradora } }
    private var disponibles: [RecursoGenerar] { almacen.recursos?.recursos.filter(\.esLoRA) ?? [] }
    private var admite: Bool { video ? almacen.admiteLoRAVideo : almacen.admiteLoRA }
    private var nombreModelo: String? {
        guard let modelo else { return nil }
        return PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: modelo.id)
    }
    private var consultaModelo: String? {
        guard let modelo else { return nil }
        let base = modelo.base?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (base?.isEmpty == false ? base : modelo.nombre)
    }
    private var loraClaseModelOnly: Bool { plantilla?.loraClase == "LoraLoaderModelOnly" }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida("LoRA")
            FlujoBrida(espacio: Estilo.espacioControl) {
                Button(TextosZona02c.t("estudio.lora.entrenar")) { mostrandoEntrenamiento = true }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosBrida.texto("lora.etiqueta-entrenar",
                                                         respaldo: "Train a LoRA with mflux 0.24.0 on Krea 2 Raw"))
                Button(TextosZona02c.t("estudio.lora.biblioteca-cuenta", String(disponibles.count))) { mostrandoCatalogo = true }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("estudio.lora.abrir-biblioteca"))
            }
            if !admite {
                Text(plantilla?.admiteLoras == true
                     ? TextosZona02c.t("estudio.lora.motor-no-aplica")
                     : TextosZona02c.t("estudio.lora.plantilla-no-admite"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                avisosPlantilla
                if !pila.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(pila.enumerated()), id: \.element.id) { posicion, lora in
                            if posicion > 0 { ReglaBrida() }
                            FilaLoRAEstudio(
                                lora: lora, modelo: modelo, posicion: posicion, total: pila.count,
                                muestraPesoClip: !loraClaseModelOnly,
                                alCambiarPeso: { cambiarPeso(lora.id, $0) },
                                alCambiarPesoClip: { cambiarPesoClip(lora.id, $0) },
                                alCambiarActivo: { almacen.cambiarActivoLoRA(lora.id, activo: $0, video: video) },
                                alReordenar: { almacen.moverLoRA(lora.id, desplazamiento: $0, video: video) },
                                alInsertarTrigger: { almacen.insertarTriggerLoRA($0) },
                                alQuitar: { quitarDePila(lora.id) })
                        }
                    }
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                } else {
                    Text(PlanEstudio.textoLoRA(hayDisponibles: !catalogoCompatible.isEmpty,
                                               modelo: nombreModelo))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                        .tooltipBrida(TextosZona02c.t("estudio.lora.orden-pila"))
                    if catalogoCompatible.isEmpty { AccionesBuscarLoRA(consulta: consultaModelo) }
                }
                if let aceleradoraActiva, let pasos = aceleradoraActiva.pasosSugeridos {
                    Text(TextosZona02c.t("estudio.lora.propone-pasos", aceleradoraActiva.nombre, FormatoNumeros.plural(pasos, TextosZona02c.t("estudio.lora.paso-uno"), TextosZona02c.t("estudio.lora.paso-varios"))))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .hojaBrida(isPresented: $mostrandoCatalogo, titulo: TextosZona02c.t("estudio.lora.biblioteca-titulo"), anchoMaximo: 1120) {
            HojaCatalogoLoRA(almacen: almacen, video: video, consulta: $consulta,
                             soloCompatibles: $soloCompatibles, detalleID: $detalleID,
                             mostrandoCatalogo: $mostrandoCatalogo, loraEnEliminacion: $loraEnEliminacion)
        }
        .hojaBrida(isPresented: $mostrandoEntrenamiento, titulo: TextosZona02c.t("estudio.lora.entrenar"), anchoMaximo: 900) {
            HojaEntrenamientoLoRA(entrenamiento: entrenamiento, aviso: avisoLoRA, alProbarEnEstudio: { id in
                Task { @MainActor in
                    // El adaptador publicado puede ser posterior a la última lectura de recursos.
                    await almacen.refrescarCabeAhora()
                    let resultado = ResolucionAdaptadorPublicado.evaluar(
                        almacen.recursos?.recursos.first(where: { $0.id == id }))
                    switch resultado {
                    case .aviso(let texto):
                        // El aviso mantiene la hoja abierta para que la persona pueda reintentar.
                        avisoLoRA.texto = texto
                    case .disponible(let recurso):
                        avisoLoRA.texto = nil
                        almacen.anadirLoRA(recurso)
                        mostrandoEntrenamiento = !resultado.debeCerrarHoja
                    }
                }
            })
        }
        .onChange(of: gestion?.resultado?.detalle) { _, _ in
            guard let id = loraEnEliminacion, let resultado = gestion?.resultado,
                  gestion?.modeloActivo == id else { return }
            if resultado.correcto {
                almacen.quitarLoRA(id)
                almacen.quitarLoRAVideo(id)
                Task { await almacen.cargar(forzar: true) }
            }
            loraEnEliminacion = nil
        }
    }

    private var catalogoCompatible: [RecursoGenerar] {
        disponibles.filter { compatible($0) }
    }

    private var avisosPlantilla: some View {
        // La que falta se pide fuera de «Avanzado», junto al modelo (`FaltaLoRAEstudio`).
        let faltan = PlanEstudio.lorasObligatoriasFaltantes(plantilla: plantilla, pila: pila)
        let obligatorias = (plantilla?.lorasObligatorias ?? []).filter { !faltan.contains($0) }
        let recomendadas = plantilla?.lorasRecomendadas ?? []
        return Group {
            if !obligatorias.isEmpty || !recomendadas.isEmpty {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(TextosZona02c.t("estudio.lora.de-plantilla"))
                        .font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis)
                    ForEach(obligatorias, id: \.id) { requisito in
                        FilaRequisitoLoRA(almacen: almacen, requisito: requisito, obligatorio: true, video: video)
                    }
                    ForEach(recomendadas, id: \.id) { requisito in
                        FilaRequisitoLoRA(almacen: almacen, requisito: requisito, obligatorio: false, video: video)
                    }
                }
                .padding(Estilo.espacioControl)
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
        }
    }

    private func compatible(_ recurso: RecursoGenerar) -> Bool {
        guard let modelo else { return false }
        return recurso.compatibleCon.contains { $0.modelo == modelo.id }
    }

    private func cambiarPeso(_ id: String, _ valor: Double) {
        if video { almacen.pesoLoRAVideo(id, valor) }
        else { almacen.pesoLoRA(id, modelo: valor) }
    }

    private func cambiarPesoClip(_ id: String, _ valor: Double) {
        if video { almacen.pesoLoRAVideo(id, nil, clip: valor) }
        else { almacen.pesoLoRA(id, clip: valor) }
    }

    private func quitarDePila(_ id: String) {
        if video { almacen.quitarLoRAVideo(id) }
        else { almacen.quitarLoRA(id) }
    }
}

/// Catálogo de LoRA en su propio cuerpo: lee el almacén vivo y los filtros de la
/// hoja, porque la capa de `.hojaBrida` evalúa su contenido una sola vez al abrirse.
private struct HojaCatalogoLoRA: View {
    @Bindable var almacen: AlmacenEstudio
    let video: Bool
    @Binding var consulta: String
    @Binding var soloCompatibles: Bool
    @Binding var detalleID: String?
    @Binding var mostrandoCatalogo: Bool
    @Binding var loraEnEliminacion: String?
    @Environment(AlmacenGestion.self) private var gestion: AlmacenGestion?

    private var modelo: RecursoGenerar? { video ? almacen.modeloVideo : almacen.modelo }
    private var pila: [LoRAEnPila] { video ? almacen.lorasVideo : almacen.loras }
    private var disponibles: [RecursoGenerar] { almacen.recursos?.recursos.filter(\.esLoRA) ?? [] }
    private var admite: Bool { video ? almacen.admiteLoRAVideo : almacen.admiteLoRA }
    private var consultaModelo: String? {
        guard let modelo else { return nil }
        let base = modelo.base?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (base?.isEmpty == false ? base : modelo.nombre)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            CampoTextoBrida(TextosZona02c.t("estudio.lora.buscar-placeholder"), texto: $consulta)
                .accessibilityLabel(TextosZona02c.t("estudio.lora.buscar-accesible-campo"))
            HStack(spacing: Estilo.espacioControl) {
                InterruptorBrida(TextosZona02c.t("estudio.lora.solo-compatibles"), activo: $soloCompatibles)
                Spacer(minLength: 0)
                Text(TextosZona02c.t("estudio.lora.cuenta", String(resultadosCatalogo.count)))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(resultadosCatalogo) { recurso in
                        if recurso.id != resultadosCatalogo.first?.id { ReglaBrida() }
                        filaCatalogo(recurso)
                    }
                }
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
            .barrasEnMargenBrida()
            .frame(minHeight: 300, idealHeight: 480, maxHeight: 540)
            if resultadosCatalogo.isEmpty {
                Text(disponibles.isEmpty ? TextosZona02c.t("estudio.lora.biblioteca-vacia") : TextosZona02c.t("estudio.lora.sin-coincidencias"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                AccionesBuscarLoRA(consulta: consulta.isEmpty ? consultaModelo : consulta)
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02c.t("comun.cerrar")) { mostrandoCatalogo = false }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .padding(Estilo.espacioGrupo)
    }

    private var resultadosCatalogo: [RecursoGenerar] {
        disponibles.filter { recurso in
            if soloCompatibles, modelo != nil, !compatible(recurso) { return false }
            guard !consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
            let p = recurso.procedencia
            let campos = [recurso.nombre, recurso.id, recurso.archivo, recurso.base, recurso.familia,
                          recurso.origen, recurso.revision, recurso.licencia, p?.fuente, p?.repo,
                          p?.revision, p?.archivo, p?.modeloId, p?.versionId]
                .compactMap { $0 } + recurso.palabras
            return campos.contains { $0.localizedCaseInsensitiveContains(consulta) }
        }
        .sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
    }

    private func filaCatalogo(_ recurso: RecursoGenerar) -> some View {
        let esCompatible = compatible(recurso)
        let yaEnPila = pila.contains { $0.id == recurso.id }
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: recurso.nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(2).truncationMode(.middle)
                        .tooltipBrida(recurso.nombre)
                    Text(TextosZona02c.t("estudio.lora.fila-resumen", baseVisible(recurso), recurso.bytes.map(FormatoNumeros.bytes) ?? TextosZona02c.t("comun.sin-dato"), textoCompatibilidad(recurso)))
                        .font(Estilo.ayuda).foregroundStyle(esCompatible ? Estilo.textoSecundario : Estilo.estadoTrabajando)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(detalleID == recurso.id ? TextosZona02c.t("estudio.lora.ocultar-detalles") : TextosZona02c.t("estudio.lora.detalles")) {
                    detalleID = detalleID == recurso.id ? nil : recurso.id
                }
                .buttonStyle(.bridaSecundario)
                if yaEnPila {
                    Text(TextosZona02c.t("estudio.lora.en-la-pila")).font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
                } else {
                    Button(TextosZona02c.t("estudio.lora.anadir")) { anadir(recurso, requisito: nil) }
                        .buttonStyle(.bridaPrimario)
                        .disabled(!admite || !esCompatible || recurso.verificado == false)
                }
            }
            if detalleID == recurso.id { detalle(recurso) }
        }
        .padding(Estilo.espacioControl)
    }

    private func detalle(_ recurso: RecursoGenerar) -> some View {
        let procedencia = recurso.procedencia
        let fuente = fuenteMetadatos(recurso)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            DesplegableBrida(TextosZona02c.t("estudio.lora.metadatos")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.fuente-compatibilidad"), valor: fuente)
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.campo-base"), valor: baseVisible(recurso))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.campo-tamano"), valor: recurso.bytes.map(FormatoNumeros.bytes) ?? TextosZona02c.t("comun.sin-dato"))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.campo-compatibilidad"), valor: textoCompatibilidad(recurso))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.campo-repositorio"), valor: procedencia?.repo ?? TextosZona02c.t("comun.sin-dato"))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.campo-revision"), valor: procedencia?.revision ?? recurso.revision ?? TextosZona02c.t("comun.sin-dato"))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.campo-archivo"), valor: procedencia?.archivo ?? recurso.archivo ?? TextosZona02c.t("estudio.lora.sin-archivo"))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("comun.licencia"), valor: procedencia?.licencia ?? recurso.licencia ?? TextosZona02c.t("comun.sin-dato"))
                    FilaDetalleLoRA(etiqueta: "SHA-256", valor: recurso.sha256 ?? TextosZona02c.t("comun.sin-dato"))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.peso-inicial"), valor: recurso.pesoRecomendado.map { PlanEstudio.formatear($0, decimales: 2) } ?? TextosZona02c.t("estudio.lora.valor-plantilla"))
                    FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.peso-clip-inicial"), valor: recurso.pesoClipRecomendado.map { PlanEstudio.formatear($0, decimales: 2) } ?? TextosZona02c.t("estudio.lora.valor-plantilla"))
                }
                .padding(.top, Estilo.espacioMicro)
            }
            if !recurso.palabras.isEmpty {
                DesplegableBrida(TextosZona02c.t("estudio.lora.palabras-clave", String(recurso.palabras.count))) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)],
                              alignment: .leading, spacing: 4) {
                        ForEach(recurso.palabras, id: \.self) { palabra in
                            Button {
                                almacen.insertarTriggerLoRA(palabra)
                            } label: {
                                Text(palabra).lineLimit(1).truncationMode(.middle)
                                    .tooltipBrida(TextosZona02c.t("estudio.lora.insertar-palabra", palabra))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 5).padding(.vertical, 3)
                            }
                            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                            .accessibilityLabel(TextosZona02c.t("estudio.lora.insertar-palabra", palabra))
                        }
                    }
                    .padding(.top, Estilo.espacioMicro)
                }
            } else {
                FilaDetalleLoRA(etiqueta: TextosZona02c.t("estudio.lora.palabras-clave-campo"), valor: TextosZona02c.t("estudio.lora.sin-palabras"))
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("estudio.lora.mostrar-finder")) {
                    Task { await gestion?.mostrarEnFinder(id: recurso.id, nombre: recurso.nombre) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(gestion == nil)
                Button(TextosZona02c.t("estudio.lora.quitar-biblioteca")) { prepararEliminacion(recurso) }
                    .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                    .disabled(gestion == nil)
            }
        }
        .padding(Estilo.espacioControl)
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
    }

    private func prepararEliminacion(_ recurso: RecursoGenerar) {
        guard let gestion else { return }
        mostrandoCatalogo = false
        detalleID = nil
        loraEnEliminacion = recurso.id
        Task {
            await gestion.preparar(.eliminar, id: recurso.id, nombre: recurso.nombre, modo: .papelera)
            if gestion.solicitud == nil { loraEnEliminacion = nil }
        }
    }

    private func compatible(_ recurso: RecursoGenerar) -> Bool {
        guard let modelo else { return false }
        return recurso.compatibleCon.contains { $0.modelo == modelo.id }
    }

    private func baseVisible(_ recurso: RecursoGenerar) -> String {
        if let base = recurso.base, !base.isEmpty { return base }
        if let familia = recurso.familia, !familia.isEmpty { return TextosZona02c.t("estudio.lora.base-sin-nombre", familia.uppercased()) }
        return TextosZona02c.t("estudio.lora.base-sin-dato")
    }

    private func textoCompatibilidad(_ recurso: RecursoGenerar) -> String {
        let pila = LoRAEnPila(id: recurso.id, nombre: recurso.nombre, familia: recurso.familia,
                              base: recurso.base, sha256: recurso.sha256, plantillas: recurso.plantillas,
                              bytes: recurso.bytes, compatibleCon: recurso.compatibleCon.map(\.modelo),
                              motivoCompatibilidad: recurso.compatibleCon.first { $0.modelo == modelo?.id }?.motivo,
                              palabras: recurso.palabras, verificado: recurso.verificado)
        return PlanEstudio.textoCompatibilidad(pila, modelo: modelo)
    }

    private func fuenteMetadatos(_ recurso: RecursoGenerar) -> String {
        switch (recurso.procedencia?.fuente ?? recurso.origen ?? "").lowercased() {
        case let fuente where fuente.contains("civitai"): "Civitai"
        case let fuente where fuente.contains("huggingface") || fuente == "hf": "Hugging Face"
        default: TextosZona02c.t("estudio.lora.sin-fuente")
        }
    }

    private func anadir(_ recurso: RecursoGenerar, requisito: LoRAPlantillaGenerar?) {
        if video { almacen.anadirLoRAVideo(recurso, recomendacion: requisito) }
        else { almacen.anadirLoRA(recurso, recomendacion: requisito) }
    }
}

/// Hoja «Entrenar LoRA»: su aviso vive en un cuerpo propio para repintarse con
/// la hoja ya abierta, cuando la persona pulsa «Probar en Studio».
private struct HojaEntrenamientoLoRA: View {
    var entrenamiento: AlmacenEntrenamientoLoRA?
    @Bindable var aviso: AvisoEntrenamientoLoRA
    let alProbarEnEstudio: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let texto = aviso.texto {
                Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PanelEntrenamientoLoRA(almacen: entrenamiento ?? AlmacenEntrenamientoLoRA(),
                                   alProbarEnEstudio: alProbarEnEstudio)
        }
    }
}

private struct FilaDetalleLoRA: View {
    let etiqueta: String
    let valor: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(etiqueta).font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
                .frame(width: 98, alignment: .leading)
            Text(verbatim: valor).font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis)
                .lineLimit(2).truncationMode(.middle)
                .tooltipBrida(valor)
            Spacer(minLength: 0)
        }
    }
}

/// Panel «Entrenar LoRA»: ensayo, lanzamiento y ciclo de vida del
/// entrenamiento LoRA de difusión (mflux 0.24.0 + Krea 2 Raw), y los adaptadores publicados
/// para probarlos en el Estudio. El entrenamiento pesado corre en un worker aparte del backend.
struct PanelEntrenamientoLoRA: View {
    @State private var almacen: AlmacenEntrenamientoLoRA
    @State private var formulario: FormularioEntrenamientoLoRA
    private let modoCaptura: Bool
    var alProbarEnEstudio: (String) -> Void = { _ in }

    /// El almacén se puede inyectar (pruebas y capturas offscreen); por defecto usa el cliente real.
    init(almacen: AlmacenEntrenamientoLoRA = AlmacenEntrenamientoLoRA(),
         formulario: FormularioEntrenamientoLoRA = FormularioEntrenamientoLoRA(),
         modoCaptura: Bool = false,
         alProbarEnEstudio: @escaping (String) -> Void = { _ in }) {
        _almacen = State(initialValue: almacen)
        _formulario = State(initialValue: formulario)
        self.modoCaptura = modoCaptura
        self.alProbarEnEstudio = alProbarEnEstudio
    }

    private var recetaId: String { almacen.estado?.recetas.first?.id ?? "krea2-raw-lora" }

    private var entrada: EntradaEntrenamientoLoRA? { formulario.entrada(receta: recetaId) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            switch almacen.fase {
            case .inicial, .cargando:
                EstadoCargando(seccion: TextosZona02c.t("estudio.lora.cargando"), forma: .lineas)
            case .error(let causa):
                EstadoSinDatos(titulo: TextosZona02c.t("estudio.lora.error-entrenamiento"), causa: causa,
                               accion: AccionEstadoBrida(TextosZona02c.t("comun.reintentar")) { Task { await almacen.cargar() } })
                    .sinArreglo()
            case .listo:
                contenido
            }
        }
        .task {
            await almacen.cargar()
            // El entrenamiento corre en un worker aparte: el panel se refresca solo para ver
            // los eventos de fin, pausa y fallo sin que la persona pulse nada.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { break }
                await almacen.refrescar()
            }
        }
    }

    private var contenido: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let aviso = almacen.aviso {
                Text(aviso)
                    .font(Estilo.ayuda)
                    .foregroundStyle(almacen.avisoEsError ? Estilo.estadoError : Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let avisoMedicion = almacen.avisoMedicion {
                Text(avisoMedicion)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosBrida.texto("lora.aviso-medicion",
                                                         respaldo: "Measurement notice: %@", causa: avisoMedicion))
            }
            if let avisoEspacio = almacen.avisoEspacio {
                Text(avisoEspacio)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Estimación antes de descargar: la base gated y el espacio que necesita.
            if let receta = almacen.estado?.recetas.first {
                filaEstado(TextosZona02c.t("estudio.lora.campo-base"), TextosZona02c.t("estudio.lora.repo-gated", receta.base.repo, textoGB(receta.base.bytesAprox)))
            }
            if let espacio = almacen.estado?.espacio {
                filaEstado(TextosZona02c.t("estudio.lora.campo-espacio"), espacio.suficiente
                           ? TextosZona02c.t("estudio.lora.espacio-suficiente", textoGB(espacio.necesarioBytes))
                           : TextosZona02c.t("estudio.lora.espacio-insuficiente"))
            }
            filaEstado(TextosZona02c.t("comun.memoria"), almacen.textoMemoria)
            if let runtime = almacen.estado?.runtime, !runtime.instalado {
                Text(runtime.motivo ?? TextosZona02c.t("estudio.lora.runtime-ausente"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ReglaBrida()
            if modoCaptura {
                campoCaptura(TextosZona02c.t("estudio.lora.carpeta-dataset"), valor: TextosZona02c.t("estudio.lora.selecciona-carpeta"))
            } else {
                campoTexto(TextosZona02c.t("estudio.lora.carpeta-dataset"), text: $formulario.carpeta)
            }
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                campoNumero(TextosZona02c.t("estudio.lora.pasos-difusion"), text: $formulario.pasos,
                            error: formulario.errorPasos)
                campoNumero(TextosZona02c.t("estudio.lora.epocas"), text: $formulario.epocas,
                            error: formulario.errorEpocas)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("estudio.lora.planificar")) {
                    guard let entrada else { return }
                    Task { await almacen.planificar(entrada) }
                }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario, fondoDesactivado: Estilo.superficie))
                    .disabled(almacen.trabajando || entrada == nil)
                Button(TextosZona02c.t("estudio.lora.entrenar-accion")) {
                    guard let entrada else { return }
                    Task { await almacen.lanzar(entrada) }
                }
                    .buttonStyle(EstiloBotonBrida(tipo: .primario, fondoDesactivado: Estilo.superficie))
                    .disabled(!(entrada.map(almacen.puedeLanzar) ?? false))
                Spacer(minLength: 0)
            }
            if let plan = almacen.plan {
                if plan.listo == true {
                    // Los pasos de difusión (previews) y las iteraciones de entrenamiento son magnitudes distintas.
                    Text(TextosBrida.texto("lora.listo",
                                           respaldo: "Ready to train: %@ diffusion steps · %@ training iterations.",
                                           argumentos: ["\(plan.pasos ?? 0)", "\(plan.iteraciones ?? 0)"])).font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                } else {
                    ForEach(plan.motivos ?? [], id: \.self) { motivo in
                        Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
            }

            if let trabajo = almacen.trabajoActivo {
                ReglaBrida()
                filaEstado(TextosZona02c.t("estudio.lora.campo-entrenamiento"), almacen.textoTrabajo(trabajo))
                if let pasos = trabajo.pasos, let iteraciones = trabajo.iteraciones {
                    Text(TextosBrida.texto("lora.metrica",
                                           respaldo: "%@ diffusion steps · %@ training iterations",
                                           argumentos: ["\(pasos)", "\(iteraciones)"]))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                if trabajo.estado == "fallido", let motivo = trabajo.motivo, !motivo.isEmpty {
                    Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Estilo.espacioControl) {
                    if almacen.estaPausado {
                        Button(TextosZona02c.t("estudio.lora.reanudar")) { Task { await almacen.reanudar(trabajo.id) } }
                            .buttonStyle(.bridaSecundario)
                    } else {
                        Button(TextosZona02c.t("estudio.lora.pausar")) { Task { await almacen.pausar(trabajo.id) } }
                            .buttonStyle(.bridaSecundario)
                    }
                    Button(TextosBrida.texto("lora.cancelar", respaldo: "Cancel")) { Task { await almacen.cancelar(trabajo.id) } }
                        .buttonStyle(.bridaSecundario)
                    Spacer(minLength: 0)
                }
            } else if let estado = almacen.estado, estado.adaptadores.isEmpty {
                // Vacío: sin entrenamiento ni adaptador publicado todavía.
                Text(TextosBrida.texto("lora.vacio",
                                       respaldo: "No trainings or published adapters yet: validate a dataset package and launch the first."))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let adaptadores = almacen.estado?.adaptadores, !adaptadores.isEmpty {
                ReglaBrida()
                Text(TextosZona02c.t("estudio.lora.adaptadores-publicados")).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis)
                ForEach(adaptadores) { adaptador in
                    HStack(spacing: Estilo.espacioControl) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(adaptador.nombre).font(Estilo.cuerpo)
                            if let base = adaptador.base {
                                Text(base).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            }
                        }
                        Spacer(minLength: 0)
                        Button(TextosBrida.texto("lora.probar-estudio", respaldo: "Try in Studio")) { alProbarEnEstudio(adaptador.id) }
                            .buttonStyle(.bridaSecundario)
                    }
                }
            }
        }
    }

    private func textoGB(_ bytes: Int?) -> String {
        bytes.map { FormatoNumeros.bytes(Int64($0)) } ?? "—"
    }

    private func filaEstado(_ titulo: String, _ valor: String) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            Text(valor).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
            Spacer(minLength: 0)
        }
    }

    /// Sustitución estática usada solo por ImageRenderer: evita los campos de AppKit sin representación offscreen.
    private func campoCaptura(_ titulo: String, valor: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(titulo).font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
            Text(verbatim: valor)
                .font(Estilo.mono(13))
                .foregroundStyle(Estilo.texto)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .padding(.horizontal, 8)
                .background { CaraControl() }
        }
    }

    private func campoTexto(_ titulo: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(titulo).font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
            TextField(titulo, text: text, prompt: Text(titulo).foregroundStyle(Estilo.textoSecundario))
                .textFieldStyle(.plain)
                .font(Estilo.mono(13))
                .foregroundStyle(Estilo.texto)
                .tint(Estilo.acento)
                .menuEdicionBrida { }
        }
    }

    private func campoNumero(_ titulo: String, text: Binding<String>, error: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if modoCaptura {
                campoCaptura(titulo, valor: text.wrappedValue).frame(width: 150)
            } else {
                Text(titulo).font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
                TextField(titulo, text: text)
                    .textFieldStyle(.plain)
                    .font(Estilo.mono(13))
                    .foregroundStyle(Estilo.texto)
                    .tint(Estilo.acento)
                    .frame(width: 120)
                    .menuEdicionBrida { }
                    .accessibilityHint(error ?? "")
            }
            if let error {
                Text(ErrorLegible.legible(error))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 200, alignment: .leading)
    }
}
