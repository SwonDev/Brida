//
//  VistaMemoriaPersonas.swift — hoja «Memoria y personas» del Asistente
//
//  Ver, editar y borrar lo que la persona ha pedido recordar, y gestionar sus personas.
//  Todo se guarda solo con un botón; los borrados piden confirmación en la misma fila.
//

import SwiftUI
import GestorModelosCore

struct VistaMemoriaPersonas: View {
    @Environment(\.cerrarBrida) private var cerrarBrida
    let almacen: AlmacenChatVLM

    @State private var memoria: AlmacenMemoriaPersonas
    @State private var nuevoDato = ""
    @State private var hechoEditando: UUID?
    @State private var textoEdicion = ""
    /// Lo que decía el dato al empezar a editarlo.
    @State private var textoAlAbrir = ""
    @State private var hechoABorrar: UUID?
    @State private var confirmarBorrarMemoria = false

    @State private var personaEditando: UUID?
    @State private var nombrePersona = ""
    @State private var instruccionesPersona = ""
    @State private var modeloPersona = ""
    @State private var herramientasPersona = Set<String>()
    @State private var personaABorrar: UUID?

    init(almacen: AlmacenChatVLM, confirmandoBorrado: Bool = false) {
        self.almacen = almacen
        _confirmarBorrarMemoria = State(initialValue: confirmandoBorrado)
        _memoria = State(initialValue: almacen.memoriaPersonas)
    }

    var body: some View {
        // El contenido se desplaza y ocupa el alto que deje la ventana; «Cerrar» queda fuera del
        // desplazamiento y no se comprime. La altura ideal no fuerza la hoja a crecer: en 900×600
        // el área desplazable se encoge y «Cerrar» sigue visible.
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    if !memoria.disponible {
                        Text(ErrorMemoriaPersonasAsistente.volumenNoMontado.mensaje)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    seccionMemoria
                    ReglaBrida()
                    seccionPersonas
                }
                .padding(Estilo.espacioTarjeta)
            }
            .barrasBrida()
            .frame(minHeight: 120, idealHeight: 320, maxHeight: .infinity)
            ReglaBrida()
            // Lo que ha pasado al guardar se ve siempre, sin desplazarse hasta el final.
            HStack(spacing: Estilo.espacioTarjeta) {
                if let error = memoria.error {
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cerrar")) { cerrarBrida() }
                    .buttonStyle(.bridaSecundario)
            }
            .padding(Estilo.espacioTarjeta)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { memoria.recargar() }
    }

    // MARK: - Memoria

    private var seccionMemoria: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("memoria.titulo")).font(Estilo.encabezado)
            Text(TextosZona02a.t("memoria.descripcion"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let aviso = memoria.avisoDeCopia {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .bottom, spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02a.t("memoria.campo.indicacion"), texto: $nuevoDato)
                    .accessibilityLabel(TextosZona02a.t("memoria.campo.accesible"))
                Button(TextosZona02a.t("memoria.guardar-dato")) {
                    if memoria.recordar(nuevoDato, origen: nil) { nuevoDato = "" }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(nuevoDato.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !memoria.disponible)
            }
            if memoria.hechos.isEmpty {
                Text(TextosZona02a.t("memoria.vacio")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(memoria.hechos) { hecho in
                    filaHecho(hecho)
                    ReglaBrida()
                }
            }
            if !memoria.hechos.isEmpty || memoria.hayCopiasApartadas { borrarTodo }
        }
    }

    @ViewBuilder
    private var borrarTodo: some View {
        if confirmarBorrarMemoria {
            Text(TextosZona02a.t(memoria.hayCopiasApartadas ? "memoria.confirmar-borrar-copias" : "memoria.confirmar-borrar-todo"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t("comun.confirmar")) {
                    _ = memoria.borrarMemoria()
                    confirmarBorrarMemoria = false
                }
                .buttonStyle(.bridaSecundario)
                Button(TextosZona02a.t("comun.cancelar")) { confirmarBorrarMemoria = false }
                    .buttonStyle(.bridaSecundario)
            }
        } else {
            Button(TextosZona02a.t("memoria.borrar-todo")) { confirmarBorrarMemoria = true }
                .buttonStyle(.bridaSecundario)
        }
    }

    @ViewBuilder
    private func filaHecho(_ hecho: HechoAsistente) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if hechoEditando == hecho.id {
                CampoTextoBrida(TextosZona02a.t("memoria.campo.dato"), texto: $textoEdicion)
                    .onChange(of: hecho.texto) { _, ahora in
                        (textoEdicion, textoAlAbrir) = EdicionCompartida.texto(
                            escrito: textoEdicion, alAbrir: textoAlAbrir, ahora: ahora)
                    }
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02a.t("comun.guardar-cambios")) {
                        if memoria.editarHecho(hecho.id, texto: textoEdicion, alAbrir: textoAlAbrir) {
                            hechoEditando = nil
                        } else if let ahora = memoria.hechos.first(where: { $0.id == hecho.id })?.texto {
                            (textoEdicion, textoAlAbrir) = EdicionCompartida.texto(
                                escrito: textoEdicion, alAbrir: textoAlAbrir, ahora: ahora, avisado: true)
                        }
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(textoEdicion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(TextosZona02a.t("comun.cancelar")) { hechoEditando = nil }
                        .buttonStyle(.bridaSecundario)
                }
            } else {
                Text(hecho.texto).font(Estilo.cuerpo).fixedSize(horizontal: false, vertical: true)
                Text(procedencia(hecho)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                HStack(spacing: Estilo.espacioControl) {
                    if hechoABorrar == hecho.id {
                        Text(TextosZona02a.t("memoria.confirmar-borrar-uno")).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        Button(TextosZona02a.t("comun.confirmar")) {
                            _ = memoria.borrarHecho(hecho.id)
                            hechoABorrar = nil
                        }
                        .buttonStyle(.bridaSecundario)
                        Button(TextosZona02a.t("comun.cancelar")) { hechoABorrar = nil }
                            .buttonStyle(.bridaSecundario)
                    } else {
                        Button(TextosZona02a.t("memoria.editar")) {
                            textoEdicion = hecho.texto
                            textoAlAbrir = hecho.texto
                            hechoEditando = hecho.id
                        }
                        .buttonStyle(.bridaSecundario)
                        Button(TextosZona02a.t("comun.borrar")) { hechoABorrar = hecho.id }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02a.t("memoria.borrar.accesible", hecho.texto))
                    }
                }
            }
        }
        .padding(.vertical, Estilo.espacioMicro)
    }

    /// Origen legible: nunca un id. Si la conversación ya no existe, se dice así.
    private func procedencia(_ hecho: HechoAsistente) -> String {
        guard let origen = hecho.origen else {
            return TextosZona02a.t("memoria.procedencia.manual", FormatoNumeros.fechaAbreviada(hecho.creado))
        }
        let existe = almacen.conversaciones.contains { $0.id == origen.conversacionID }
        let fecha = FormatoNumeros.fechaAbreviada(origen.fecha)
        let titulo = existe ? TextosZona02a.t("memoria.procedencia.de-conversacion", origen.conversacionTitulo) : TextosZona02a.t("memoria.procedencia.borrada")
        return TextosZona02a.t("memoria.procedencia.guardado", titulo, fecha)
    }

    // MARK: - Personas

    private var seccionPersonas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("personas.titulo")).font(Estilo.encabezado)
            Text(TextosZona02a.t("personas.descripcion"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if memoria.personas.isEmpty {
                Text(TextosZona02a.t("personas.vacio")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            ForEach(memoria.personas) { persona in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(persona.nombre).font(Estilo.cuerpo)
                        Text(persona.modelo.map { TextosZona02a.t("personas.modelo", $0) } ?? TextosZona02a.t("personas.modelo-chat"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        Text(resumenHerramientas(persona))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: 0)
                    if personaABorrar == persona.id {
                        Button(TextosZona02a.t("comun.confirmar")) {
                            _ = memoria.borrarPersona(persona.id)
                            personaABorrar = nil
                        }
                        .buttonStyle(.bridaSecundario)
                        Button(TextosZona02a.t("comun.cancelar")) { personaABorrar = nil }
                            .buttonStyle(.bridaSecundario)
                    } else {
                        Button(TextosZona02a.t("memoria.editar")) { cargarPersona(persona) }
                            .buttonStyle(.bridaSecundario)
                        Button(TextosZona02a.t("comun.borrar")) { personaABorrar = persona.id }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02a.t("personas.borrar.accesible", persona.nombre))
                    }
                }
                .padding(.vertical, Estilo.espacioMicro)
                ReglaBrida()
            }
            formularioPersona
        }
    }

    private var formularioPersona: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(personaEditando == nil ? TextosZona02a.t("personas.nueva") : TextosZona02a.t("personas.editar")).font(Estilo.etiqueta)
                .foregroundStyle(Estilo.textoEnfasis)
            CampoTextoBrida(TextosZona02a.t("personas.campo.nombre"), texto: $nombrePersona)
                .accessibilityLabel(TextosZona02a.t("personas.campo.nombre-accesible"))
            CampoPromptBrida(indicacion: TextosZona02a.t("personas.campo.instrucciones"), texto: $instruccionesPersona, lineas: 2...5)
            MenuBrida(TextosZona02a.t("personas.campo.modelo"), opciones: opcionesModelo, seleccion: $modeloPersona)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02a.t("personas.herramientas")).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis)
                Text(TextosZona02a.t("personas.herramientas-descripcion"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(CatalogoHerramientasBrida.elegibles) { area in
                    Text(verbatim: area.titulo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .padding(.top, Estilo.espacioControl)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(area.herramientas) { herramienta in
                        InterruptorBrida(herramienta.titulo, activo: bindingHerramienta(herramienta.nombre))
                    }
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(personaEditando == nil ? TextosZona02a.t("personas.crear") : TextosZona02a.t("personas.guardar")) {
                    let guardada = memoria.guardarPersona(id: personaEditando, nombre: nombrePersona,
                                                          instrucciones: instruccionesPersona,
                                                          modelo: modeloPersona.isEmpty ? nil : modeloPersona,
                                                          herramientas: herramientasGuardadas)
                    if guardada { limpiarFormulario() }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(nombrePersona.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !memoria.disponible)
                if personaEditando != nil {
                    Button(TextosZona02a.t("comun.cancelar")) { limpiarFormulario() }
                        .buttonStyle(.bridaSecundario)
                }
            }
        }
    }

    private var opcionesModelo: [(valor: String, titulo: String)] {
        [(valor: "", titulo: TextosZona02a.t("personas.modelo-del-chat"))]
            + almacen.modelosValidos().map { (valor: $0, titulo: NombreModelo.presentable($0)) }
    }

    private func cargarPersona(_ persona: PersonaAsistente) {
        personaEditando = persona.id
        nombrePersona = persona.nombre
        instruccionesPersona = persona.instrucciones
        modeloPersona = persona.modelo ?? ""
        herramientasPersona = Set(persona.herramientas)
    }

    private func limpiarFormulario() {
        personaEditando = nil
        nombrePersona = ""
        instruccionesPersona = ""
        modeloPersona = ""
        herramientasPersona = []
    }

    /// Herramientas marcadas en el formulario, en orden de catálogo.
    private var herramientasGuardadas: [String] {
        CatalogoHerramientasBrida.nombres.filter { herramientasPersona.contains($0) }
    }

    /// Enlace por herramienta del catálogo para el interruptor del formulario.
    private func bindingHerramienta(_ nombre: String) -> Binding<Bool> {
        Binding(
            get: { herramientasPersona.contains(nombre) },
            set: { activo in
                if activo { herramientasPersona.insert(nombre) } else { herramientasPersona.remove(nombre) }
            }
        )
    }

    /// Resumen de herramientas para la fila de la persona.
    private func resumenHerramientas(_ persona: PersonaAsistente) -> String {
        persona.herramientas.isEmpty
            ? TextosZona02a.t("personas.sin-herramientas")
            : TextosZona02a.t("personas.herramientas-cuenta", String(persona.herramientas.count))
    }
}
