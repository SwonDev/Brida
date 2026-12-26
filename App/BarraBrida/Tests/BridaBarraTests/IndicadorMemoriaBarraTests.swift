import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Indicador de memoria de la barra", .estadoDePruebaPropio)
struct IndicadorMemoriaBarraTests {
    @Test("Una huella ausente usa la memoria fija del Mac y avisa")
    func huellaAusenteUsaLaMedidaCableada() {
        let instantanea = instantanea(modelos: [modelo("splash", ram: nil)], cableada: 68.4)

        #expect(instantanea.ramEnModelos == nil)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)

        #expect(indicador.origen == .sistema)
        #expect(indicador.lecturaGib == 68.4)
        #expect(indicador.textoIcono == "≈68 GB")
        #expect(indicador.aviso?.contains("medir") == true)
        #expect(indicador.descripcionAccesible.contains("todo el Mac"))
    }

    @Test("Una huella parcial no oculta memoria del modelo sin medir")
    func huellaParcialUsaElTotalCableado() {
        let instantanea = instantanea(
            modelos: [modelo("modelo-a", ram: 12), modelo("modelo-b", ram: nil)],
            cableada: 71.2
        )

        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)

        #expect(indicador.origen == .sistema)
        #expect(indicador.lecturaGib == 71.2)
        #expect(indicador.textoIcono == "≈71 GB")
        #expect(indicador.resumenPanel == "en todo el Mac, aproximado")
    }

    @Test("Los datos completos suman todos los modelos y procesos detectados")
    func datosCompletosMuestranLaSumaExacta() {
        let instantanea = instantanea(
            modelos: [modelo("modelo-a", ram: 5.2), modelo("modelo-b", ram: 3.4)],
            sueltos: [SueltoBarra(pid: 88, ramGib: 1.2, orden: "serve-native", puertos: [8820])],
            cableada: 68.4
        )

        #expect(abs((instantanea.ramEnModelos ?? 0) - 9.8) < 0.0001)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)

        #expect(indicador.origen == .modelos)
        #expect(abs((indicador.lecturaGib ?? 0) - 9.8) < 0.0001)
        #expect(indicador.textoIcono == "10 GB")
        #expect(indicador.aviso == nil)
    }

    @Test("Un estado obsoleto prefiere la lectura directa actual")
    func estadoObsoletoNoUsaLaHuellaAntigua() {
        let instantanea = instantanea(modelos: [modelo("modelo-a", ram: 16)], cableada: 68.4)

        let indicador = IndicadorMemoriaBarra.resolver(
            instantanea: instantanea,
            estadoObsoleto: true,
            lecturaDirectaGib: 72.6
        )

        #expect(indicador.origen == .sistema)
        #expect(indicador.lecturaGib == 72.6)
        #expect(indicador.textoIcono == "≈73 GB")
        #expect(indicador.aviso?.contains("desactualizado") == true)
    }

    @Test("Si falta la instantánea, la lectura directa sigue visible")
    func estadoAusenteUsaLaLecturaDirecta() {
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: nil, lecturaDirectaGib: 34.2)

        #expect(indicador.origen == .sistema)
        #expect(indicador.lecturaGib == 34.2)
        #expect(indicador.textoIcono == "≈34 GB")
        #expect(indicador.aviso?.isEmpty == false)
    }

    @Test("Una lectura directa imposible deja una marca en vez de un hueco")
    func lecturaImposibleMuestraInterrogacionAccesible() {
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: nil)

        #expect(indicador.origen == .sinLectura)
        #expect(indicador.textoIcono == "?")
        #expect(indicador.descripcionAccesible.contains("no está disponible"))
    }

    @Test("Una huella no finita no se presenta como una cifra exacta")
    func huellaNoFinitaUsaLaMedidaCableada() {
        let instantanea = instantanea(modelos: [modelo("modelo-invalido", ram: .infinity)], cableada: 68.4)

        #expect(instantanea.ramEnModelos == nil)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)

        #expect(indicador.origen == .sistema)
        #expect(indicador.textoIcono == "≈68 GB")
    }

    @Test("Una medida cableada no disponible también deja una marca")
    func sinMedidaCableadaNoMuestraCero() {
        let instantanea = instantanea(modelos: [modelo("modelo-a", ram: nil)], cableada: 0)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)

        #expect(indicador.origen == .sinLectura)
        #expect(indicador.textoIcono == "?")
    }

    @Test("Las huellas inferiores a un GB también se muestran")
    func huellaPequenaNoSeOculta() {
        let instantanea = instantanea(modelos: [modelo("modelo-pequeno", ram: 0.5)], cableada: 68.4)

        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)

        #expect(indicador.origen == .modelos)
        #expect(indicador.textoIcono == "512 MB")
    }

    @Test("La falta de modelos se anuncia sin atribuirles memoria del sistema")
    func sinModelosMuestraEstadoVacio() {
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea(modelos: [], cableada: 68.4))

        #expect(indicador.origen == .sinModelos)
        #expect(indicador.textoIcono == nil)
        #expect(indicador.lecturaGib == nil)
        #expect(indicador.resumenPanel == "Sin modelos cargados")
        #expect(indicador.descripcionAccesible.lowercased().contains("sin modelos cargados"))
    }

    @Test("La barra y el Inventario dicen los mismos encendidos y la misma memoria")
    func igualQueElInventario() {
        let medidas = [31.4, 20.1]
        let suelto = SueltoBarra(pid: 7, ramGib: 6.5, orden: "llama-server", puertos: [])
        var barra = instantanea(modelos: medidas.enumerated().map { modelo("m\($0.offset)", ram: $0.element) }
            + [modelo("parado", ram: nil, activo: false)], sueltos: [suelto], cableada: 70)
        barra.paraModelosGib = 104
        barra.servicios = [ServicioBarra(id: "buscador", nombre: "Buscador", ramGib: 1.4)]
        let inventario = ResumenEnMarcha(ModelosEnMarcha(capturado: nil, modelos: medidas.enumerated().map {
            ModeloEnMarcha(id: "m\($0.offset)", nombre: "m", motor: nil, memoriaGib: $0.element, contexto: nil, desde: nil,
                           trabajando: false, instancias: [], puerto: nil)
        } + [ModeloEnMarcha(id: "buscador", nombre: "Buscador", motor: nil, memoriaGib: 1.4, contexto: nil, desde: nil,
                            trabajando: false, instancias: [], puerto: nil, tipo: "embeddings")], ajenos: [ProgramaAjeno(nombre: "llama.cpp", memoriaGib: 6.5)]))
        #expect(inventario.encendidos.count == barra.modelosCargados.count)
        #expect(barra.ramEnModelos.map { abs($0 - inventario.memoriaGib) < 0.001 } == true)
        let cifras = { (texto: String?) in (texto ?? "").split { !$0.isNumber && $0 != "," && $0 != "." }.map(String.init) }
        #expect(cifras(IndicadorMemoriaBarra.resolver(instantanea: barra).textoIcono)
            == cifras(inventario.memoria(paraModelosGib: 104)))
    }

    private func modelo(_ id: String, ram: Double?, activo: Bool = true) -> ModeloBarra {
        ModeloBarra(
            id: id, nombre: id, identificadorCompleto: id, motor: "splash", motorElegido: nil,
            servidorPropio: true, activo: activo, trabajando: false, ramGib: ram,
            usuarios: [], contexto: nil, contextoMax: nil, vision: false, opcionesContexto: [],
            razonamiento: "auto", razonamientoForzar: false, nivelesRazonamiento: [], motores: [],
            tokS: nil
        )
    }

    private func instantanea(modelos: [ModeloBarra], sueltos: [SueltoBarra] = [], cableada: Double) -> InstantaneaBarra {
        InstantaneaBarra(
            capturado: Date(timeIntervalSince1970: 0), modelos: modelos, sueltos: sueltos,
            wiredGib: cableada, ramTotalGib: 128, descargas: [], avisos: [], historialAvisos: [],
            detectados: [], modelosImagen: [],
            cuentas: [], discoLibreGib: nil, discoTotalGib: nil,
            actualizandoMotores: false, vigilanteUltima: nil
        )
    }
}
