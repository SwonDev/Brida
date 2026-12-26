//
//  ModelosBarraVista.swift — los modelos cargados, con sus acciones y su detalle
//
//  Una fila por modelo cargado: nombre, memoria que ocupa, si está fijado o trabajando, y las
//  acciones «Quitar de la memoria» y «Mantener cargado». El detalle técnico (contexto, motor,
//  velocidad, puerto, razonamiento, desde cuándo y de qué disco) y OMP viven en el menú ⋯ de cada fila. Los modelos apagados no se listan en
//  la barra: se cargan desde la app, el Asistente o «Añadir modelos».
//

import GestorModelosCore
import SwiftUI

struct ModelosBarraVista: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    /// Cuánto ocupa cada uno; sobra cuando solo hay uno y ya es la cifra de arriba.
    var conMemoria = true

    var body: some View {
        let consumidores = Self.ordenConsumos(instantanea.modelosCargados)
        if !consumidores.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(consumidores.enumerated()), id: \.element.id) { indice, modelo in
                    ModeloCargadoBarra(
                        vm: vm, modelo: modelo,
                        origen: instantanea.almacenamientos?.lineaOrigen(
                            modelo: modelo.id, motor: modelo.motorActual, troncal: vm.nombreAlmacenamiento),
                        conMemoria: conMemoria,
                        destacada: indice == 0 && modelo.ramGib != nil && (vm.indicador.fraccionTecho ?? 0) >= 0.9)
                }
            }
            .padding(.top, 4)
        }
    }

    /// Consumidores de mayor a menor; los que no tienen huella medida van al final y,
    /// entre empates, por id: el orden es estable.
    nonisolated static func ordenConsumos(_ modelos: [ModeloBarra]) -> [ModeloBarra] {
        modelos.sorted { izquierda, derecha in
            let a = izquierda.ramGib ?? -1
            let b = derecha.ramGib ?? -1
            if a != b { return a > b }
            return izquierda.id < derecha.id
        }
    }
}

struct ModeloCargadoBarra: View {
    let vm: BarraVM
    let modelo: ModeloBarra
    /// «Desde Disco del Mac · motor en Disco del Mac»; `nil` si no se sabe.
    var origen: String? = nil
    var conMemoria = true

    /// Cerca del techo, el botón del que más ocupa es la acción principal.
    var destacada = false

    private var fijado: Bool {
        vm.instantanea?.retencion?.ajustes[modelo.id]?.mantener == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(modelo.nombre)
                    .font(DisenoBarra.lectura(12))
                    .foregroundStyle(DisenoBarra.texto)
                    .enteroBarra()
                    .help(modelo.identificadorCompleto)
                if fijado {
                    InsigniaBarra(texto: TextosZona02e.t("barra.modelo.fijado"), tono: .activo)
                }
                Spacer(minLength: 8)
                if !conMemoria {
                    EmptyView()
                } else if let ram = modelo.ramGib {
                    Text(modelo.reposo?.corta() ?? FormatoNumeros.gib(ram))
                        .font(DisenoBarra.mono(12))
                        .foregroundStyle(DisenoBarra.texto)
                        .monospacedDigit()
                        .fixedSize()
                        .help(modelo.reposo?.frase() ?? "")
                        .accessibilityLabel(modelo.reposo?.frase() ?? FormatoNumeros.gib(ram))
                } else {
                    // lectura de huella: un modelo cargado sin huella medida sigue en la
                    // lista con sus acciones; se dice que su memoria no se pudo medir.
                    Text(TextosZona02e.t("barra.modelo.memoria-sin-medir"))
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .enteroBarra()
                }
                MenuAccionesModeloBarra(vm: vm, modelo: modelo, origen: origen)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            HStack(spacing: 6) {
                Button(TextosZona02e.t("barra.modelo.descargar-memoria")) { vm.solicitar(.descargarModelo(modelo.id)) }
                    .buttonStyle(EstiloBotonBarra(tipo: destacada ? .primario : .secundario, mini: true))
                    .aroFocoBarra()
                    .help(destacada
                          ? TextosZona02e.t("barra.modelo.ayuda-descarga-destacada")
                          : TextosZona02e.t("barra.modelo.ayuda-descarga", modelo.nombre))
                    .accessibilityLabel(TextosZona02e.t("barra.modelo.descargar-accesible", modelo.nombre))
                Button(fijado ? TextosZona02e.t("barra.modelo.dejar-mantener") : TextosZona02e.t("barra.modelo.mantener-cargado")) {
                    vm.solicitar(.retencionMantener(id: modelo.id, mantener: !fijado))
                }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .help(fijado
                      ? TextosZona02e.t("barra.modelo.ayuda-dejar-fijado", modelo.nombre)
                      : TextosZona02e.t("barra.modelo.ayuda-fijado", modelo.nombre))
                .accessibilityLabel(fijado ? TextosZona02e.t("barra.modelo.dejar-mantener-accesible", modelo.nombre) : TextosZona02e.t("barra.modelo.mantener-accesible", modelo.nombre))
                Spacer(minLength: 0)
                // Está en la lista porque está cargado: solo se señala si además trabaja.
                if modelo.trabajando { InsigniaBarra(texto: modelo.estadoTexto, tono: .enMarcha) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .overlay(alignment: .bottom) { ReglaBarra().opacity(0.6) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02e.t("barra.modelo.fila-accesible", modelo.nombre, modelo.estadoTexto, fijado ? ", \(TextosZona02e.t("barra.modelo.fijado"))" : ""))
    }
}

/// El menú ⋯ de cada modelo cargado: el detalle técnico y OMP. La marca de la opción
/// la dibuja el propio menú del sistema; el clic envía la orden a la barra.
struct MenuAccionesModeloBarra: View {
    let vm: BarraVM
    let modelo: ModeloBarra
    var origen: String? = nil

    var body: some View {
        Menu {
            if let desde = modelo.cargadoDesde { Text(FormatoNumeros.cargadoDesde(desde)) }
            if let origen { Text(origen) }
            if !detalle.isEmpty { Text(detalle) }
            let omp = vm.opcionOMP(modelo)
            Button(omp.titulo, action: omp.pulsar)
            Divider()
            Menu(TextosZona02e.t("barra.modelo.contexto-titulo", modelo.contextoVisible ?? TextosZona02e.t("barra.modelo.sin-dato"))) {
                if modelo.opcionesContexto.isEmpty {
                    Text(TextosZona02e.t("barra.modelo.sin-opciones-contexto"))
                } else {
                    ForEach(modelo.opcionesContexto, id: \.self) { tokens in
                        OpcionMenuBarra(titulo: FormatoNumeros.contexto(tokens),
                                        activo: modelo.contextoEsActivo(tokens)) {
                            vm.solicitar(.contexto(ident: modelo.id, tokens: tokens))
                        }
                    }
                    Divider()
                    Text(TextosZona02e.t("barra.modelo.contexto-aplica"))
                }
            }
            Menu(TextosZona02e.t("barra.modelo.motor-titulo", MotoresBarra.nombre(modelo.motorActual))) {
                if modelo.motores.count < 2 {
                    Text(TextosZona02e.t("barra.modelo.motor-unico"))
                } else {
                    ForEach(modelo.motores, id: \.self) { motor in
                        if let motivo = vm.instantanea?.motores.motivoParaNoElegir(motor) {
                            // Su ficha explica la causa y el riesgo, y deja usarlo igualmente.
                            Button(TextosZona02e.t("barra.modelo.no-se-puede", MotoresBarra.nombre(motor), motivo)) { vm.abrirFichaMotor(motor) }
                        } else {
                            OpcionMenuBarra(titulo: MotoresBarra.nombre(motor),
                                            activo: motor == modelo.motorActual) {
                                vm.solicitar(.motor(ident: modelo.id, motor: motor))
                            }
                        }
                    }
                    Divider()
                    Text(TextosZona02e.t("barra.modelo.motor-recarga"))
                }
            }
            if let servidor = vm.instantanea?.servidores.first(where: { $0.propio && $0.clave == modelo.id }) {
                MenuPuertoBarra(vm: vm, servidor: servidor)
            }
            Menu(TextosZona02e.t("barra.modelo.razonamiento-titulo", etiquetaRazonamiento)) {
                if modelo.nivelesRazonamiento.isEmpty {
                    Text(TextosZona02e.t("barra.modelo.niveles-vacios"))
                } else {
                    OpcionMenuBarra(titulo: TextosZona02e.t("barra.modelo.decide-cada-programa"),
                                    activo: modelo.razonamiento == "auto") {
                        vm.solicitar(.razonamiento(ident: modelo.id, nivel: "auto"))
                    }
                    ForEach(modelo.nivelesRazonamiento) { nivel in
                        OpcionMenuBarra(titulo: nivel.etiqueta,
                                        activo: nivel.clave == modelo.razonamiento) {
                            vm.solicitar(.razonamiento(ident: modelo.id, nivel: nivel.clave))
                        }
                    }
                    if modelo.razonamiento != "auto" {
                        Divider()
                        if modelo.razonamientoForzar {
                            Button(TextosZona02e.t("barra.modelo.dejar-imponer")) { vm.solicitar(.imponer(ident: modelo.id, forzar: false)) }
                        } else {
                            Button(TextosZona02e.t("barra.modelo.imponer-todos")) { vm.solicitar(.imponer(ident: modelo.id, forzar: true)) }
                            Text(TextosZona02e.t("barra.modelo.sin-imponer"))
                        }
                    }
                }
            }
        } label: {
            // Un `Menu` mide su etiqueta por el tamaño intrínseco; un trazo (`Shape`)
            // no tiene, así que el icono se apoyaría en un hueco de 0×0. El fondo
            // transparente fija el tamaño real del disparador.
            ImagenIconoBarra(icono: .masAcciones, lado: 14, color: DisenoBarra.textoSecundario)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(TextosZona02e.t("barra.modelo.acciones", modelo.nombre))
        .accessibilityLabel(TextosZona02e.t("barra.modelo.acciones", modelo.nombre))
    }

    /// Lo que no tiene su propia opción en el menú.
    private var detalle: String {
        [modelo.vision ? TextosZona02e.t("barra.modelo.vision") : nil,
         modelo.tokS.map { "~\(FormatoNumeros.decimal($0, fraccion: 0...0)) tok/s" }].compactMap(\.self).joined(separator: " · ")
    }

    private var etiquetaRazonamiento: String {
        let etiqueta = MotoresBarra.etiquetaNivel(modelo.nivelesRazonamiento, clave: modelo.razonamiento)
        guard modelo.razonamientoForzar, modelo.razonamiento != "auto" else { return etiqueta }
        return TextosZona02e.t("barra.modelo.razonamiento-para-todos", etiqueta)
    }
}

/// Opción marcada de un menú de la barra. La marca la dibuja el propio menú del
/// sistema a partir del estado, así que no se escribe ningún carácter ni se
/// inventa un icono; el clic envía la orden a la barra como cualquier `Button`.
struct OpcionMenuBarra: View {
    let titulo: String
    let activo: Bool
    let alPulsar: () -> Void

    /// La marca es el estado del `Toggle`: sale del modelo en cada construcción
    /// y nunca se guarda una copia. Pulsar solo avisa; el modelo decide si el
    /// valor cambia y la vista se reconstruye con la marca nueva.
    var estado: Binding<Bool> {
        Binding(get: { activo }, set: { _ in alPulsar() })
    }

    var body: some View {
        Toggle(titulo, isOn: estado)
    }
}