//
//  VistaPlanCatalogo.swift — lo que se va a descargar, dentro de una ficha
//
//  Enseña qué motor lo usará, cuánto ocupa y si cabe; el resto va en «Detalles».
//  «Descargar» confirma lo que se ve, y la descarga se sigue en su sección.
//

import GestorModelosCore
import SwiftUI

struct VistaPlanCatalogo: View {
    let plan: EstadoPlanPreparado
    var sidecar: SidecarPlan? = nil
    /// Modalidad declarada por el artefacto del que salió el plan; nunca inferida.
    var modalidadClave: String? = nil
    /// Tipo de Civitai declarado por `explorar`: el plan explica a qué carpeta
    /// va.
    var tipoArtefacto: TipoArtefactoCivitai? = nil
    /// Raíz de pesos de imagen que usa el destino del plan, para la carpeta esperada.
    var raizImagen: String = AlmacenamientoConfig.rutaModelos(de: .imagen, componentes: ["imagen"])?.path ?? "/dev/null"
    /// Catálogo de motores con sus modalidades declaradas, si ya se leyó.
    var catalogo: [MotorCatalogo] = []
    /// Memoria de la máquina para el veredicto de voz y embeddings.
    var memoria: MemoriaCapacidad? = nil
    /// La ficha ya muestra el motor arriba: el plan no lo repite.
    var mostrarMotor = true
    /// Prepara la propuesta de `motor instalar` de un motor; sin cierre, se ofrece
    /// ir a Motores.
    var prepararInstalacion: ((String) -> Void)? = nil
    /// Cierra la ficha del explorador al enviar el plan a la cola (opcional).
    var cerrar: (() -> Void)? = nil
    /// Abre la confirmación de `plan ejecutar` en la ficha de origen, si el flujo
    /// lo proporciona.
    var confirmarDescargaDesdeFicha: ((RespuestaPlan) -> Void)? = nil
    /// Nombre legible del elemento de la ficha. Manda sobre el valor de la
    /// entrada de `planificar`, que en Civitai es el id numérico del modelo.
    var tituloLegible: String? = nil
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(EstadoSecciones.self) private var estado

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            switch plan.fase {
            case .inicial:
                EmptyView()
            case .cargando:
                EstadoCargando(seccion: TextosZona02d.t("plan-catalogo.cargando"))
            case let .noDisponible(mensaje):
                // El plan de voz o embeddings conserva su motor y el motivo; se
                // explican con la salida que corresponda.
                if let respuesta = plan.respuesta, respuesta.estado == .noDisponible {
                    planNoDisponible(respuesta, mensaje: mensaje)
                } else {
                    EstadoSinDatos(titulo: TextosZona02d.t("plan-catalogo.error-titulo"), causa: mensaje, esError: true)
                }
            case let .requiereCuenta(mensaje), let .error(mensaje):
                // «Planificar descarga», justo encima, ya reintenta: aquí solo causa y diagnóstico.
                EstadoSinDatos(titulo: TextosZona02d.t("plan-catalogo.error-titulo"), causa: mensaje, esError: true)
            case let .limite(segundos):
                Text(TextosZona02d.t("plan-catalogo.limite", segundos.map { TextosZona02d.t("ficha-catalogo.espera-segundos", "\($0)") } ?? ""))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            case .vacio, .cargandoMas:
                Text(TextosZona02d.t("plan-catalogo.sin-propuesta"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            case .listo:
                if let respuesta = plan.respuesta { detalle(respuesta) }
            }
        }
    }

    /// Motor que el backend eligió para este plan; sin dato no se afirma compatibilidad.
    static func motor(_ motor: MotorPlan) -> String {
        guard let id = motor.id, !id.isEmpty else { return TextosZona02d.t("comun.sin-dato") }
        var texto = id
        if let version = motor.version, !version.isEmpty {
            texto = TextosZona02d.t("comun.formato-dos-partes", texto, version)
        }
        if let instalado = motor.instalado {
            texto = TextosZona02d.t(instalado ? "plan-catalogo.motor-instalado" : "plan-catalogo.motor-por-instalar", texto)
        }
        return texto
    }

    /// Carpeta de destino: si la ruta termina en un archivo, su carpeta; sin ruta, «Sin dato».
    static func carpeta(_ ruta: String?) -> String {
        guard let ruta, !ruta.isEmpty else { return TextosZona02d.t("comun.sin-dato") }
        let nombre = (ruta as NSString).lastPathComponent
        let carpeta = nombre.contains(".") ? (ruta as NSString).deletingLastPathComponent : ruta
        return carpeta.abreviandoCarpetaPersonal
    }

    /// Carpeta esperada por tipo. Solo se pinta cuando `explorar` declaró el
    /// tipo; el plan real manda sobre esta proyección.
    static func carpetaEsperada(tipo: TipoArtefactoCivitai?, base: String?,
                                raiz: String) -> String {
        CarpetasCivitai.carpeta(raiz: raiz, tipo: tipo ?? .checkpoint, base: base)
            .abreviandoCarpetaPersonal
    }

    /// Formatos que el motor ejecuta como código: no se confirman sin escaneo
    /// limpio. GGUF y safetensors son datos, no se ejecutan.
    static func formatoEjecutable(_ formato: String?) -> Bool {
        switch formato?.lowercased() {
        case "pt", "pth", "ckpt", "bin", "pickle", "pkl": return true
        default: return false
        }
    }

    /// Archivos del plan que quedan bloqueados por escaneo no limpio.
    static func archivosSinConfirmar(_ archivos: [ArchivoPlan]) -> [ArchivoPlan] {
        archivos.filter { archivo in
            guard formatoEjecutable(archivo.formato) else { return false }
            return !(archivo.pickleScan?.lowercased() == "success"
                     && archivo.virusScan?.lowercased() == "success")
        }
    }

    /// Rótulo del motor ya instalado, compartido con la hoja de Recomendados.
    static var rotuloMotorElegido: String { TextosZona02d.t("plan-catalogo.motor-elegido") }
    /// El motor vive en Motores: allí se instala, se activa o se explica por qué no.
    private var irAMotores: (() -> Void)? {
        {
            if let seccion = Seccion.todasPorId["motores"] { estado.seleccionar(seccion) }
        }
    }

    /// Plan sin motor: solo el rechazo del motor tiene bloque propio. Otro
    /// `no_disponible` (destino o archivo) conserva el mensaje del backend sin
    /// atribuirlo al motor.
    @ViewBuilder
    private func planNoDisponible(_ respuesta: RespuestaPlan, mensaje: String) -> some View {
        let encaje = respuesta.clasificacion?.encaje
        if Self.esRechazoDelMotor(respuesta, encaje: encaje) {
            bloqueMotorNoDisponible(respuesta, encaje: encaje, mensaje: mensaje)
        } else {
            EstadoSinDatos(titulo: TextosZona02d.t("plan-catalogo.error-titulo"), causa: mensaje, esError: true)
        }
    }

    /// El backend rechazó el modelo por el motor (`sin_motor` o con encaje).
    static func esRechazoDelMotor(_ respuesta: RespuestaPlan, encaje: EncajePlan?) -> Bool {
        if encaje != nil { return true }
        if case let .fallo(codigo, _) = respuesta.error { return codigo == "sin_motor" }
        return false
    }

    @ViewBuilder
    private func bloqueMotorNoDisponible(
        _ respuesta: RespuestaPlan, encaje: EncajePlan?, mensaje: String
    ) -> some View {
        let estadoMotor = MotorPorModalidad.estado(
            motor: respuesta.motor, modalidadClave: modalidadClave, catalogo: catalogo, encaje: encaje)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: modalidadClave, juicio: respuesta.encaje, encaje: encaje,
            compatibilidad: respuesta.compatibilidad, memoria: memoria)
        let motorInstalado = respuesta.motor.instalado == true || encaje?.instalado == true
        let titulo = motorInstalado ? TextosZona02d.t("plan-catalogo.motor-no-sirve") : TextosZona02d.t("plan-catalogo.motor-no-disponible")
        let causa = motorInstalado
            ? TextosZona02d.t("plan-catalogo.motor-instalado-no-puede")
            : TextosZona02d.t("plan-catalogo.motor-no-instalado")
        let accion = motorInstalado
            ? (cerrar.map { (TextosZona02d.t("plan-catalogo.elegir-otro"), $0) })
            : irAMotores.map { (TextosZona02d.t("plan-catalogo.ver-motores"), $0) }
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            if mostrarMotor, estadoMotor.motorDeclarado != nil {
                BloqueMotorPlan(estado: estadoMotor, memoria: veredicto,
                                rotuloElegido: Self.rotuloMotorElegido,
                                prepararInstalacion: prepararInstalacion,
                                verMotores: irAMotores,
                                muestraMotivo: false, muestraMemoria: false)
            }
            EstadoSinDatos(titulo: titulo, causa: causa, esError: false,
                           accion: accion?.0, refrescar: accion?.1)
            // El motivo del backend es el dato; se abre a petición para no
            // llenar la ficha con identificadores de repositorios y motores.
            if !mensaje.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DesplegableBrida(TextosZona02d.t("plan-catalogo.por-que")) {
                    Text(mensaje)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Estilo.espacioControl)
                        .seleccionBrida()
                }
            }
        }
    }

    @ViewBuilder
    private func detalle(_ respuesta: RespuestaPlan) -> some View {
        let encaje = respuesta.clasificacion?.encaje
        let estadoMotor = MotorPorModalidad.estado(
            motor: respuesta.motor, modalidadClave: modalidadClave, catalogo: catalogo, encaje: encaje)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: modalidadClave, juicio: respuesta.encaje, encaje: encaje,
            compatibilidad: respuesta.compatibilidad, memoria: memoria)
        DesplegableBrida(TextosZona02d.t("plan-catalogo.plan-preparado"), abierto: true) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02d.t("modalidad.modalidad"))
                    InsigniaModalidad(clave: modalidadClave)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                if mostrarMotor {
                    BloqueMotorPlan(estado: estadoMotor, memoria: veredicto,
                                    rotuloElegido: Self.rotuloMotorElegido,
                                    prepararInstalacion: prepararInstalacion,
                                    verMotores: irAMotores)
                        .accessibilityIdentifier("plan-motor-modalidad")
                }
                FilaClaveValor(TextosZona02d.t("plan-catalogo.espacio"), PresentacionCatalogo.tamano(respuesta.destino.bytesNecesarios), anchoClave: 104)
                AvisoEspacioPlan(destino: respuesta.destino)
                AvisoArchivosSinComprobar(archivos: respuesta.archivos)
                DesplegableBrida(TextosZona02d.t("comun.detalles")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        if let tipo = tipoArtefacto {
                            // La carpeta esperada por el tipo declarado, junto a la real.
                            FilaClaveValor(TextosZona02d.t("plan-catalogo.tipo"), tipo.titulo, anchoClave: 104)
                            FilaClaveValor(TextosZona02d.t("plan-catalogo.carpeta-por-tipo"),
                                           Self.carpetaEsperada(tipo: tipo,
                                                                base: respuesta.referencia.civitai?.versionId
                                                                    .flatMap { _ in respuesta.archivos.first?.cuantizacion },
                                                                raiz: raizImagen),
                                           anchoClave: 104)
                                .tooltipBrida(TextosZona02d.t("plan-catalogo.carpeta-ayuda"))
                        }
                        FilaClaveValor(TextosZona02d.t("plan-catalogo.archivos"), FormatoNumeros.entero(respuesta.archivos.count), anchoClave: 104)
                        FilaClaveValor(TextosZona02d.t("plan-catalogo.carpeta"), Self.carpeta(respuesta.destino.ruta), anchoClave: 104)
                        FilaClaveValor(TextosZona02d.t("comun.origen"), respuesta.entrada.valor ?? respuesta.entrada.origen, anchoClave: 104)
                        FilaClaveValor(TextosZona02d.t("plan-catalogo.valido-hasta"), FormatoNumeros.fecha(texto: respuesta.expiraEn), anchoClave: 104)
                        FilaClaveValor(TextosZona02d.t("comun.plan"), respuesta.planId ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 104)
                        if !respuesta.pasos.isEmpty {
                            FilaClaveValor(TextosZona02d.t("estudio.musica.pasos"), respuesta.pasos.map { PalabrasServicio.texto($0.id.rawValue) }.joined(separator: " → "),
                                           anchoClave: 104)
                        }
                        if let sidecar = respuesta.sidecar ?? sidecar { VistaSidecarPlan(sidecar: sidecar) }
                    }
                    .padding(.top, Estilo.espacioControl)
                }
                accionPlan(respuesta)
            }
            .padding(.top, Estilo.espacioControl)
        }
        // Sin etiqueta en el contenedor: en SwiftUI una etiqueta aquí se
        // propaga a cada hijo y VoiceOver leía «Plan de descarga preparado»
        // doce veces, sin los archivos, el espacio ni la carpeta. El nombre lo
        // da el desplegable que ya encabeza el bloque.
    }

    @ViewBuilder
    private func accionPlan(_ respuesta: RespuestaPlan) -> some View {
        let hayBloqueados = !Self.archivosSinConfirmar(respuesta.archivos).isEmpty
        if let confirmarDescargaDesdeFicha {
            Button(TextosZona02d.t("plan-catalogo.descargar")) {
                confirmarDescargaDesdeFicha(respuesta)
            }
            .disabled(hayBloqueados)
            .accessibilityLabel(TextosZona02d.t("plan-catalogo.descargar-accesible"))
            .accessibilityHint(hayBloqueados ? TextosZona02d.t("plan-catalogo.bloqueado-ayuda") : "")
        } else {
            Button(TextosZona02d.t("plan-catalogo.descargar")) {
                let titulo = TituloPlanCatalogo.titulo(
                    nombre: tituloLegible, valorEntrada: respuesta.entrada.valor, origen: respuesta.entrada.origen,
                    respaldo: TextosZona02d.t("plan-catalogo.titulo-explorador"))
                Task { [descargas] in await descargas.descargar(respuesta, titulo: titulo) }
                if let seccion = Seccion.todasPorId["descargas"] { estado.seleccionar(seccion) }
                cerrar?()
            }
            .buttonStyle(.bridaPrimario)
            .deshabilitadaPorCondicion(.descargar)
            .disabled(hayBloqueados)
            .accessibilityLabel(TextosZona02d.t("plan-catalogo.descargar-ahora-accesible"))
            .accessibilityHint(hayBloqueados ? TextosZona02d.t("plan-catalogo.bloqueado-ayuda") : "")
        }
    }
}

/// Un archivo que puede ejecutar código y no tiene escaneo limpio no se descarga, y aquí se dice cuál es.
struct AvisoArchivosSinComprobar: View {
    let archivos: [ArchivoPlan]

    var body: some View {
        let bloqueados = VistaPlanCatalogo.archivosSinConfirmar(archivos)
        if !bloqueados.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.bloqueado).foregroundStyle(Estilo.estadoTrabajando)
                    .accessibilityHidden(true)
                Text(bloqueados.count == 1
                     ? TextosZona02d.t("plan-catalogo.bloqueado-uno", bloqueados[0].nombre)
                     : TextosZona02d.t("plan-catalogo.bloqueados-varios",
                                       TextosZona02d.cantidad(bloqueados.count,
                                                              uno: "plan-catalogo.ejecutable-uno",
                                                              varios: "plan-catalogo.ejecutable-otros")))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct VistaSidecarPlan: View {
    let sidecar: SidecarPlan

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaClaveValor(TextosZona02d.t("comun.modelo"), sidecar.modeloId ?? sidecar.repo ?? TextosZona02d.t("plan-catalogo.no-indicado"), anchoClave: 104)
            FilaClaveValor(TextosZona02d.t("plan-catalogo.version"), sidecar.versionId ?? sidecar.revision ?? TextosZona02d.t("plan-catalogo.no-indicado"), anchoClave: 104)
            FilaClaveValor(TextosZona02d.t("plan-catalogo.palabras-entrenadas"),
                           sidecar.palabrasEntrenadas?.joined(separator: ", ").nilSiVacio ?? TextosZona02d.t("plan-catalogo.no-indicado"),
                           anchoClave: 140)
            FilaClaveValor("SHA-256", sidecar.sha256 ?? TextosZona02d.t("plan-catalogo.no-indicado"), anchoClave: 104)
        }
    }
}

private extension String {
    var nilSiVacio: String? { isEmpty ? nil : self }
}
