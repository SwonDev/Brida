"""Los textos de cara a la persona de la cola de descargas salen en ES, EN y zh-Hans.

Tres capas de cobertura:
  * la tabla de `_TEXTOS` completa: presencia de los tres idiomas, placeholders idénticos entre idiomas,
    sin ES copiado en EN (salvo la plantilla de puro marcador fijada) y caracteres CJK en ZH. La mutación
    «quitar una traducción» debe romper esta capa.
  * puntos de generación end-to-end por idioma con cadenas literales doradas: cola, acciones, motivo de
    pausa, sobre `trabajo pausar` y ajustes de espejo de la app, resumen HF, veredictos de motor, licencia
    y las cadenas del trabajador (preparando/descargando/verificando/probando y detalles) con mocks.
  * barrido estructural AST: toda llamada `idioma.texto("…")` de descargas.py, los módulos app_api*.py y motores.py
    usa una clave que existe con los tres idiomas (cubre puntos de difícil alcance y typos que reventarían
    en runtime con KeyError).

In-process bajo el aislamiento de la suite (un GESTOR_PRUEBA por archivo), como test_idioma_backend.py.
"""

from __future__ import annotations

import ast
import io
import json
import os
import re
import unittest
from pathlib import Path
from string import Formatter
from unittest import mock

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

IDIOMAS = ("es", "en", "zh-Hans")
# Plantillas de puro marcador: es/en comparten plantilla a propósito (los valores que viajan están traducidos).
# motor_aviso_version es "{nombre} {version}: {motivo}": solo marcadores y puntuación; el motivo viaja traducido.
PLANTILLAS_COMPARTIDAS = {"resumen_que", "motor_aviso_version"}
# Caracteres CJK y de puntuación de ancho completo: un ZH de producto los lleva; un ES/EN copiado, no.
CJK = re.compile(r"[一-鿿　-〿＀-￯]")


def setUpModule():
    # Incidente: pruebas sin GESTOR_PRUEBA escriben filas falsas en el estado real de descargas. Este
    # módulo no arranca sin aislamiento: falla antes de tocar nada, sin omitirse en silencio.
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas; "
                           "el estado real de descargas no se toca desde las pruebas")


def _en_idioma(codigo: str):
    return mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}, clear=False)


def _placeholders(texto: str) -> list[str]:
    return sorted(campo for _, campo, _, _ in Formatter().parse(texto) if campo)


class TestTablaTraducciones(unittest.TestCase):
    """La tabla `_TEXTOS` entera: contrato de traducción de todas las claves, no solo las de estos
    módulos."""

    def test_toda_clave_tiene_tres_idiomas(self):
        from gestor_modelos import idioma
        for clave, textos in idioma._TEXTOS.items():
            for codigo in IDIOMAS:
                self.assertIn(codigo, textos, f"{clave} no tiene {codigo}")

    def test_ningun_texto_copiado_sin_traducir(self):
        from gestor_modelos import idioma
        for clave, textos in idioma._TEXTOS.items():
            if clave not in PLANTILLAS_COMPARTIDAS:
                self.assertNotEqual(textos["es"], textos["en"], f"{clave}: EN copia el ES sin traducir")
            self.assertRegex(textos["zh-Hans"], CJK, f"{clave}: ZH sin caracteres CJK (¿ES/EN copiado?)")

    def test_placeholders_iguales_entre_idiomas(self):
        from gestor_modelos import idioma
        for clave, textos in idioma._TEXTOS.items():
            base = _placeholders(textos["es"])
            for codigo in IDIOMAS:
                self.assertEqual(_placeholders(textos[codigo]), base,
                                 f"{clave}: placeholders distintos en {codigo} (revienta al formatear)")


class TestClavesUsadasEnCodigo(unittest.TestCase):
    """Barrido AST: toda `idioma.texto("…")` de los tres módulos cableados existe con los tres idiomas."""

    def test_toda_clave_llamada_existe_con_tres_idiomas(self):
        from gestor_modelos import idioma
        raiz = Path(__file__).resolve().parents[1]
        usados: dict[str, set[str]] = {}
        for nombre in ("descargas.py", *sorted(p.name for p in raiz.glob("app_api*.py")),
                       *sorted(p.name for p in raiz.glob("motores*.py"))):
            arbol = ast.parse((raiz / nombre).read_text(encoding="utf-8"))
            for nodo in ast.walk(arbol):
                if (isinstance(nodo, ast.Call) and isinstance(nodo.func, ast.Attribute)
                        and nodo.func.attr == "texto"
                        and isinstance(nodo.func.value, ast.Name)
                        and nodo.func.value.id in ("idioma", "_idioma")
                        and nodo.args and isinstance(nodo.args[0], ast.Constant)
                        and isinstance(nodo.args[0].value, str)):
                    usados.setdefault(nodo.args[0].value, set()).add(nombre)
        # El barrido debe ver las claves representativees de cada surface; si la forma de la llamada cambia,
        # esto falla en vez de pasar en vacío.
        for clave in ("cola_en_cola", "accion_cancelada", "estado_descargando", "detalle_visible_cache",
                      "motivo_no_esta_en_registro", "ajuste_espejo_confirmar", "resumen_que"):
            self.assertIn(clave, usados, f"el barrido AST no vio {clave}; ¿cambió la forma de la llamada?")
        for clave, archivos in sorted(usados.items()):
            self.assertIn(clave, idioma._TEXTOS, f"{clave} usada en {sorted(archivos)} sin entrada en _TEXTOS")
            for codigo in IDIOMAS:
                self.assertIn(codigo, idioma._TEXTOS[clave],
                              f"{clave} sin {codigo} (usada en {sorted(archivos)})")


class TestColaYAcciones(unittest.TestCase):
    """Mensajes y retornos de la cola y sus acciones, con cadenas doradas por idioma."""

    def setUp(self):
        from gestor_modelos import descargas
        self.d = descargas
        self._parches = [mock.patch.object(descargas, "lanzar_trabajador")]
        for parche in self._parches:
            parche.start()
            self.addCleanup(parche.stop)

    def _fila(self, entrada=None):
        return self.d.encolar(entrada or {"origen": "hf", "repo": "org/modelo-prueba"})

    def _leer(self, tid):
        return next(t for t in self.d.cola() if t["id"] == tid)

    def test_encolar_y_trabajador_detenido(self):
        esperados = {
            "en_cola": {"es": "en cola", "en": "queued", "zh-Hans": "排队中"},
            "detenido": {"es": "el trabajador se detuvo a mitad; vuelve a pedirla (lo ya descargado se reaprovecha)",
                         "en": "the worker stopped halfway; request it again (what is already downloaded is reused)",
                         "zh-Hans": "工作进程中途停止了；请重新发起（已下载的部分会被复用）"},
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                fila = self._fila()
                self.assertEqual(fila["mensaje"], esperados["en_cola"][codigo])
                self.d._actualizar(fila["id"], estado="probando")
                self.d.revisar()
                fila = self._leer(fila["id"])
                self.assertEqual(fila["estado"], "fallo")
                self.assertEqual(fila["mensaje"], esperados["detenido"][codigo])

    def test_cancelar(self):
        esperados = {
            "fila": {"es": "cancelada (lo descargado se reaprovecha si la repites)",
                     "en": "canceled (what is already downloaded is reused if you retry)",
                     "zh-Hans": "已取消（重试时会复用已下载的部分）"},
            "retorno": {"es": "Descarga cancelada", "en": "Download canceled", "zh-Hans": "下载已取消"},
            "sin_descarga": {"es": "No hay ninguna descarga en curso con ese identificador",
                             "en": "There is no download in progress with that identifier",
                             "zh-Hans": "没有使用该标识符的进行中的下载"},
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                fila = self._fila()
                self.assertEqual(self.d.cancelar(fila["id"]), esperados["retorno"][codigo])
                fila = self._leer(fila["id"])
                self.assertEqual(fila["estado"], "cancelado")
                self.assertEqual(fila["mensaje"], esperados["fila"][codigo])
                self.assertEqual(self.d.cancelar("inexistente"), esperados["sin_descarga"][codigo])

    def test_pausar_reanudar_y_motivos(self):
        esperados = {
            "pausada": {"es": "pausada; los tramos descargados se conservan",
                        "en": "paused; the downloaded segments are kept",
                        "zh-Hans": "已暂停；已下载的片段会保留"},
            "pausada_retorno": {"es": "Descarga pausada; lo descargado se conserva",
                                "en": "Download paused; what is downloaded is kept",
                                "zh-Hans": "下载已暂停；已下载的部分会保留"},
            "reanudada_cola": {"es": "reanudada; retomando los tramos guardados",
                               "en": "resumed; picking up the saved segments",
                               "zh-Hans": "已恢复；正在续传保存的片段"},
            "reanudada_retorno": {"es": "Descarga reanudada desde los tramos guardados",
                                  "en": "Download resumed from the saved segments",
                                  "zh-Hans": "下载已从保存的片段恢复"},
            "motivo_civitai": {"es": "Civitai no admite pausar una descarga en curso",
                               "en": "Civitai doesn’t support pausing a download in progress",
                               "zh-Hans": "Civitai 不支持暂停进行中的下载"},
            "motivo_estado": {"es": "solo se puede pausar una descarga que esté descargando",
                              "en": "only a download that is currently downloading can be paused",
                              "zh-Hans": "只有正在下载中的任务才能暂停"},
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                fila = self._fila()
                self.d._actualizar(fila["id"], estado="descargando")
                self.assertEqual(self.d.pausar(fila["id"]), esperados["pausada_retorno"][codigo])
                fila = self._leer(fila["id"])
                self.assertEqual(fila["estado"], "pausada")
                self.assertEqual(fila["mensaje"], esperados["pausada"][codigo])
                self.assertEqual(self.d.reanudar(fila["id"]), esperados["reanudada_retorno"][codigo])
                fila = self._leer(fila["id"])
                self.assertEqual(fila["estado"], "en cola")
                self.assertEqual(fila["mensaje"], esperados["reanudada_cola"][codigo])
                civitai = {"entrada": {"origen": "civitai"}, "estado": "descargando"}
                self.assertEqual(self.d.motivo_no_pausable(civitai), esperados["motivo_civitai"][codigo])
                preparando = {"entrada": {"origen": "hf"}, "estado": "preparando"}
                self.assertEqual(self.d.motivo_no_pausable(preparando), esperados["motivo_estado"][codigo])
                # El motivo viaja también en el contrato de la cola.
                with mock.patch.object(self.d, "cola", return_value=[civitai]):
                    contrato = self.d.cola_contrato()
                self.assertFalse(contrato[0]["pausable"])
                self.assertEqual(contrato[0]["motivo_no_pausable"], esperados["motivo_civitai"][codigo])

    def test_reintentar_deshacer_campo_estable_y_legado(self):
        marca = "reintentada por el Asistente; conserva el plan y los tramos verificados"
        esperados = {
            "marca": {"es": marca,
                      "en": "retried by the Assistant; the plan and the verified segments are kept",
                      "zh-Hans": "已由助手重试；计划和已验证的片段都会保留"},
            "reintentada": {"es": "Descarga reintentada; los tramos verificados se conservan",
                            "en": "Download retried; the verified segments are kept",
                            "zh-Hans": "下载已重试；已验证的片段会保留"},
            "deshito": {"es": "fallo; el reintento del Asistente se deshizo",
                        "en": "failed; the Assistant’s retry was undone",
                        "zh-Hans": "失败；助手的重试已撤销"},
            "deshito_retorno": {"es": "Reintento deshecho; la descarga vuelve a «fallo» y conserva sus tramos",
                                "en": "Retry undone; the download is back to 'failed' and keeps its segments",
                                "zh-Hans": "重试已撤销；下载回到“失败”状态，片段保留"},
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                fila = self._fila()
                self.d._actualizar(fila["id"], estado="fallo")
                self.assertEqual(self.d.reintentar(fila["id"]), esperados["reintentada"][codigo])
                fila = self._leer(fila["id"])
                # La marca se traduce al idioma de la orden; la señal estable es el campo `reintento`.
                self.assertEqual(fila["mensaje"], esperados["marca"][codigo])
                self.assertTrue(fila["reintento"])
                # El usuario pisa el mensaje: el campo estable manda sobre el prefijo.
                self.d._actualizar(fila["id"], mensaje="algo que cambió la persona")
                self.assertEqual(self.d.deshacer_reintento(fila["id"]), esperados["deshito_retorno"][codigo])
                fila = self._leer(fila["id"])
                self.assertEqual(fila["estado"], "fallo")
                self.assertEqual(fila["mensaje"], esperados["deshito"][codigo])
                self.assertFalse(fila["reintento"])
        # Fila legacy (sin campo, solo el prefijo ES): deshacer sigue funcionando en cualquier idioma.
        with _en_idioma("en"):
            fila = self._fila()
            self.d._actualizar(fila["id"], estado="en cola", mensaje=marca)
            self.assertNotIn("reintento", self._leer(fila["id"]))
            self.assertEqual(self.d.deshacer_reintento(fila["id"]), esperados["deshito_retorno"]["en"])
            # Una fila ajena (mensaje distinto, sin campo) no se toca.
            ajena = self._fila()
            self.d._actualizar(ajena["id"], estado="en cola", mensaje="la tomó el usuario")
            self.assertEqual(self.d.deshacer_reintento(ajena["id"]), "")

    def test_tomar_pausar_reanudar_apaga_el_reintento(self):
        """Tras reintentar, tomar, pausar y reanudar, deshacer ya no toca la fila (sigue «en cola»)."""
        reanudada_cola = {"es": "reanudada; retomando los tramos guardados",
                          "en": "resumed; picking up the saved segments",
                          "zh-Hans": "已恢复；正在续传保存的片段"}
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                fila = self._fila()
                self.d._actualizar(fila["id"], estado="fallo")
                self.assertTrue(self.d.reintentar(fila["id"]))
                self.d._actualizar(fila["id"], estado="descargando")   # el trabajador la toma
                self.assertTrue(self.d.pausar(fila["id"]))
                self.assertTrue(self.d.reanudar(fila["id"]))
                self.assertEqual(self.d.deshacer_reintento(fila["id"]), "")
                fila = self._leer(fila["id"])
                self.assertEqual(fila["estado"], "en cola")
                self.assertEqual(fila["mensaje"], reanudada_cola[codigo])
                self.assertFalse(fila.get("reintento"))

    def test_estados_terminales_apagan_la_senal_de_reintento(self):
        """La señal de reintento no sobrevive a un estado terminal (hecho, fallo, cancelado o pendiente)."""
        for estado in ("hecho", "fallo", "cancelado", "pendiente"):
            with self.subTest(estado=estado), _en_idioma("es"):
                fila = self._fila()
                self.d._actualizar(fila["id"], estado="fallo")
                self.assertTrue(self.d.reintentar(fila["id"]))
                self.assertTrue(self._leer(fila["id"])["reintento"])
                if estado == "cancelado":
                    self.assertTrue(self.d.cancelar(fila["id"]))
                else:
                    self.d._actualizar(fila["id"], estado=estado)
                fila = self._leer(fila["id"])
                self.assertEqual(fila["estado"], estado)
                self.assertFalse(fila["reintento"])
                self.assertEqual(self.d.deshacer_reintento(fila["id"]), "")


class TestSobreAppApi(unittest.TestCase):
    """Los sobres de error de la app llevan el motivo traducido, no el ES fijado."""

    def setUp(self):
        from gestor_modelos import app_api, descargas
        self.app, self.d = app_api, descargas
        parche = mock.patch.object(descargas, "lanzar_trabajador")
        parche.start()
        self.addCleanup(parche.stop)

    def _fila(self, estado):
        tid = self.d.encolar({"origen": "hf", "repo": "org/modelo-prueba"})["id"]
        self.d._actualizar(tid, estado=estado)
        return tid

    def test_trabajo_pausar_y_reanudar(self):
        esperados = {
            "motivo_estado": {"es": "solo se puede pausar una descarga que esté descargando",
                              "en": "only a download that is currently downloading can be paused",
                              "zh-Hans": "只有正在下载中的任务才能暂停"},
            "sin_estado": {"es": "no hay una descarga en ese estado",
                           "en": "there is no download in that state",
                           "zh-Hans": "没有处于该状态的下载"},
            "pausada": {"es": "Descarga pausada; lo descargado se conserva",
                        "en": "Download paused; what is downloaded is kept",
                        "zh-Hans": "下载已暂停；已下载的部分会保留"},
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                verificando = self._fila("verificando")
                sal = self.app.despachar(["trabajo", "pausar", verificando, "--json"])
                self.assertEqual(sal["estado"], "error")
                self.assertEqual(sal["error"]["codigo"], "estado")
                self.assertEqual(sal["error"]["mensaje"], esperados["motivo_estado"][codigo])
                en_cola = self._fila("en cola")
                sal = self.app.despachar(["trabajo", "reanudar", en_cola, "--json"])
                self.assertEqual(sal["estado"], "error")
                self.assertEqual(sal["error"]["codigo"], "estado")
                self.assertEqual(sal["error"]["mensaje"], esperados["sin_estado"][codigo])
                descargando = self._fila("descargando")
                sal = self.app.despachar(["trabajo", "pausar", descargando, "--json"])
                self.assertEqual(sal["estado"], "ok")
                self.assertEqual(sal["mensaje"], esperados["pausada"][codigo])

    def test_espejo_pide_confirmacion_traducida(self):
        esperado = {
            "es": "confirma en Ajustes/Descargas que confías en el espejo antes de enviarle la clave",
            "en": "confirm in Settings/Downloads that you trust the mirror before sending it the key",
            "zh-Hans": "请先在“设置/下载”中确认你信任该镜像，然后再向其发送密钥",
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                entrada = json.dumps({"espejo_confiable": True}).encode("utf-8")
                sal = self.app.despachar(["descargas-ajustes", "--json-stdin"], io.BytesIO(entrada))
                self.assertEqual(sal["estado"], "error")
                self.assertEqual(sal["error"]["codigo"], "confirmacion")
                self.assertEqual(sal["error"]["mensaje"], esperado[codigo])


class TestResumenYVeredictos(unittest.TestCase):
    """Resumen pre-descarga y veredictos de motor (los motivos incrustados viajan traducidos)."""

    def test_resumen_hf(self):
        from gestor_modelos.almacenamiento_config import nombre_visible
        nombre = nombre_visible("de")
        esperados = {
            "chat": {"es": "org/chat (mlx)", "en": "org/chat (mlx)", "zh-Hans": "org/chat（mlx）"},
            "vision": {"es": "org/chat (mlx, visión)", "en": "org/chat (mlx, vision)",
                       "zh-Hans": "org/chat（mlx，视觉）"},
            "despues_chat": {"es": "Se probará con los motores instalados y quedará dado de alta en el menú y en los programas.",
                             "en": "It will be tested with the installed engines and registered in the menu and the programs.",
                             "zh-Hans": "将用已安装的引擎进行测试，并登记到菜单和程序中。"},
            "despues_cache": {"es": f"Se guardará verificado en la caché de HF {nombre} y lo servirá su motor.",
                              "en": f"It will be saved verified in the HF cache {nombre} and its engine will serve it.",
                              "zh-Hans": f"将验证后保存到 HF 缓存 {nombre}，并由其引擎提供服务。"},
            "despues_comfyui": {"es": "Se guardará verificado y quedará visible en la carpeta de ComfyUI.",
                                "en": "It will be saved verified and remain visible in the ComfyUI folder.",
                                "zh-Hans": "将验证后保存，并显示在 ComfyUI 文件夹中。"},
        }
        from gestor_modelos import descargas
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                plan = {"repo": "org/chat", "clasificacion": {"tipo": "chat", "formato": "mlx", "vision": False}}
                que, _, despues = descargas.resumen_hf(plan)
                self.assertEqual(que, esperados["chat"][codigo])
                self.assertEqual(despues, esperados["despues_chat"][codigo])
                plan["clasificacion"]["vision"] = True
                que, _, _ = descargas.resumen_hf(plan)
                self.assertEqual(que, esperados["vision"][codigo])
                plan = {"repo": "org/voz", "clasificacion": {"tipo": "audio", "formato": "audio-mlx", "vision": False}}
                _, _, despues = descargas.resumen_hf(plan)
                self.assertEqual(despues, esperados["despues_cache"][codigo])
                plan = {"repo": "org/img", "clasificacion": {"tipo": "imagen", "formato": "safetensors", "vision": False}}
                _, _, despues = descargas.resumen_hf(plan)
                self.assertEqual(despues, esperados["despues_comfyui"][codigo])

    def test_veredictos_motor(self):
        from gestor_modelos import descargas, motores
        registro_vacio = {}
        registro_egemma = {"egemma": {"modelo": {"repo": "google/embeddinggemma-2",
                                                 "pesos": "embeddinggemma-2-q4.pkl"},
                                      "gestion": "servicio"}}
        esperados = {
            "voz_sin_motor": {
                "es": "org/voz: mlx-audio no está instalado y no se puede instalar desde el gestor "
                      "(no está en el registro de motores); instálalo por separado y vuelve a planificar",
                "en": "org/voz: mlx-audio isn’t installed and can’t be installed from the manager "
                      "(not in the engine registry); install it separately and plan again",
                "zh-Hans": "org/voz：mlx-audio 未安装，也无法从管理器安装（不在引擎注册表中）；请单独安装后重新规划"},
            "voz_veredicto": {"es": "mlx-audio no está instalado; el plan lo instala",
                              "en": "mlx-audio isn’t installed; the plan installs it",
                              "zh-Hans": "mlx-audio 未安装；计划会安装它"},
            "embeddings_spec": {
                "es": "BAAI/bge-small: egemma solo sirve EmbeddingGemma 2 (google/embeddinggemma-2; "
                      "pesos embeddinggemma-2-q4.pkl); este modelo para buscar por significado no es EmbeddingGemma 2",
                "en": "BAAI/bge-small: egemma only serves EmbeddingGemma 2 (google/embeddinggemma-2; "
                      "weights embeddinggemma-2-q4.pkl); this semantic search model isn’t EmbeddingGemma 2",
                "zh-Hans": "BAAI/bge-small：egemma 只服务 EmbeddingGemma 2（google/embeddinggemma-2；"
                           "权重 embeddinggemma-2-q4.pkl）；这个语义搜索模型不是 EmbeddingGemma 2"},
            "embeddings_instalacion": {
                "es": "google/embeddinggemma-2: egemma no está instalado y no se puede instalar desde el gestor "
                      "(es un servicio que ya existe fuera del gestor; el gestor usa y prueba este servicio, "
                      "nunca lo crea ni lo reinicia); actívalo por separado y vuelve a planificar",
                "en": "google/embeddinggemma-2: egemma isn’t installed and can’t be installed from the manager "
                      "(it is a service that already exists outside the manager; the manager uses and tests "
                      "this service, it never creates or restarts it); enable it separately and plan again",
                "zh-Hans": "google/embeddinggemma-2：egemma 未安装，也无法从管理器安装（这是一个已存在于管理器之外的服务；"
                           "管理器使用并测试该服务，从不创建或重启它）；请单独启用后重新规划"},
            "embeddings_veredicto": {"es": "egemma no está instalado",
                                     "en": "egemma isn’t installed",
                                     "zh-Hans": "egemma 未安装"},
        }
        clas = {"pipeline_tag": "text-to-speech"}
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo), \
                    parches_motores.parchear(motores, "registro", return_value=registro_vacio), \
                    parches_motores.parchear(motores, "instalado", return_value=False), \
                    parches_motores.parchear(motores, "instalable", return_value=False):
                with self.assertRaises(descargas.SinMotorModalidad) as ctx:
                    descargas._veredicto_voz(clas, {"repo": "org/voz"}, "voz")
                self.assertEqual(str(ctx.exception), esperados["voz_sin_motor"][codigo])
                with parches_motores.parchear(motores, "instalable", return_value=True):
                    veredicto = descargas._veredicto_voz(clas, {"repo": "org/voz"}, "voz")
                self.assertEqual(veredicto["motivo"], esperados["voz_veredicto"][codigo])
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo), \
                    parches_motores.parchear(motores, "registro", return_value=registro_egemma), \
                    parches_motores.parchear(motores, "instalado", return_value=False), \
                    parches_motores.parchear(motores, "instalable", return_value=False):
                with self.assertRaises(descargas.SinMotorModalidad) as ctx:
                    descargas._veredicto_embeddings({"tipo": "embeddings"}, {"repo": "BAAI/bge-small"},
                                                    {"repo": "BAAI/bge-small"}, "embeddings")
                self.assertEqual(str(ctx.exception), esperados["embeddings_spec"][codigo])
                with parches_motores.parchear(motores, "instalable", return_value=True):
                    veredicto = descargas._veredicto_embeddings(
                        {"tipo": "embeddings"}, {"repo": "google/embeddinggemma-2"},
                        {"repo": "google/embeddinggemma-2"}, "embeddings")
                self.assertEqual(veredicto["motivo"], esperados["embeddings_veredicto"][codigo])
            # Egemma del registro, no instalado ni instalable: el motivo de instalación completo.
            with self.subTest(idioma=codigo, cadena="embeddings_instalacion"), _en_idioma(codigo), \
                    parches_motores.parchear(motores, "registro", return_value=registro_egemma), \
                    parches_motores.parchear(motores, "instalado", return_value=False), \
                    parches_motores.parchear(motores, "instalable", return_value=False):
                with self.assertRaises(descargas.SinMotorModalidad) as ctx:
                    descargas._veredicto_embeddings(
                        {"tipo": "embeddings"}, {"repo": "google/embeddinggemma-2"},
                        {"repo": "google/embeddinggemma-2"}, "embeddings")
                self.assertEqual(str(ctx.exception), esperados["embeddings_instalacion"][codigo])


class TestLicenciaYAsistente(unittest.TestCase):
    """La licencia pendiente y el desacople del cancelar del Asistente (contrato = estado de la fila)."""

    def test_aceptacion_licencia_pendiente(self):
        from gestor_modelos import descargas
        esperado = {
            "es": "org/ace: requiere aceptar la «ACE Music» y su política de uso; sin aceptación no se descarga",
            "en": "org/ace: requires accepting “ACE Music” and its usage policy; without acceptance it isn’t downloaded",
            "zh-Hans": "org/ace：需要接受“ACE Music”及其使用政策；未经接受不会下载",
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                exc = descargas.AceptacionLicenciaPendiente("org/ace", {"nombre": "ACE Music"})
                self.assertEqual(str(exc), esperado[codigo])

    def test_cancelar_del_asistente_usa_el_estado_de_la_fila(self):
        from gestor_modelos import asistente_reparacion, descargas
        parche = mock.patch.object(descargas, "lanzar_trabajador")
        parche.start()
        self.addCleanup(parche.stop)
        with _en_idioma("en"):
            tid = descargas.encolar({"origen": "hf", "repo": "org/modelo-prueba"})["id"]
            sal = asistente_reparacion._accion_descargas_cancelar({"id": tid})
            self.assertTrue(sal["ok"])
            self.assertEqual(sal["detalle"], "Download canceled")
            # Un id inexistente: el código viejo devolvía ok aquí («No hay» no casa con el retorno EN).
            sal = asistente_reparacion._accion_descargas_cancelar({"id": "inexistente"})
            self.assertFalse(sal["ok"])
            # Una fila terminal tampoco se cancela.
            tid2 = descargas.encolar({"origen": "hf", "repo": "org/otro"})["id"]
            descargas._actualizar(tid2, estado="hecho")
            sal = asistente_reparacion._accion_descargas_cancelar({"id": tid2})
            self.assertFalse(sal["ok"])
            # Carrera: la fila termina justo antes de que `cancelar` la lea; no puede responder ok.
            original = descargas.cancelar
            tid3 = descargas.encolar({"origen": "hf", "repo": "org/tarde"})["id"]

            def termina_antes(t):
                descargas._actualizar(t, estado="hecho")
                return original(t)

            with mock.patch.object(descargas, "cancelar", side_effect=termina_antes):
                sal = asistente_reparacion._accion_descargas_cancelar({"id": tid3})
            self.assertFalse(sal["ok"])
            # Y si la fila desaparece de la cola antes de cancelar, tampoco.
            tid4 = descargas.encolar({"origen": "hf", "repo": "org/desaparece"})["id"]

            def desaparece_antes(t):
                with descargas.util.cerrojo(descargas.ESCRITURA):
                    descargas._guardar([x for x in descargas.cola() if x["id"] != t])
                return original(t)

            with mock.patch.object(descargas, "cancelar", side_effect=desaparece_antes):
                sal = asistente_reparacion._accion_descargas_cancelar({"id": tid4})
            self.assertFalse(sal["ok"])


REPO = "org/modelo-prueba"


def _alto(*_a, **_k):
    raise RuntimeError("alto de prueba")


def _plan_hf(clasificacion=None, **extra):
    plan = {"origen": "hf", "repo": REPO, "sha": "0" * 40, "bytes": 2048, "destino": "/no/importa",
            "plan": {"patrones": [], "archivos": ["model.safetensors"], "pickles": None},
            "clasificacion": {"tipo": "chat", "formato": "mlx", "vision": False},
            "archivos_info": [], "licencia": None, "gated": False}
    plan.update(extra)
    if clasificacion is not None:
        plan["clasificacion"] = clasificacion
    return plan


def _plan_civitai(**extra):
    plan = {"origen": "civitai", "repo": REPO, "sha": "0" * 40, "bytes": 2048,
            "destino": "/no/importa/modelo-prueba.safetensors", "version": 2,
            "nombre": "modelo-prueba.safetensors", "tipo": "LoRA", "base": "sd15",
            "archivo": {"downloadUrl": "https://civitai.example/descarga", "hashes": {"SHA256": "b" * 64}},
            "plan": {"patrones": [], "archivos": ["modelo-prueba.safetensors"], "pickles": None},
            "clasificacion": {"tipo": "imagen", "formato": "comfyui", "vision": False},
            "archivos_info": [], "licencia": None, "gated": False}
    plan.update(extra)
    return plan


class TestCadenasTrabajador(unittest.TestCase):
    """Las cadenas que el trabajador escribe en la fila, por idioma, con todos los seams externos mockeados."""

    def setUp(self):
        from gestor_modelos import descargas
        self.d = descargas

    def _fila(self, entrada):
        return self.d.encolar(entrada)["id"]

    def _leer(self, tid):
        return next(t for t in self.d.cola() if t["id"] == tid)

    def _cadena(self, entrada, plan, *, preparar=None, descargar=None, info=None, dar_alta=None,
                actualizar=None, ajuste_imagen=False, civitai_descargar=None):
        """Lanza `_procesar` con seams mockeados y devuelve la fila tras el resultado (éxito o fallo)."""
        from gestor_modelos import alta, civitai, credenciales, hf, imagen, indice_instalados
        tid = self._fila(entrada)
        con = [
            mock.patch.object(rutas, "exigir_nvme"),
            mock.patch.object(self.d, "_espacio"),
            mock.patch.object(self.d, "_verificar_catalogo", return_value=[]),
            mock.patch.object(self.d, "lanzar_trabajador"),
            mock.patch.object(self.d, "ficha_licencia_pesos", lambda repo: None),
            mock.patch.object(credenciales, "leer", return_value=None),
            mock.patch.object(hf, "bytes_descargados", return_value=0),
            mock.patch.object(self.d, "preparar", side_effect=preparar or (lambda e: plan)),
            mock.patch.object(self.d, "_preparar_actualizacion_hf", side_effect=preparar or (lambda e: plan)),
            mock.patch.object(hf, "descargar", side_effect=descargar or (lambda *a, **k: "/fake/snapshot")),
            mock.patch.object(hf, "info_modelo", side_effect=info or (lambda *a, **k: {"archivos": []})),
            mock.patch.object(hf, "verificar", return_value=[]),
            mock.patch.object(indice_instalados, "anotar_hf"),
            mock.patch.object(alta, "dar_de_alta", side_effect=dar_alta or _alto),
            mock.patch.object(alta, "actualizar", side_effect=actualizar or _alto),
            mock.patch.object(imagen, "dar_de_alta", side_effect=dar_alta or _alto),
            mock.patch.object(civitai, "descargar", side_effect=civitai_descargar or (lambda *a, **k: None)),
            mock.patch.object(rutas, "ajuste", side_effect=lambda clave: bool(ajuste_imagen)),
        ]
        for parche in con:
            parche.start()
        try:
            try:
                self.d._procesar(self._leer(tid))
            except RuntimeError:
                pass   # el seam final falló a propósito: la fila queda en el último estado escrito
        finally:
            for parche in reversed(con):
                parche.stop()
        return self._leer(tid)

    def test_estados_del_trabajador(self):
        esperados = {
            "leyendo": {"es": "leyendo los datos del modelo", "en": "reading the model’s data",
                        "zh-Hans": "正在读取模型数据"},
            "descargando": {"es": f"descargando {REPO}", "en": f"downloading {REPO}",
                            "zh-Hans": f"正在下载 {REPO}"},
            "verificando": {"es": "comprobando que los archivos llegaron completos",
                            "en": "checking that the files arrived intact",
                            "zh-Hans": "正在检查文件是否完整无误"},
            "probando_motores": {"es": "probando con los motores instalados",
                                 "en": "testing with the installed engines",
                                 "zh-Hans": "正在用已安装的引擎测试"},
            "probando_revision": {"es": "probando la revisión nueva con el motor elegido",
                                  "en": "testing the new revision with the chosen engine",
                                  "zh-Hans": "正在用所选引擎测试新修订版"},
            "probando_imagen": {"es": "buscando motor y probando con una imagen real",
                                "en": "finding an engine and testing with a real image",
                                "zh-Hans": "正在寻找引擎并用真实图像测试"},
        }
        cadenas = [
            ("leyendo", {"origen": "hf", "repo": REPO}, {"preparar": _alto}),
            ("descargando", {"origen": "hf", "repo": REPO}, {"descargar": _alto}),
            ("verificando", {"origen": "hf", "repo": REPO}, {"info": _alto}),
            ("probando_motores", {"origen": "hf", "repo": REPO}, {}),
            ("probando_revision", {"origen": "hf", "repo": REPO, "actualiza": {"id": "anterior"}}, {}),
            ("probando_imagen", {"origen": "hf", "repo": REPO}, {"ajuste_imagen": True}),
        ]
        for codigo in IDIOMAS:
            for nombre, entrada, opciones in cadenas:
                with self.subTest(idioma=codigo, cadena=nombre), _en_idioma(codigo):
                    plan = _plan_hf({"tipo": "imagen", "formato": "imagen-mlx", "vision": False}) \
                        if nombre == "probando_imagen" else _plan_hf()
                    fila = self._cadena(entrada, plan, **opciones)
                    self.assertEqual(fila["mensaje"], esperados[nombre][codigo])

    def test_detalles_de_finalizacion(self):
        nombre = __import__("gestor_modelos.almacenamiento_config", fromlist=["nombre_visible"]) \
            .nombre_visible("de")
        esperados = {
            "pesos_motor": {"es": f"pesos de mflux guardados y verificados en la caché de HF {nombre}",
                            "en": f"mflux weights saved and verified in the HF cache {nombre}",
                            "zh-Hans": f"mflux 权重已保存并通过验证，位于 HF 缓存 {nombre}"},
            "visible_cache": {"es": f"guardado y verificado; visible para mlx-audio en la caché de HF {nombre}",
                              "en": f"saved and verified; visible to mlx-audio in the HF cache {nombre}",
                              "zh-Hans": f"已保存并通过验证；mlx-audio 中可见，位于 HF 缓存 {nombre}"},
            "civitai_guardado": {"es": "guardado y verificado en /no/importa (estructura de carpetas de ComfyUI)",
                                 "en": "saved and verified at /no/importa (ComfyUI folder structure)",
                                 "zh-Hans": "已保存并通过验证，位于 /no/importa（ComfyUI 文件夹结构）"},
            "civitai_actualiza": {"es": "versión nueva guardada y verificada junto a la anterior "
                                        "(modelo-prueba.safetensors)",
                                  "en": "new version saved and verified alongside the previous one "
                                        "(modelo-prueba.safetensors)",
                                  "zh-Hans": "新版本已保存并通过验证，与旧版本并存（modelo-prueba.safetensors）"},
        }
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo, cadena="pesos_motor"), _en_idioma(codigo):
                plan = _plan_hf({"tipo": "imagen", "formato": "pesos-motor", "motor": "mflux", "vision": False},
                                archivos_info=[{"ruta": "model.safetensors", "tam": 2048}],
                                plan={"patrones": [], "archivos": ["model.safetensors"], "pickles": None,
                                      "verificar_local": {"model.safetensors": "a" * 64}})
                fila = self._cadena({"origen": "hf", "repo": REPO}, plan)
                self.assertEqual(fila["estado"], "hecho")
                self.assertEqual(fila["mensaje"], esperados["pesos_motor"][codigo])
            with self.subTest(idioma=codigo, cadena="visible_cache"), _en_idioma(codigo):
                plan = _plan_hf({"tipo": "audio", "formato": "audio-mlx", "vision": False})
                fila = self._cadena({"origen": "hf", "repo": REPO}, plan)
                self.assertEqual(fila["estado"], "hecho")
                self.assertEqual(fila["mensaje"], esperados["visible_cache"][codigo])
            with self.subTest(idioma=codigo, cadena="civitai_guardado"), _en_idioma(codigo):
                fila = self._cadena({"origen": "civitai", "repo": REPO}, _plan_civitai())
                self.assertEqual(fila["estado"], "hecho")
                self.assertEqual(fila["mensaje"], esperados["civitai_guardado"][codigo])
            with self.subTest(idioma=codigo, cadena="civitai_actualiza"), _en_idioma(codigo):
                fila = self._cadena({"origen": "civitai", "repo": REPO, "actualiza": {"id": "anterior"}},
                                    _plan_civitai())
                self.assertEqual(fila["estado"], "hecho")
                self.assertEqual(fila["mensaje"], esperados["civitai_actualiza"][codigo])

    def test_descargando_civitai(self):
        esperado = {"es": "descargando modelo-prueba.safetensors",
                    "en": "downloading modelo-prueba.safetensors",
                    "zh-Hans": "正在下载 modelo-prueba.safetensors"}
        for codigo in IDIOMAS:
            with self.subTest(idioma=codigo), _en_idioma(codigo):
                fila = self._cadena({"origen": "civitai", "repo": REPO}, _plan_civitai(),
                                    civitai_descargar=_alto)
                self.assertEqual(fila["mensaje"], esperado[codigo])


if __name__ == "__main__":
    unittest.main()