//
//  VistaAjustes+Privacidad.swift — centro de privacidad
//
//  Los datos se leen al inicializar el estado, no en onAppear: escribir estado
//  al aparecer dentro de la rejilla propia de Ajustes provocaba un bucle de
//  medida que llegaba a bloquear la ventana.
//

import GestorModelosCore
import SwiftUI

struct PrivacidadAjustesVista: View {
    @Environment(AlmacenApp.self) private var almacen
    enum Accion: String {
        case registro, cache, instantanea
    }

    struct Datos {
        var registros: [EntradaRedPrivada]
        var bytesCache: Int64
        var bytesPreferencias: Int64
        var rutaFavoritos: String

        static func leer() -> Datos {
            // Solo datos dentro del contenedor permitido de la app. Nunca se
            // consulta ~/Library/Preferences ni /Volumes al construir la vista:
            // son rutas fuera de política y pueden bloquear la ventana.
            let base = AlmacenBrida.base()
            return Datos(
                registros: RegistroPrivacidad.compartido.entradas(),
                bytesCache: 0,
                bytesPreferencias: Self.bytesDatosApp(base),
                rutaFavoritos: Self.rutaFavoritos(base))
        }

        /// Tamaño de los archivos propios en el contenedor de esta instancia
        /// (Application Support/Brida o la ranura pedida). Devuelve 0 si no hay
        /// una ruta permitida o no se puede medir.
        static func bytesDatosApp() -> Int64 { bytesDatosApp(AlmacenBrida.base()) }

        static func bytesDatosApp(_ base: URL) -> Int64 {
            guard let subpaths = try? FileManager.default.subpathsOfDirectory(atPath: base.path)
            else { return 0 }
            var total: Int64 = 0
            for subpath in subpaths {
                let url = base.appendingPathComponent(subpath)
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                      let tamano = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                else { continue }
                total += Int64(tamano)
            }
            return total
        }

        /// Ruta legible del archivo de favoritos; nunca se inventa si el disco elegido no está.
        static func rutaFavoritos(_ base: URL) -> String {
            guard base != BaseSegunTroncal.inerte else {
                return TextosZona02c.t("privacidad.almacenamiento-no-disponible")
            }
            let archivo = base.appendingPathComponent("favoritos.json", isDirectory: false)
            return (archivo.path as NSString).abbreviatingWithTildeInPath
        }
    }

    private let datos = Datos.leer()
    @State private var confirmar: Accion?
    @State private var cache = AlmacenCacheAjustes()
    @State private var nota = ""
    @State private var confirmarRotacion = false
    @State private var confirmarRevocacionOperador = false
    @State private var huellaOperadorARevocar: String?
    @State private var autorizandoClavePruebas = false
    @State private var mensajeAutorizacionClavePruebas = ""
    private let modoFirma = SeleccionAlmacenFirmaBrida.modoActual()


    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("privacidad.titulo"),
                   detalle: TextosZona02c.t("privacidad.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02c.t("privacidad.red-app"))
                ForEach(PresentacionPrivacidad.hosts) { contacto in
                    FilaClaveValor(contacto.nombre, contacto.proposito, anchoClave: 210)
                }
                Text(TextosZona02c.t("privacidad.red-ayuda"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                ReglaBrida()

                EtiquetaBrida(TextosZona02c.t("privacidad.ultimas-peticiones"))
                if datos.registros.isEmpty {
                    EstadoSinDatos(
                        titulo: TextosZona02c.t("privacidad.sin-peticiones-titulo"),
                        causa: TextosZona02c.t("privacidad.sin-peticiones-causa"),
                        esError: false
                    )
                } else {
                    ForEach(Array(datos.registros.prefix(8))) { entrada in
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            Text(entrada.host).font(Estilo.mono(11)).foregroundStyle(Estilo.texto)
                                .lineLimit(1).truncationMode(.middle)
                                .tooltipBrida(entrada.host)
                            Spacer(minLength: Estilo.espacioControl)
                            Text(TextosZona02c.t("privacidad.entrada-red", FormatoNumeros.bytes(entrada.bytes), FormatoNumeros.fecha(entrada.fecha)))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                .monospacedDigit().lineLimit(1)
                                .tooltipBrida(TextosZona02c.t("privacidad.entrada-red", FormatoNumeros.bytes(entrada.bytes), FormatoNumeros.fecha(entrada.fecha)))
                        }
                    }
                }
                Button(TextosZona02c.t("privacidad.vaciar-registro")) { confirmar = .registro }
                    .buttonStyle(.bridaSecundario)
                ReglaBrida()

                EtiquetaBrida(TextosZona02c.t("privacidad.que-contacta"))
                ForEach(PresentacionPrivacidad.backend) { contacto in
                    FilaClaveValor(contacto.nombre, contacto.proposito, anchoClave: 210)
                }
                ReglaBrida()

                EtiquetaBrida(TextosZona02c.t("privacidad.confirmacion-acciones"))
                FilaClaveValor(TextosZona02c.t("privacidad.clave-local"), almacen.estadoFirmaBrida.descripcion, anchoClave: 150)
                if modoFirma == .local {
                    Text(TextosZona02c.t("privacidad.clave-en-archivo"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(TextosZona02c.t("privacidad.permisos-sin-certificado"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let aviso = almacen.advertenciaAccionesFirmaBrida {
                    Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if almacen.estadoFirmaBrida.requiereIntervencion {
                    Text(TextosZona02c.t("privacidad.huellas-no-coinciden"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02c.t("privacidad.comprobar-clave")) { Task { await almacen.comprobarFirmaBrida() } }
                        .buttonStyle(.bridaSecundario)
                    Button(TextosZona02c.t("privacidad.rotar-clave")) { confirmarRotacion = true }
                        .buttonStyle(.bridaSecundario)
                        .disabled(!almacen.estadoFirmaBrida.puedeRotar)
                }
                if modoFirma == .instalado {
                    Text(TextosZona02c.t("privacidad.autorizar-explicacion"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TextosZona02c.t("privacidad.autorizar-pruebas")) { autorizarClavePruebas() }
                        .buttonStyle(.bridaSecundario)
                        .disabled(autorizandoClavePruebas)
                    if autorizandoClavePruebas {
                        Text(TextosZona02c.t("privacidad.esperando-autorizacion"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    }
                    if !mensajeAutorizacionClavePruebas.isEmpty {
                        Text(mensajeAutorizacionClavePruebas)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let operador = almacen.estadoOperadorFirmaBrida {
                    let estadoOperador = operador.registrada
                        ? TextosZona02c.t("privacidad.registrada")
                        : (operador.registradaAlgunaVez ? TextosZona02c.t("privacidad.revocada") : TextosZona02c.t("privacidad.sin-registrar"))
                    FilaClaveValor(TextosZona02c.t("privacidad.clave-operador"), estadoOperador, anchoClave: 150)
                    if let huella = operador.huellaClave {
                        FilaClaveValor(TextosZona02c.t("privacidad.huella-operador"), huella, anchoClave: 150)
                    }
                    if let fecha = operador.registradaEl {
                        FilaClaveValor(TextosZona02c.t("privacidad.registrada-el"), FormatoNumeros.fecha(texto: fecha), anchoClave: 150)
                    }
                    if let fecha = operador.revocadaEl {
                        FilaClaveValor(TextosZona02c.t("privacidad.revocada-el"), FormatoNumeros.fecha(texto: fecha), anchoClave: 150)
                    }
                    if operador.registrada {
                        Button(TextosZona02c.t("privacidad.revocar-firmado")) {
                            huellaOperadorARevocar = operador.huellaClave
                            confirmarRevocacionOperador = operador.huellaClave != nil
                        }
                        .buttonStyle(.bridaSecundario)
                        .disabled(!almacen.estadoFirmaBrida.puedeRotar || almacen.revocandoFirmaOperador)
                    }
                } else {
                    FilaClaveValor(TextosZona02c.t("privacidad.clave-operador"), TextosZona02c.t("privacidad.operador-sin-estado"), anchoClave: 150)
                }
                if almacen.revocandoFirmaOperador {
                    Text(TextosZona02c.t("privacidad.revocando"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                }
                if let mensaje = almacen.mensajeFirmaOperador {
                    Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ReglaBrida()

                EtiquetaBrida(TextosZona02c.t("privacidad.guardado-equipo"))
                FilaClaveValor(TextosZona02c.t("cache.miniaturas"), TextosZona02c.t("privacidad.miniaturas-valor", almacen.nombreAlmacenamiento.enFrase), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("privacidad.datos-app"), FormatoNumeros.bytes(datos.bytesPreferencias), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("privacidad.copia-local"), TextosZona02c.t("privacidad.copia-local-valor"), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("privacidad.favoritos"), TextosZona02c.t("privacidad.favoritos-valor", datos.rutaFavoritos), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("privacidad.registro-red"), TextosZona02c.t("privacidad.registro-red-valor"), anchoClave: 150)
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02c.t("privacidad.vaciar-cache")) { confirmar = .cache }
                        .buttonStyle(.bridaSecundario)
                    Button(TextosZona02c.t("privacidad.borrar-copia")) { confirmar = .instantanea }
                        .buttonStyle(.bridaSecundario)
                }
                if let accion = confirmar {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        Text(mensajeConfirmacion(accion))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(TextosZona02c.t("comun.cancelar")) { confirmar = nil }.buttonStyle(.bridaSecundario)
                        Button(TextosZona02c.t("comun.confirmar")) { ejecutar(accion); confirmar = nil }
                            .buttonStyle(.bridaSecundario)
                    }
                }
                if !nota.isEmpty {
                    Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .dialogoBrida(
            TextosZona02c.t("privacidad.rotar-clave"),
            isPresented: $confirmarRotacion,
            mensaje: TextosZona02c.t("privacidad.rotar-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("privacidad.firmar-rotar"), destructiva: true) {
                guard case let .activa(huella) = almacen.estadoFirmaBrida else { return }
                Task { await almacen.rotarFirmaBrida(confirmacion: .trasClicExplicito(
                    accion: "firma.rotar", huella: huella
                )) }
            }
        )
        .dialogoBrida(
            TextosZona02c.t("privacidad.revocar-titulo"),
            isPresented: $confirmarRevocacionOperador,
            mensaje: TextosZona02c.t("privacidad.revocar-mensaje", huellaOperadorARevocar ?? ""),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("privacidad.revocar-firmado"), destructiva: true) {
                guard let huella = huellaOperadorARevocar else { return }
                Task {
                    await almacen.revocarOperadorFirmaBrida(confirmacion: .trasClicExplicito(
                        accion: AccionFirmableBrida.operadorRevocar.rawValue,
                        huella: huella
                    ))
                }
            }
        )
    }

    private func mensajeConfirmacion(_ accion: Accion) -> String {
        switch accion {
        case .cache:
            return TextosZona02c.t("privacidad.confirmar-cache")
        case .instantanea:
            return TextosZona02c.t("privacidad.confirmar-instantanea")
        case .registro:
            return TextosZona02c.t("privacidad.confirmar-registro")
        }
    }

    private func autorizarClavePruebas() {
        guard modoFirma == .instalado, !autorizandoClavePruebas else { return }
        autorizandoClavePruebas = true
        mensajeAutorizacionClavePruebas = ""
        Task {
            defer { autorizandoClavePruebas = false }
            do {
                guard let clave = try await FirmaBrida.compartida.autorizarClaveLocal() else {
                    mensajeAutorizacionClavePruebas = TextosZona02c.t("privacidad.autorizar-sin-clave")
                    return
                }
                mensajeAutorizacionClavePruebas = TextosZona02c.t("privacidad.autorizar-concedido", clave.huella)
            } catch let error as ErrorFirmaBrida {
                if case let .errorSistema(mensaje) = error {
                    mensajeAutorizacionClavePruebas = TextosZona02c.t("privacidad.autorizar-denegado-motivo", mensaje)
                } else {
                    mensajeAutorizacionClavePruebas = TextosZona02c.t("privacidad.autorizar-denegado")
                }
            } catch {
                mensajeAutorizacionClavePruebas = TextosZona02c.t("privacidad.autorizar-macos-denegado")
            }
        }
    }

    private func ejecutar(_ accion: Accion?) {
        guard let accion else { return }
        Task {
            nota = await Self.ejecutarAccion(accion, almacen: almacen, cache: cache)
        }
    }

    @MainActor
    static func ejecutarAccion(
        _ accion: Accion,
        almacen: AlmacenApp,
        cache: AlmacenCacheAjustes
    ) async -> String {
        switch accion {
        case .registro:
            RegistroPrivacidad.compartido.limpiar()
            return TextosZona02c.t("privacidad.registro-vaciado")
        case .cache:
            await almacen.borrarInstantanea()
            guard cache.hayDisco else {
                return TextosZona02c.t("privacidad.cache-sin-almacenamiento", almacen.nombreAlmacenamiento.enFrase)
            }
            let liberados = await cache.vaciarMiniaturas()
            return TextosZona02c.t("privacidad.cache-vaciada", FormatoNumeros.bytes(Int64(liberados)))
        case .instantanea:
            await almacen.borrarInstantanea()
            return TextosZona02c.t("privacidad.copia-borrada")
        }
    }
}


/// Enganche en Ajustes: el centro se abre como hoja para que su contenido
/// dinámico no participe en la medida de la rejilla de paneles.
struct PrivacidadAjustesBoton: View {
    @State private var abierto = ArgumentosCaptura.valor("privacidad") == "abierto"

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("privacidad.panel-titulo"),
                   detalle: TextosZona02c.t("privacidad.panel-detalle")) {
            Button(TextosZona02c.t("privacidad.abrir-centro")) { abierto = true }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("privacidad.abrir-centro-accesible"))
                .anclaAjuste("privacidad.centro")
        }
        .id("privacidad.panel")
        .hojaBrida(isPresented: $abierto) { PrivacidadAjustesVista() }
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var privacidad: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "privacidad", titulo: TextosZona02c.t("privacidad.panel-titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "privacidad.centro", control: TextosZona02c.t("privacidad.abrir-centro"),
                    terminos: ["caché", "cache", "miniaturas", "instantánea", "instantanea",
                               "red", "hosts", "privacidad", "datos", "borrar"],
                    ancla: "privacidad.panel"),
            ])
    }
}
