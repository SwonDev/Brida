//
//  VistaUso+Coste.swift — lo que habría costado lo mismo en un servicio de pago
//
//  Sin servicio elegido no hay cifra: se ofrece elegirlo. Con él, la estimación sale de las cifras ya filtradas y dice de
//  dónde son los precios y de qué día.
//

import GestorModelosCore
import SwiftUI

struct CosteEvitadoVista: View {
    /// Agregados ya filtrados por rango/modelo/motor/modalidad que ve la persona.
    let uso: RespuestaUso?
    @Binding var tarifas: TarifasUso?
    /// Donde se guarda la elección.
    var defaults: UserDefaults = .standard

    /// Aviso de una tarifa guardada que no se pudo leer (visible, nunca en silencio).
    @State private var avisoCarga: String?
    @State private var escribiendo = false

    private var totales: TotalesUso { UsoDatos.totales(uso) }
    private var hayCifras: Bool { uso?.filas.isEmpty == false }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("uso.coste.titulo")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if !hayCifras {
                    nota(TextosZona02d.t("uso.coste.sin-cifras"), Estilo.descripcion)
                } else if let tarifas {
                    cifra(tarifas)
                } else {
                    nota(TextosZona02d.t("uso.coste.elige"), Estilo.descripcion)
                }
                if let avisoCarga {
                    Text(avisoCarga).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(TextosZona02d.t("uso.coste.accesible-error", avisoCarga))
                }
                HStack(spacing: Estilo.espacioControl) {
                    MenuAccionesBrida(TextosZona02d.t(tarifas == nil ? "uso.coste.elegir" : "uso.coste.cambiar"), acciones: opciones)
                        .accessibilityIdentifier("b4.uso.coste.elegir")
                    if tarifas != nil {
                        Button(TextosZona02d.t("uso.coste.dejar")) { elegir(nil) }.buttonStyle(.bridaSecundario)
                    }
                }
                if escribiendo {
                    EditorTarifasUsoVista(tarifas: tarifas) { elegir($0) }
                }
            }
        }
        .onAppear { avisoCarga = TarifasUso.cargarConAviso(defaults: defaults).aviso }
    }

    @ViewBuilder
    private func cifra(_ tarifas: TarifasUso) -> some View {
        let coste = CosteEvitado.estimar(totales: totales, tarifas: tarifas)
        Text(TextosZona02d.t("uso.coste.aprox", coste.textoTotal))
            .font(Estilo.mono(28)).foregroundStyle(Estilo.texto).monospacedDigit()
            .accessibilityLabel(TextosZona02d.t("uso.coste.accesible-total", coste.textoTotal))
        nota(TextosZona02d.t("uso.coste.desglose", coste.textoEntrada, coste.textoCache, coste.textoSalida), Estilo.descripcion)
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            nota(TextosZona02d.t("uso.coste.precios-de", ServicioComparable.nombre(de: tarifas),
                                 TarifasUso.etiqueta(tarifas.consultadaEn)), Estilo.ayuda)
            if let pagina = tarifas.pagina {
                Link(TextosZona02d.t("uso.coste.ver-precios"), destination: pagina).font(Estilo.ayuda).foregroundStyle(Estilo.acento)
            }
        }
        if let aviso = tarifas.avisoAntiguedad {
            Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(TextosZona02d.t("uso.coste.accesible-aviso", aviso))
        }
        nota(AlcanceCoste.texto, Estilo.ayuda)
    }

    private func nota(_ texto: String, _ fuente: Estilo.TextoLectura) -> some View {
        Text(texto).font(fuente).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
    }

    private var opciones: [AccionMenuBrida] {
        ServicioComparable.todos.map { servicio in
            AccionMenuBrida(titulo: servicio.nombre, marcada: tarifas?.servicio == servicio.id) { elegir(servicio.tarifa) }
        } + [AccionMenuBrida(titulo: TextosZona02d.t("uso.coste.otra"), marcada: tarifas != nil && tarifas?.servicio == nil) {
            escribiendo = true
        }]
    }

    private func elegir(_ nueva: TarifasUso?) {
        if let nueva { nueva.guardar(defaults: defaults) } else { TarifasUso.olvidar(defaults: defaults) }
        tarifas = nueva
        escribiendo = false
        avisoCarga = nil
    }
}

/// Registro de depuración de la tabla de tarifas. Apagado por defecto: solo
/// se escribe si la app se lanza con `-depuracionTarifas <ruta>`.
enum DepuracionTarifas {
    static let ruta: String? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-depuracionTarifas"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }()

    /// Vigencia precargada solo para capturas de depuración: `-depuracionVigencia <texto>`.
    static let vigenciaInicial: String? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-depuracionVigencia"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }()

    static func registrar(_ linea: String) {
        guard let ruta else { return }
        let datos = Data((linea + "\n").utf8)
        if let manejador = FileHandle(forWritingAtPath: ruta) {
            manejador.seekToEndOfFile()
            manejador.write(datos)
            try? manejador.close()
        } else {
            FileManager.default.createFile(atPath: ruta, contents: datos)
        }
    }
}

/// Otra tarifa, escrita a mano. Es dueño de su borrador (`@State`): los campos escriben ahí y el error y «Usar esta tarifa»
/// leen ese mismo estado.
struct EditorTarifasUsoVista: View {
    let alAplicar: (TarifasUso) -> Void
    @State private var borrador: BorradorTarifasUso

    init(tarifas: TarifasUso?, alAplicar: @escaping (TarifasUso) -> Void) {
        self.alAplicar = alAplicar
        var inicial = BorradorTarifasUso(tarifas: tarifas)
        if let forzada = DepuracionTarifas.vigenciaInicial { inicial.vigencia = forzada }
        _borrador = State(initialValue: inicial)
    }

    var body: some View {
        let _ = DepuracionTarifas.registrar("render vigencia=\(borrador.vigencia) errorVig=\(borrador.errores[.vigencia] ?? "-") aplicarHabilitado=\(borrador.puedeAplicar)")
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            row(TextosZona02d.t("uso.coste.campo-entrada"), campo: .entrada, texto: $borrador.entrada)
            row(TextosZona02d.t("uso.coste.campo-cache"), campo: .cache, texto: $borrador.cache)
            row(TextosZona02d.t("uso.coste.campo-salida"), campo: .salida, texto: $borrador.salida)
            row(TextosZona02d.t("uso.coste.campo-vigencia"), campo: .vigencia, texto: $borrador.vigencia)
            row(TextosZona02d.t("uso.coste.campo-fuente"), campo: .fuente, texto: $borrador.fuente)
            row(TextosZona02d.t("uso.coste.campo-consulta"), campo: .consulta, texto: $borrador.consulta)

            Button(TextosZona02d.t("uso.coste.aplicar")) { borrador.tarifa.map(alAplicar) }
                .buttonStyle(.bridaPrimario)
                .disabled(!borrador.puedeAplicar)
                .accessibilityLabel(TextosZona02d.t("uso.coste.aplicar-accesible"))
        }
        .onChange(of: borrador) { _, nuevo in
            DepuracionTarifas.registrar("onChange vigencia=\(nuevo.vigencia) errorVig=\(nuevo.errores[.vigencia] ?? "-") aplicarHabilitado=\(nuevo.puedeAplicar)")
        }
    }

    private func row(_ etiqueta: String, campo: CampoTarifaUso,
                     texto: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(etiqueta)
            TextField("", text: texto)
                .textFieldStyle(.plain)
                .menuEdicionBrida { }
                .font(Estilo.mono(14))
                .foregroundStyle(Estilo.texto)
                .tint(Estilo.acento)
                .padding(.horizontal, Estilo.espacioControl)
                .frame(minHeight: Estilo.altoControl)
                .background(Estilo.relleno, in: Estilo.forma(.control))
                .marcoBrida(pieza: .control)
                .accessibilityLabel(etiqueta)
            if let error = borrador.errores[campo] {
                ErrorCampoTarifaUsoVista(etiqueta: etiqueta, mensaje: error)
            }
        }
    }

}

struct ErrorCampoTarifaUsoVista: View {
    let etiqueta: String
    let mensaje: String

    var etiquetaAccesible: String { TextosZona02d.t("uso.coste.accesible-error-campo", etiqueta, mensaje) }

    var body: some View {
        Text(mensaje)
            .font(Estilo.ayuda)
            .foregroundStyle(Estilo.estadoError)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(etiquetaAccesible)
    }
}
