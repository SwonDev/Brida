"""Ancla externa contra el borrado del registro y el retroceso del ledger.

El atacante es un proceso del mismo usuario que borra o sustituye `firma-brida.json` y `firma-nonces.json` y llama al
backend. El ancla vive fuera de esos archivos: en producción, el elemento `ancla` del llavero que solo lee Brida
instalada, consultado mediante su modo auxiliar. Aquí la sustituye `AppEmulada`, que guarda la clave «del Secure
Enclave» y el ancla en memoria del proceso de pruebas, lejos de los archivos que manipula el atacante. Se inyecta en
el propio proceso (`firmas_registro._PROVEEDOR_ANCLA`), nunca por variable de entorno. Nada toca el registro real ni el llavero.

El auxiliar no firma ni avanza por encargo; toda mutación exige la prueba firmada que se consume. Los tests `test_auxiliar_*`
llaman a `AppEmulada` directamente, como haría un proceso ajeno con el binario instalado.
"""

from __future__ import annotations

import base64
import hashlib
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import firmas_almacen, firmas_nucleo, firmas_ranuras, firmas_registro, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas.test_firmas import Clave  # noqa: E402

HUELLA_PLAN = "sha256:" + "7" * 32


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_firmas_ancla", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env={**os.environ,
                 **entorno.entorno_aislado("gestor-ancla-"),
                 "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"},
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-4000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class ErrorAppEmulada(Exception):
    pass


class AppEmulada:
    """Port fiel de `ServicioAnclaBrida.responder` (FirmaBrida.swift), mismo JSON.

    `activa` es la clave que Brida tiene en el Secure Enclave; `ancla` es el elemento del llavero. Ninguno de los dos
    está en los archivos de estado del backend. Como el auxiliar real, no firma nada: verifica la prueba que recibe.
    """

    VERSION = 2
    DESFASE = 600
    VIDA = 2 * 86400
    HOLGURA = 30

    def __init__(self, activa: Clave, huella):
        self.activa = activa
        self._huella = huella
        self.huella_activa = huella(activa)
        self.ancla: dict | None = None
        self.llamadas: list[str] = []
        self.fallar = False
        self.fallar_en: set[str] = set()

    def activar(self, clave: Clave) -> None:
        """Lo que hace `activarClavePendiente`: la clave nueva pasa a activa y el ancla cambia solo de principal."""
        self.activa, self.huella_activa = clave, self._huella(clave)
        if self.ancla is not None:
            self.ancla["huella_principal"] = self.huella_activa

    def __call__(self, orden: str, datos: dict) -> dict:
        self.llamadas.append(orden)
        if self.fallar or orden in self.fallar_en:
            raise ErrorAppEmulada("Brida no respondió")
        try:
            return self._responder(orden, datos)
        except _Rechazo as r:
            return {"version": self.VERSION, "error": str(r)}

    def _respuesta(self) -> dict:
        if self.ancla is None:
            return {"version": self.VERSION, "estado": "sin_alta", "huella_activa": self.huella_activa}
        a = {k: v for k, v in self.ancla.items() if k not in ("nonce_registro", "pruebas_usadas") and v is not None}
        return {"version": self.VERSION, "estado": "alta", "huella_activa": self.huella_activa, **a}

    def _responder(self, orden: str, datos: dict) -> dict:
        ahora = firmas_nucleo._ahora().timestamp()
        if orden == "atestar":
            return self._respuesta()
        if orden == "alta":
            if self.ancla is not None:
                raise _Rechazo("alta_consumida")
            prueba = self._prueba(datos.get("prueba"), ahora, "alta")
            registro, texto = _entero(datos.get("generacion_registro")), datos.get("ledger_nuevo")
            nuevo = _ledger(texto)
            if registro is None or registro < 0 or nuevo is None:
                raise _Rechazo("entrada")
            if prueba["nonce"] not in nuevo:
                raise _Rechazo("ledger")
            previas = [v for k, v in nuevo.items() if k not in (prueba["nonce"], BARRERA)]
            self.ancla = {"huella_principal": self.huella_activa, "generacion_registro": registro,
                          "generacion_ledger": 0, "huella_ledger": _huella_texto(texto),
                          "fecha_maxima": max(prueba["fecha"], (max(previas) + self.DESFASE) if previas else 0,
                                              nuevo.get(BARRERA, 0)),
                          "ultimo_nonce": prueba["nonce"], "nonce_registro": None,
                          "pruebas_usadas": {k: v + self.DESFASE for k, v in nuevo.items() if k != BARRERA}}
            self._anotar(prueba, ahora)
            return self._respuesta()
        if orden in ("avanzar", "reiniciar", "avanzar_registro"):
            a = self.ancla
            if a is None:
                raise _Rechazo("sin_alta")
            if a["huella_principal"] != self.huella_activa:
                raise _Rechazo("principal_distinta")
            prueba = self._prueba(datos.get("prueba"), ahora, "consumo")
            if orden != "avanzar" and prueba.get("autorrevocacion_sin_aval"):
                raise _Rechazo("prueba")   # Solo `avanzar`
            if orden == "avanzar":
                g = _entero(datos.get("generacion_ledger"))
                ta, tn = datos.get("ledger_anterior"), datos.get("ledger_nuevo")
                anterior, nuevo = _ledger(ta), _ledger(tn)
                if g is None or anterior is None or nuevo is None:
                    raise _Rechazo("entrada")
                if g != a["generacion_ledger"] + 1:
                    raise _Rechazo("generacion")
                if _huella_texto(ta) != a["huella_ledger"]:
                    raise _Rechazo("conflicto")
                if BARRERA in anterior and prueba["fecha"] <= anterior[BARRERA]:
                    raise _Rechazo("barrera")
                if prueba["nonce"] in anterior or prueba["nonce"] in a["pruebas_usadas"]:
                    raise _Rechazo("nonce_usado")
                if not _deriva(nuevo, anterior, prueba["nonce"], ahora, self.VIDA):
                    raise _Rechazo("ledger")
                a.update(generacion_ledger=g, huella_ledger=_huella_texto(tn),
                         fecha_maxima=max(a["fecha_maxima"], prueba["fecha"]), ultimo_nonce=prueba["nonce"])
                self._anotar(prueba, ahora)
            elif orden == "reiniciar":
                g, tn = _entero(datos.get("generacion_ledger")), datos.get("ledger_nuevo")
                nuevo = _ledger(tn)
                if g is None or nuevo is None or set(nuevo) != {BARRERA}:
                    raise _Rechazo("entrada")
                if g != a["generacion_ledger"] + 1:
                    raise _Rechazo("generacion")
                if prueba["nonce"] in a["pruebas_usadas"]:
                    raise _Rechazo("nonce_usado")
                b = nuevo[BARRERA]
                if b < a["fecha_maxima"] or b < prueba["fecha"] or b < ahora - self.HOLGURA:
                    raise _Rechazo("barrera")
                a.update(generacion_ledger=g, huella_ledger=_huella_texto(tn), fecha_maxima=max(a["fecha_maxima"], b),
                         ultimo_nonce=None)
                self._anotar(prueba, ahora)
            else:
                g = _entero(datos.get("generacion_registro"))
                if g is None:
                    raise _Rechazo("entrada")
                if prueba["nonce"] != a.get("ultimo_nonce"):
                    raise _Rechazo("prueba_no_consumida")
                if prueba["nonce"] == a.get("nonce_registro"):
                    raise _Rechazo("prueba_reutilizada")
                if g != a["generacion_registro"] + 1:
                    raise _Rechazo("generacion")
                a.update(generacion_registro=g, nonce_registro=prueba["nonce"])
            return self._respuesta()
        raise _Rechazo("orden")

    def _anotar(self, prueba: dict, ahora: float) -> None:
        """`AnclaFirmaBrida.anotar`: la prueba queda usada; se podan las que ya no pasarían la ventana de fecha."""
        usadas = {k: v for k, v in self.ancla["pruebas_usadas"].items() if v >= ahora - self.DESFASE - self.HOLGURA}
        usadas[prueba["nonce"]] = prueba["fecha"]
        self.ancla["pruebas_usadas"] = usadas

    def _prueba(self, objeto, ahora: float, clase: str) -> dict:
        from gestor_modelos import firmas as f
        if not isinstance(objeto, dict) or not isinstance(objeto.get("mensaje"), str) \
                or not isinstance(objeto.get("firmante"), str):
            raise _Rechazo("prueba")
        try:
            mensaje = base64.b64decode(objeto["mensaje"], validate=True)
            texto = mensaje.decode("utf-8")
        except (ValueError, UnicodeDecodeError):
            raise _Rechazo("prueba") from None
        lineas = texto.split("\n")
        fecha = _fecha(lineas[-2]) if len(lineas) >= 4 else None
        if fecha is None or not f.RE_NONCE.fullmatch(lineas[-1]) or abs(fecha - ahora) > self.DESFASE:
            raise _Rechazo("prueba")
        der_activa = f._der_clave(self.activa.publica)
        real = lineas[0] == "brida-confirmacion:v2" and len(lineas) == 6 and lineas[1] == "real"
        es_alta = objeto["firmante"] == "brida" and real and lineas[2] == "firma.brida.alta"
        if clase == "alta":
            if not es_alta or lineas[3] != self.huella_activa:
                raise _Rechazo("prueba")
        elif es_alta:
            raise _Rechazo("prueba_de_alta")
        if objeto["firmante"] == "brida":
            if not ((real and lineas[2]) or (clase == "consumo" and lineas[0] == "brida-rotacion:v1"
                                              and len(lineas) == 4)):
                raise _Rechazo("prueba")
            clave = der_activa
        elif objeto["firmante"] == "operador":
            if clase != "consumo":
                raise _Rechazo("prueba")
            op = objeto.get("operador")
            if not (lineas[0] == "gestor-operador:v1"
                    or (lineas[0] == "gestor-operador-revocar:v1" and len(lineas) == 4)) or not isinstance(op, dict):
                raise _Rechazo("prueba")
            der = f._der_clave(op.get("clave_publica"))
            aval = op.get("aval")
            if not der or der == der_activa:
                raise _Rechazo("prueba")
            h_op = f._huella_clave(der)
            if not isinstance(aval, dict):
                # Sin aval, solo la autorrevocación de la propia clave.
                if not (lineas[0] == "gestor-operador-revocar:v1" and len(lineas) == 4 and lineas[1] == h_op):
                    raise _Rechazo("prueba")
                if not f._verificar_firma(der, mensaje, objeto.get("valor")):
                    raise _Rechazo("firma")
                return {"nonce": lineas[-1], "fecha": fecha, "autorrevocacion_sin_aval": True}
            if not isinstance(aval.get("fecha"), str) or not isinstance(aval.get("nonce"), str):
                raise _Rechazo("prueba")
            if aval.get("dominio") not in (None, "real"):
                raise _Rechazo("prueba")
            firmado = (f"brida-confirmacion:v2\nreal\noperador.registrar\n{h_op}\n{aval['fecha']}\n{aval['nonce']}"
                       if aval.get("dominio") == "real" else
                       f"brida-confirmacion:v1\noperador.registrar\n{h_op}\n{aval['fecha']}\n{aval['nonce']}")
            if not f._verificar_firma(der_activa, firmado.encode(), aval.get("valor")):
                raise _Rechazo("aval")
            clave = der
        else:
            raise _Rechazo("prueba")
        if not f._verificar_firma(clave, mensaje, objeto.get("valor")):
            raise _Rechazo("firma")
        return {"nonce": lineas[-1], "fecha": fecha}


class _Rechazo(Exception):
    pass


BARRERA = "#barrera"


def _huella_texto(texto: str) -> str:
    return "sha256:" + hashlib.sha256(texto.encode("utf-8")).hexdigest()


def _entero(valor):
    return valor if type(valor) is int else None


def _ledger(texto):
    import json
    import math
    from gestor_modelos import firmas as f
    if not isinstance(texto, str):
        return None
    try:
        objeto = json.loads(texto)
    except ValueError:
        return None
    if not isinstance(objeto, dict):
        return None
    for k, v in objeto.items():
        if not (k == BARRERA or f.RE_NONCE.fullmatch(k)) or type(v) not in (int, float) or not math.isfinite(v) or v < 0:
            return None
    return {k: float(v) for k, v in objeto.items()}


def _fecha(texto: str):
    import datetime
    try:
        if len(texto) != 20:
            return None
        return datetime.datetime.strptime(texto, "%Y-%m-%dT%H:%M:%SZ").replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except ValueError:
        return None


def _deriva(nuevo: dict, anterior: dict, nonce: str, ahora: float, vida: float) -> bool:
    if nonce not in nuevo:
        return False
    if any(anterior.get(k) != v for k, v in nuevo.items() if k != nonce):
        return False
    for k, v in anterior.items():
        if k not in nuevo and (k == BARRERA or v >= ahora - vida):
            return False
    marcas = {k: v for k, v in anterior.items() if k != BARRERA}
    if marcas:
        maxima = max(marcas.values())
        if not any(v == maxima and k in nuevo for k, v in marcas.items()):
            return False
    return True


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAncla(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import firmas

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.f = firmas
        # estas pruebas ejecutan firmas con PRUEBA y sin ranura (config real). La raíz de ranuras
        # se resuelve al usarla y fallaría cerrado con `GESTOR_PRUEBA_RAIZ` activo; se conserva el uso sustituyendo
        # `RAIZ_RANURAS` por una raíz bajo el sandbox que no cuelga de ningún dato (nada en /Volumes).
        anterior = firmas_ranuras.RAIZ_RANURAS
        firmas_ranuras.RAIZ_RANURAS = os.path.join(os.environ["GESTOR_PRUEBA"], "ranuras-sin-datos",
                                                   "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        self.addCleanup(setattr, firmas_ranuras, "RAIZ_RANURAS", anterior)
        for nombre in (firmas.ESTADO, firmas.NONCES, firmas.ESTADO_OPERADOR):
            try:
                os.unlink(rutas.estado_firmas(nombre))
            except FileNotFoundError:
                pass
        self.dir = tempfile.mkdtemp(prefix="ancla-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.brida, self.ajena = Clave(self.dir), Clave(self.dir)
        self.app = AppEmulada(self.brida, self.huella)
        anterior = getattr(firmas_registro, "_PROVEEDOR_ANCLA", None)
        firmas_registro._PROVEEDOR_ANCLA = self.app
        self.addCleanup(setattr, firmas_registro, "_PROVEEDOR_ANCLA", anterior)
        self.addCleanup(setattr, firmas_registro, "_ULTIMA_PRUEBA", None)
        firmas_registro._ULTIMA_PRUEBA = None
        r = self.registrar(self.brida)
        self.assertIsNone(r["error"], r)

    # ── Ayudantes ──────────────────────────────────────────────────────────────────────────────────────────────────
    def huella(self, clave) -> str:
        return self.f._huella_clave(self.f._der_clave(clave.publica))

    def fecha(self) -> str:
        return firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")

    def firma(self, clave, accion="plan.ejecutar", huella=HUELLA_PLAN) -> dict:
        """Lo que firma Brida en producción: v2 con dominio «real» (`FirmaBrida.dominioProduccion()`)."""
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        valor = clave.firmar(self.f.mensaje_dominio("real", accion, huella, fecha, nonce))
        return {"algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce, "valor": valor, "dominio": "real"}

    def firma_v1(self, clave, accion="plan.ejecutar", huella=HUELLA_PLAN) -> dict:
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        valor = clave.firmar(self.f.mensaje((accion, huella), fecha, nonce))
        return {"algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce, "valor": valor}

    def alta(self, clave, huella=None) -> dict:
        """La prueba del alta (`FirmaBrida.firmarAlta`): v2 «real» de `firma.brida.alta` sobre la huella de la clave."""
        return self.firma(clave, self.f.ACCION_ALTA, huella or self.huella(clave))

    def registrar(self, clave, alta=True) -> dict:
        datos = {"version_contrato": 1, "clave_publica": clave.publica}
        if alta is True:
            datos["alta"] = self.alta(clave)
        elif alta:
            datos["alta"] = alta
        return self.f.registrar(datos)

    def verificar(self, firma, accion="plan.ejecutar", huella=HUELLA_PLAN):
        return self.f.verificar({"confirmado": True, "huella": huella, "firma": firma}, accion=accion, huella=huella)

    def prueba(self, firma, accion="plan.ejecutar", huella=HUELLA_PLAN) -> dict:
        """La prueba de una firma de Brida tal como la arma el backend; un atacante que la tenga puede armarla igual."""
        return self.f._prueba(firma, self.f.mensaje_dominio("real", accion, huella, firma["fecha"], firma["nonce"]),
                              "brida")

    def leer(self, nombre) -> bytes:
        return Path(rutas.estado_firmas(nombre)).read_bytes()

    def escribir(self, nombre, datos: bytes) -> None:
        """Lo que hace el atacante: sustituir el archivo con contenido bien formado."""
        ruta = rutas.estado_firmas(nombre)
        try:
            os.unlink(ruta)
        except FileNotFoundError:
            pass
        Path(ruta).write_bytes(datos)
        os.chmod(ruta, 0o600)

    escribir_nuevo = escribir

    def ledger_canonico(self) -> str:
        return self.f._canon_ledger(self.f._leer_nonces())

    def test_borrar_el_registro_no_permite_dar_de_alta_una_clave_ajena(self):
        os.unlink(rutas.estado_firmas(self.f.ESTADO))
        r = self.registrar(self.ajena)
        self.assertIsNotNone(r["error"], "tras borrar el registro, una clave ajena se instaló como principal")
        self.assertIsNotNone(self.verificar(self.firma(self.ajena)), "la clave ajena firmó una acción real")

    def test_borrar_registro_y_ledger_tampoco(self):
        for nombre in (self.f.ESTADO, self.f.NONCES):
            os.unlink(rutas.estado_firmas(nombre))
        r = self.registrar(self.ajena)
        self.assertIsNotNone(r["error"], "sin registro ni ledger, una clave ajena se instaló como principal")

    def test_alta_inicial_sin_ancla_disponible_falla_cerrado(self):
        os.unlink(rutas.estado_firmas(self.f.ESTADO))
        os.unlink(rutas.estado_firmas(self.f.NONCES))
        self.app.ancla = None
        self.app.fallar = True
        r = self.registrar(self.brida)
        self.assertIsNotNone(r["error"], "sin respuesta de Brida, el alta inicial se aceptó (TOFU)")

    def test_primera_alta_solo_para_la_clave_de_la_app(self):
        os.unlink(rutas.estado_firmas(self.f.ESTADO))
        self.app.ancla = None   # instalación nueva: el ancla aún no existe
        r = self.registrar(self.ajena)
        self.assertIsNotNone(r["error"], "la primera alta aceptó una clave que no es la de Brida")
        self.assertIsNone(self.app.ancla, "una alta rechazada no debe consumir el ancla")
        r = self.registrar(self.brida)
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla["huella_principal"], self.huella(self.brida))
        self.assertEqual(self.app.ancla["generacion_registro"], self.f._registro()["generacion"])
        self.assertIsNone(self.verificar(self.firma(self.brida)))

    def test_sustituir_la_principal_en_el_json_no_firma(self):
        """El riesgo residual: editar la clave principal del registro v3 sin sello (con la generación anclada)."""
        registro = self.f._registro()
        entrada = self.f._entrada_clave("Brida instalada", self.ajena.publica, self.huella(self.ajena),
                                        "2026-12-08 00:00:00", ambito={"tipo": "real"},
                                        acciones=list(self.f.ACCIONES))
        self.f._guardar_registro(self.f._crear_registro([entrada], self.huella(self.ajena), alguna_vez=True,
                                                        generacion=registro["generacion"]))
        self.assertIsNotNone(self.verificar(self.firma(self.ajena)),
                             "una principal escrita a mano en el JSON firmó una acción real")

    # ── Alta con prueba ──────────────────────────────────────────────────────────────────────────────
    def test_alta_sin_prueba_o_con_prueba_mala_se_rechaza(self):
        for nombre in (self.f.ESTADO, self.f.NONCES):
            os.unlink(rutas.estado_firmas(nombre))
        self.app.ancla = None
        malas = {
            "sin prueba": None,
            "firmada por otra clave": self.alta(self.ajena, self.huella(self.brida)),
            "sobre otra huella": self.alta(self.brida, self.huella(self.ajena)),
            "otra acción": self.firma(self.brida, "plan.ejecutar", self.huella(self.brida)),
            "v1 sin dominio": self.firma_v1(self.brida, self.f.ACCION_ALTA, self.huella(self.brida)),
        }
        for motivo, prueba in malas.items():
            with self.subTest(motivo):
                r = self.registrar(self.brida, alta=prueba if prueba else False)
                self.assertIsNotNone(r["error"], f"el alta inicial se aceptó {motivo}")
                self.assertIsNone(self.app.ancla, f"el ancla se dio de alta {motivo}")
                self.assertFalse(os.path.exists(rutas.estado_firmas(self.f.ESTADO)))
        self.assertIsNone(self.registrar(self.brida)["error"])

    def test_alta_si_el_ancla_falla_el_ledger_no_se_publica(self):
        """MEDIO: el ancla avanza antes de publicar el ledger; si falla, no se publica nada."""
        for nombre in (self.f.ESTADO, self.f.NONCES):
            os.unlink(rutas.estado_firmas(nombre))
        self.app.ancla = None
        self.app.fallar_en = {"alta"}
        r = self.registrar(self.brida)
        self.assertIsNotNone(r["error"])
        self.assertFalse(os.path.exists(rutas.estado_firmas(self.f.NONCES)),
                         "el ledger se publicó aunque el ancla no aceptó el alta")
        self.assertFalse(os.path.exists(rutas.estado_firmas(self.f.ESTADO)))

    def test_alta_con_ledger_previo_si_el_ancla_falla_el_ledger_no_cambia(self):
        os.unlink(rutas.estado_firmas(self.f.ESTADO))
        antes = self.leer(self.f.NONCES)
        self.app.ancla = None
        self.app.fallar_en = {"alta"}
        self.assertIsNotNone(self.registrar(self.brida)["error"])
        self.assertEqual(self.leer(self.f.NONCES), antes, "el ledger cambió aunque el ancla no aceptó el alta")

    # ── Auxiliar invocado por un proceso ajeno ───────────────────────────────────────────────────────
    def test_auxiliar_avanzar_sin_prueba_con_prueba_reutilizada_o_generacion_saltada(self):
        """El ataque: consumir S, restaurar el ledger y avanzar el ancla a mano hasta la copia."""
        self.assertIsNone(self.verificar(self.firma(self.brida)))
        copia = self.leer(self.f.NONCES)
        s = self.firma(self.brida)
        self.assertIsNone(self.verificar(s))
        actual, restaurado = self.ledger_canonico(), self.f._canon_ledger(__import__("json").loads(copia))
        g = self.app.ancla["generacion_ledger"]
        antes = dict(self.app.ancla)
        intentos = {
            "sin prueba": ({"generacion_ledger": g + 1, "ledger_anterior": actual, "ledger_nuevo": restaurado},
                           "prueba"),
            "con S reutilizada": ({"prueba": self.prueba(s), "generacion_ledger": g + 1, "ledger_anterior": actual,
                                   "ledger_nuevo": restaurado}, "nonce_usado"),
            "con S y el ledger restaurado como anterior": ({"prueba": self.prueba(s), "generacion_ledger": g + 1,
                                                            "ledger_anterior": restaurado,
                                                            "ledger_nuevo": restaurado}, "conflicto"),
        }
        for motivo, (datos, codigo) in intentos.items():
            with self.subTest(motivo):
                self.assertEqual(self.app("avanzar", datos).get("error"), codigo, motivo)
                self.assertEqual(self.app.ancla, antes, f"el ancla cambió {motivo}")
        nueva = self.firma(self.brida)   # una firma válida nueva que el atacante tuviera
        anterior = __import__("json").loads(actual)
        derivado = self.f._canon_ledger({**anterior, nueva["nonce"]: firmas_nucleo._ahora().timestamp()})
        for motivo, datos, codigo in (
                ("generación saltada", {"prueba": self.prueba(nueva), "generacion_ledger": g + 2,
                                        "ledger_anterior": actual, "ledger_nuevo": derivado}, "generacion"),
                ("ledger nuevo que no deriva del anclado", {"prueba": self.prueba(nueva), "generacion_ledger": g + 1,
                                                            "ledger_anterior": actual, "ledger_nuevo": restaurado},
                 "ledger")):
            with self.subTest(motivo):
                self.assertEqual(self.app("avanzar", datos).get("error"), codigo, motivo)
                self.assertEqual(self.app.ancla, antes, f"el ancla cambió con {motivo}")
        self.escribir(self.f.NONCES, copia)
        self.assertIsNotNone(self.verificar(s), "S volvió a valer tras restaurar el ledger")

    def barrera_valida(self) -> str:
        return self.f._canon_ledger({BARRERA: max(self.app.ancla["fecha_maxima"], firmas_nucleo._ahora().timestamp()) + 1})

    def test_auxiliar_reiniciar_con_prueba_consumida_se_rechaza(self):
        """MEDIO: `reiniciar` no admite una prueba ya consumida ni la misma dos veces."""
        import json
        s = self.firma(self.brida)
        copia_sin_s = self.leer(self.f.NONCES)
        self.assertIsNone(self.verificar(s))
        g = self.app.ancla["generacion_ledger"]
        restaurado = self.f._canon_ledger(json.loads(copia_sin_s))
        baja = self.f._canon_ledger({BARRERA: self.app.ancla["fecha_maxima"] - 60})
        t = self.firma(self.brida)   # una firma nueva, aún no consumida
        self.assertEqual(self.app("reiniciar", {"prueba": self.prueba(t), "generacion_ledger": g + 1,
                                                "ledger_nuevo": restaurado}).get("error"), "entrada")
        self.assertEqual(self.app("reiniciar", {"prueba": self.prueba(t), "generacion_ledger": g + 1,
                                                "ledger_nuevo": baja}).get("error"), "barrera")
        self.assertEqual(self.app("reiniciar", {"generacion_ledger": g + 1,
                                                "ledger_nuevo": baja}).get("error"), "prueba")
        antes = dict(self.app.ancla)
        self.assertEqual(self.app("reiniciar", {"prueba": self.prueba(s), "generacion_ledger": g + 1,
                                                "ledger_nuevo": self.barrera_valida()}).get("error"), "nonce_usado")
        self.assertEqual(self.app.ancla, antes, "una prueba consumida reinició el ledger")
        reinicio = self.barrera_valida()
        self.assertIsNone(self.app("reiniciar", {"prueba": self.prueba(t), "generacion_ledger": g + 1,
                                                 "ledger_nuevo": reinicio}).get("error"))
        antes = dict(self.app.ancla)
        self.assertEqual(self.app("reiniciar", {"prueba": self.prueba(t), "generacion_ledger": g + 2,
                                                "ledger_nuevo": self.barrera_valida()}).get("error"), "nonce_usado")
        self.assertEqual(self.app.ancla, antes, "la misma prueba reinició dos veces")
        self.escribir(self.f.NONCES, reinicio.encode())
        self.assertIsNotNone(self.verificar(s), "tras el reinicio, S volvió a valer")
        self.assertIsNotNone(self.verificar(t), "tras el reinicio, la prueba que lo pidió volvió a valer")

    def test_auxiliar_ninguna_orden_mutante_acepta_una_prueba_ya_usada(self):
        """Alta, avanzar, reiniciar y avanzar_registro, cada una con una prueba ya usada → rechazo, ancla intacta."""
        primera = self.firma(self.brida)
        self.assertIsNone(self.verificar(primera))
        s = self.firma(self.brida)
        self.assertIsNone(self.verificar(s))
        a = self.app.ancla
        actual = self.ledger_canonico()
        g_reg = a["generacion_registro"]
        self.assertIsNone(self.app("avanzar_registro", {"prueba": self.prueba(s),
                                                        "generacion_registro": g_reg + 1}).get("error"))
        antes = dict(self.app.ancla)
        intentos = (
            ("alta", {"prueba": self.prueba(self.alta(self.brida), self.f.ACCION_ALTA, self.huella(self.brida)),
                      "generacion_registro": 0, "ledger_nuevo": actual}, "alta_consumida"),
            ("avanzar", {"prueba": self.prueba(s), "generacion_ledger": a["generacion_ledger"] + 1,
                         "ledger_anterior": actual, "ledger_nuevo": actual}, "nonce_usado"),
            ("reiniciar", {"prueba": self.prueba(primera), "generacion_ledger": a["generacion_ledger"] + 1,
                           "ledger_nuevo": self.barrera_valida()}, "nonce_usado"),
            ("avanzar_registro", {"prueba": self.prueba(s), "generacion_registro": g_reg + 2}, "prueba_reutilizada"),
            ("avanzar_registro", {"prueba": self.prueba(primera), "generacion_registro": g_reg + 2},
             "prueba_no_consumida"),
        )
        for orden, datos, codigo in intentos:
            with self.subTest(orden=orden, codigo=codigo):
                self.assertEqual(self.app(orden, datos).get("error"), codigo)
                self.assertEqual(self.app.ancla, antes, f"«{orden}» cambió el ancla con una prueba usada")

    def test_auxiliar_alta_con_prueba_de_otra_orden_se_rechaza(self):
        """BLOQUEANTE: el alta solo admite `firma.brida.alta` de la clave activa sobre su huella."""
        self.app.ancla = None
        huella = self.huella(self.brida)
        for motivo, firma, accion, huella_firmada in (
                ("benchmark.ejecutar", self.firma(self.brida, "benchmark.ejecutar", HUELLA_PLAN),
                 "benchmark.ejecutar", HUELLA_PLAN),
                ("otra acción sobre la huella de la clave", self.firma(self.brida, "plan.ejecutar", huella),
                 "plan.ejecutar", huella)):
            with self.subTest(motivo):
                ledger = self.f._canon_ledger({firma["nonce"]: firmas_nucleo._ahora().timestamp()})
                r = self.app("alta", {"prueba": self.prueba(firma, accion, huella_firmada), "generacion_registro": 0,
                                      "ledger_nuevo": ledger})
                self.assertEqual(r.get("error"), "prueba", motivo)
                self.assertIsNone(self.app.ancla, f"el alta se consumió con {motivo}")

    def test_auxiliar_alta_solo_sin_ancla_y_con_prueba_de_brida(self):
        g = self.app.ancla["generacion_registro"]
        self.assertEqual(self.app("alta", {"prueba": self.prueba(self.alta(self.brida), self.f.ACCION_ALTA,
                                                                  self.huella(self.brida)),
                                           "generacion_registro": g, "ledger_nuevo": "{}"}).get("error"),
                         "alta_consumida")
        self.app.ancla = None
        for motivo, datos, codigo in (
                ("sin prueba", {"generacion_registro": 0, "ledger_nuevo": "{}"}, "prueba"),
                ("prueba v1", {"prueba": self.f._prueba(
                    p := self.firma_v1(self.brida), self.f.mensaje(("plan.ejecutar", HUELLA_PLAN), p["fecha"],
                                                                    p["nonce"]), "brida"),
                    "generacion_registro": 0, "ledger_nuevo": "{}"}, "prueba"),
                ("prueba de otra clave", {"prueba": self.prueba(self.alta(self.ajena, self.huella(self.brida)),
                                                                self.f.ACCION_ALTA, self.huella(self.brida)),
                                          "generacion_registro": 0, "ledger_nuevo": "{}"}, "firma")):
            with self.subTest(motivo):
                self.assertEqual(self.app("alta", datos).get("error"), codigo, motivo)
                self.assertIsNone(self.app.ancla, f"el alta se consumió {motivo}")

    def test_auxiliar_la_prueba_de_alta_no_avanza_nada(self):
        """La app firma el alta sin confirmación humana: esa prueba no sirve para avanzar ledger ni registro."""
        alta = self.alta(self.brida)
        prueba = self.prueba(alta, self.f.ACCION_ALTA, self.huella(self.brida))
        g = self.app.ancla["generacion_ledger"]
        actual = self.ledger_canonico()
        nuevo = self.f._canon_ledger({**self.f._leer_nonces(), alta["nonce"]: firmas_nucleo._ahora().timestamp()})
        self.assertEqual(self.app("avanzar", {"prueba": prueba, "generacion_ledger": g + 1, "ledger_anterior": actual,
                                              "ledger_nuevo": nuevo}).get("error"), "prueba_de_alta")
        self.assertEqual(self.app("avanzar_registro", {"prueba": prueba, "generacion_registro":
                                                       self.app.ancla["generacion_registro"] + 1}).get("error"),
                         "prueba_de_alta")

    def test_auxiliar_avanzar_registro_solo_una_vez_con_la_ultima_firma(self):
        primera = self.firma(self.brida)
        self.assertIsNone(self.verificar(primera))
        s = self.firma(self.brida)
        self.assertIsNone(self.verificar(s))
        g = self.app.ancla["generacion_registro"]
        self.assertEqual(self.app("avanzar_registro", {"prueba": self.prueba(primera),
                                                       "generacion_registro": g + 1}).get("error"),
                         "prueba_no_consumida")
        self.assertEqual(self.app("avanzar_registro", {"prueba": self.prueba(s),
                                                       "generacion_registro": g + 2}).get("error"), "generacion")
        self.assertIsNone(self.app("avanzar_registro", {"prueba": self.prueba(s),
                                                        "generacion_registro": g + 1}).get("error"))
        self.assertEqual(self.app("avanzar_registro", {"prueba": self.prueba(s),
                                                       "generacion_registro": g + 2}).get("error"),
                         "prueba_reutilizada")
        # Un avance hecho por un tercero con una prueba observada solo deja el registro por detrás: falla cerrado.
        with self.assertRaises(ValueError):
            self.f._registro()
        self.assertIsNotNone(self.verificar(self.firma(self.brida)))

    def test_una_firma_rechazada_no_deja_avanzar_el_registro_con_la_anterior(self):
        """Solo la firma que consume la última comprobación avala publicar un registro: si esa se rechaza, la prueba de
        una acción anterior del mismo proceso no vale en su lugar."""
        self.assertIsNone(self.verificar(self.firma(self.brida)))
        self.assertIsNotNone(firmas_registro._ULTIMA_PRUEBA, "la firma aceptada no dejó su prueba")
        self.assertIsNotNone(self.verificar(self.firma(self.ajena)))
        actual, g = self.f._registro(), self.app.ancla["generacion_registro"]
        siguiente = self.f._crear_registro(actual["claves"], actual["huella_principal"], alguna_vez=True,
                                           generacion=g + 1)
        with self.assertRaises(self.f.ErrorAncla):
            firmas_registro._anclar_registro(siguiente)
        self.assertEqual(self.app.ancla["generacion_registro"], g, "avanzó con la prueba de una acción anterior")

    def test_auxiliar_operador_con_aval_de_otra_clave_no_avanza(self):
        operador = Clave(self.dir)
        self.registrar_operador(operador, avalado=True)
        conf = self.firma_operador(operador, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        firma = conf["firma"]
        msg = self.f.mensaje(("plan.ejecutar", HUELLA_PLAN), firma["fecha"], firma["nonce"],
                             prefijo=self.f.PREFIJO_OPERADOR)
        prueba = self.f._prueba(firma, msg, "operador")
        aval_falso = self.firma(self.ajena, "operador.registrar", self.huella(operador))
        prueba["operador"]["aval"] = {k: aval_falso[k] for k in ("fecha", "nonce", "valor", "dominio")}
        g = self.app.ancla["generacion_ledger"]
        actual = self.ledger_canonico()
        nuevo = self.f._canon_ledger({**self.f._leer_nonces(), firma["nonce"]: firmas_nucleo._ahora().timestamp()})
        self.assertEqual(self.app("avanzar", {"prueba": prueba, "generacion_ledger": g + 1, "ledger_anterior": actual,
                                              "ledger_nuevo": nuevo}).get("error"), "aval")
        prueba["operador"]["clave_publica"] = self.brida.publica   # «operador» con la clave de Brida: no
        self.assertEqual(self.app("avanzar", {"prueba": prueba, "generacion_ledger": g + 1, "ledger_anterior": actual,
                                              "ledger_nuevo": nuevo}).get("error"), "prueba")

    def test_restaurar_el_ledger_justo_anterior_no_permite_reenviar(self):
        """El retroceso más ajustado: copia del ledger justo antes de consumir S, consumir S, restaurar, reenviar S."""
        self.assertIsNone(self.verificar(self.firma(self.brida)))   # el ledger ya tiene historia
        s = self.firma(self.brida)
        copia = self.leer(self.f.NONCES)
        self.assertIsNone(self.verificar(s))
        self.escribir(self.f.NONCES, copia)
        self.assertIsNotNone(self.verificar(s), "la firma consumida se aceptó otra vez tras restaurar el ledger")
        self.assertIsNotNone(self.verificar(s), "la segunda repetición también debe rechazarse")

    def test_quitar_el_nonce_de_un_ledger_bien_formado_no_permite_reenviar(self):
        import json
        s = self.firma(self.brida)
        self.assertIsNone(self.verificar(s))
        datos = json.loads(self.leer(self.f.NONCES))
        datos.pop(s["nonce"])
        self.escribir(self.f.NONCES, json.dumps(datos).encode())
        self.assertIsNotNone(self.verificar(s), "la firma se aceptó otra vez tras quitar su nonce del ledger")

    def test_tras_detectar_el_retroceso_las_firmas_nuevas_funcionan(self):
        s = self.firma(self.brida)
        copia = self.leer(self.f.NONCES)
        self.assertIsNone(self.verificar(s))
        self.escribir(self.f.NONCES, copia)
        self.assertIsNotNone(self.verificar(s))
        # S ya está consumida, así que el auxiliar no reinicia con ella. La primera firma nueva sí reinicia el
        # ledger (y, como siempre en el reinicio, se rechaza); la siguiente, posterior a la barrera, vale.
        self.assertIsNotNone(self.verificar(self.firma(self.brida)), "la firma que reinicia el ledger se aceptó")
        import time
        time.sleep(1.1)   # la barrera del reanclaje es de su segundo: la firma nueva es posterior
        self.assertIsNone(self.verificar(self.firma(self.brida)), "tras el reanclaje, la app no pudo volver a firmar")

    def test_sin_ancla_disponible_no_se_acepta_ninguna_firma(self):
        self.app.fallar = True
        self.assertIsNotNone(self.verificar(self.firma(self.brida)), "sin respuesta de Brida se aceptó una firma")

    def test_restaurar_el_registro_previo_a_una_revocacion_no_reabre_la_secundaria(self):
        """Alta y alcance de una secundaria, revocación y restauración de la copia sellada previa."""
        import json
        operador, secundaria = Clave(self.dir), Clave(self.dir)
        self.registrar_operador(operador, avalado=True)
        h = self.huella(secundaria)
        g0 = self.app.ancla["generacion_registro"]
        r = self.f.registrar_clave_local({
            "version_contrato": 1, "etiqueta": "Brida Pruebas", "clave_publica": secundaria.publica,
            "confirmacion": self.confirmacion_operador(operador, "firma.brida.registrar", "Brida Pruebas",
                                                       self.f.huella_solicitud_clave("Brida Pruebas",
                                                                                     secundaria.publica))})
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla["generacion_registro"], g0 + 1, "el alta de la secundaria no avanzó el ancla")
        politica = {"huella_clave": h, "ambito": {"tipo": "real"}, "acciones": ["benchmark.ejecutar"],
                    "caduca_el": None}
        huella_politica = "sha256:" + hashlib.sha256(json.dumps(politica, sort_keys=True, ensure_ascii=False,
                                                                separators=(",", ":")).encode()).hexdigest()[:32]
        actual = self.f._registro()
        claves = [dict(x) for x in actual["claves"]]
        i = next(i for i, x in enumerate(claves) if x["huella_clave"] == h)
        claves[i].update(ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"], caduca_el=None)
        nuevo = self.f._crear_registro(claves, actual["huella_principal"], alguna_vez=True,
                                       generacion=actual["generacion"] + 1)
        r = self.f.asignar_alcance_clave({
            "version_contrato": 1, "huella_clave": h, "ambito": {"tipo": "real"}, "acciones": ["benchmark.ejecutar"],
            "caduca_el": None, "sello": self.sello(nuevo, operador),
            "confirmacion": self.confirmacion_operador(operador, "firma.brida.alcance", "Brida Pruebas",
                                                       huella_politica)})
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla["generacion_registro"], g0 + 2)
        copia = self.leer(self.f.ESTADO)   # registro sellado con la secundaria activa y con permisos
        r = self.f.revocar_clave_local({"version_contrato": 1, "huella_clave": h, "confirmacion":
                                        self.confirmacion_operador(operador, "firma.brida.revocar", "Brida Pruebas", h)})
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla["generacion_registro"], g0 + 3, "la revocación no avanzó el ancla")
        self.escribir(self.f.ESTADO, copia)
        with self.assertRaises(ValueError) as ctx:
            self.f._registro()
        self.assertIn("generación", str(ctx.exception))
        self.assertTrue(any(x["huella_clave"] == h and x["estado"] == "activa"
                            for x in json.loads(copia)["claves"]), "la copia no es la previa a la revocación")
        firma = self.firma_v1(secundaria, "benchmark.ejecutar", HUELLA_PLAN)
        self.assertIsNotNone(self.f.verificar({"confirmado": True, "huella": HUELLA_PLAN, "firma": firma},
                                              accion="benchmark.ejecutar", huella=HUELLA_PLAN),
                             "la clave revocada firmó tras restaurar el registro previo")
        self.assertIsNotNone(self.verificar(self.firma(self.brida)), "con un registro restaurado se aceptó una firma")

    # ── Flujo normal ───────────────────────────────────────────────────────────────────────────────────────────────
    def test_flujo_normal_avanza_la_generacion_una_vez_por_firma(self):
        inicio = self.app.ancla["generacion_ledger"]
        for _ in range(3):
            self.assertIsNone(self.verificar(self.firma(self.brida)))
        self.assertEqual(self.app.ancla["generacion_ledger"], inicio + 3)
        repetida = self.firma(self.brida)
        self.assertIsNone(self.verificar(repetida))
        self.assertIsNotNone(self.verificar(repetida), "una firma repetida sin tocar archivos se aceptó")
        self.assertEqual(self.app.ancla["huella_ledger"], self.f._huella_ledger(self.f._leer_nonces()))
        self.assertEqual(self.app.ancla["ultimo_nonce"], repetida["nonce"])

    def test_con_el_ancla_solo_vale_la_firma_v2_real(self):
        """El auxiliar solo acepta como prueba la v2 «real» (la que firma Brida en producción)."""
        self.assertIsNotNone(self.verificar(self.firma_v1(self.brida)), "una firma v1 se aceptó con el ancla activa")
        self.assertIsNone(self.verificar(self.firma(self.brida)))

    def test_el_registro_de_la_misma_clave_sigue_siendo_idempotente(self):
        r = self.registrar(self.brida, alta=False)
        self.assertIsNone(r["error"], r)

    def test_registro_borrado_solo_vuelve_la_principal_anclada(self):
        """Tras borrar el registro, la app vuelve a registrar SU clave (no es otra alta) y sigue firmando."""
        os.unlink(rutas.estado_firmas(self.f.ESTADO))
        antes = dict(self.app.ancla)
        r = self.registrar(self.brida)
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla, antes, "volver a registrar la principal anclada mutó el ancla")
        self.assertIsNone(self.verificar(self.firma(self.brida)))

    def test_rotacion_con_la_firma_de_la_actual_y_activacion_en_la_app(self):
        """La rotación avanza la generación del registro en el ancla con su propia firma; la app, al activar la
        pendiente, solo reescribe la principal del ancla (`FirmaBrida.activarClavePendiente`)."""
        nueva = Clave(self.dir)
        g = self.app.ancla["generacion_registro"]
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        rotacion = {"algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce,
                    "valor": self.brida.firmar(self.f.mensaje((nueva.publica,), fecha, nonce, "brida-rotacion:v1"))}
        r = self.f.registrar({"version_contrato": 1, "clave_publica": nueva.publica, "rotacion": rotacion})
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla["generacion_registro"], g + 1)
        self.assertEqual(self.f._registro()["generacion"], g + 1)
        self.assertIsNotNone(self.verificar(self.firma(nueva)), "antes de activar en la app, el ancla manda")
        self.app.activar(nueva)
        self.assertIsNone(self.verificar(self.firma(nueva)))
        self.assertIsNotNone(self.verificar(self.firma(self.brida)), "la clave rotada siguió firmando")

    def test_migracion_exige_la_prueba_de_alta_de_la_app(self):
        """Instalación anterior: registro con principal y ancla sin alta. Una firma de acción no da el alta (solo
        `firma.brida.alta`); se rechaza y la app completa el alta volviendo a registrar su clave con la prueba."""
        self.app.ancla = None
        s = self.firma(self.brida)
        self.assertIsNotNone(self.verificar(s), "una firma de acción dio el alta de la migración")
        self.assertIsNone(self.app.ancla)
        self.assertTrue(self.f.estado()["ancla_pendiente"])
        g = self.f._registro()["generacion"]
        r = self.registrar(self.brida)
        self.assertIsNone(r["error"], r)
        self.assertFalse(r["ancla_pendiente"])
        self.assertEqual(self.app.ancla["huella_principal"], self.huella(self.brida))
        self.assertEqual(self.app.ancla["generacion_registro"], g)
        self.assertEqual(self.f._registro()["generacion"], g)
        self.assertIsNone(self.verificar(self.firma(self.brida)))

    def test_migracion_sin_ledger_ancla_una_barrera(self):
        """Si el ledger falta al migrar (borrado), el alta lo ancla con barrera: nada anterior al alta puede repetirse."""
        self.app.ancla = None
        os.unlink(rutas.estado_firmas(self.f.NONCES))
        self.assertIsNone(self.registrar(self.brida)["error"])
        self.assertIsNotNone(self.app.ancla, "la migración no dio el alta")
        import json
        en_disco = json.loads(self.leer(self.f.NONCES))
        self.assertIn(BARRERA, en_disco)
        self.assertEqual(self.app.ancla["huella_ledger"], _huella_texto(self.f._canon_ledger(en_disco)))

    def test_migracion_no_ancla_una_principal_sustituida(self):
        """Si antes de migrar alguien cambió la principal del registro, la migración no la ancla y nada firma."""
        self.app.ancla = None
        entrada = self.f._entrada_clave("Brida instalada", self.ajena.publica, self.huella(self.ajena),
                                        "2026-12-08 00:00:00", ambito={"tipo": "real"},
                                        acciones=list(self.f.ACCIONES))
        self.f._guardar_registro(self.f._crear_registro([entrada], self.huella(self.ajena), alguna_vez=True))
        self.assertIsNotNone(self.verificar(self.firma(self.ajena)))
        self.assertIsNone(self.app.ancla, "la migración ancló una principal que no es la clave de Brida")

    # ── El ancla por la vía del operador
    # ─────────────────────────────────────────────────────────────────────────────────
    def firma_operador(self, clave, partes, huella_conf):
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        valor = clave.firmar(self.f.mensaje(partes, fecha, nonce, prefijo=self.f.PREFIJO_OPERADOR))
        return {"confirmado": True, "huella": huella_conf,
                "firma": {"firmante": "operador", "algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce,
                          "valor": valor}}

    def confirmacion_operador(self, clave, accion, etiqueta, huella):
        return self.firma_operador(clave, (accion, etiqueta, huella), huella)

    def sello(self, registro, operador):
        """Sello del operador sobre el registro completo (lo que produce `gestor-operador firmar-registro`)."""
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        partes = (self.f.huella_registro(registro), str(registro.get("generacion", 0)))
        valor = operador.firmar(self.f.mensaje(partes, fecha, nonce, prefijo=self.f.PREFIJO_SELLO_REGISTRO))
        return {"firmante": "operador", "huella_operador": self.huella(operador), "algoritmo": self.f.ALGORITMO,
                "fecha": fecha, "nonce": nonce, "valor": valor}

    def registrar_operador(self, clave, avalado: bool):
        datos = {"version_contrato": 1, "clave_publica": clave.publica}
        if avalado:
            datos["confirmacion"] = {"firma": self.firma(self.brida, "operador.registrar", self.huella(clave))}
        r = self.f.registrar_operador(datos)
        self.assertIsNone(r["error"], r)
        self.assertEqual(r["operador"]["avalada"], avalado)

    def test_operador_ajeno_tras_borrar_su_registro_no_firma(self):
        """Borrar `firma-operador.json` deja registrar una clave sin aval: con el ancla, esa clave no firma nada."""
        self.registrar_operador(self.ajena, avalado=False)
        conf = self.firma_operador(self.ajena, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        self.assertIsNotNone(self.f.verificar(conf, accion="plan.ejecutar", huella=HUELLA_PLAN),
                             "un operador sin el aval de la principal anclada firmó una acción real")

    def firma_autorrevocacion(self, clave, huella=None) -> dict:
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        valor = clave.firmar(self.f.mensaje((huella or self.huella(clave),), fecha, nonce,
                                            prefijo=self.f.PREFIJO_OPERADOR_REVOCAR))
        return {"firmante": "operador", "algoritmo": self.f.ALGORITMO, "fecha": fecha, "nonce": nonce, "valor": valor}

    def test_operador_sin_aval_se_autorrevoca_con_el_ancla(self):
        """La autorrevocación con la propia clave no exige aval, tampoco en el auxiliar."""
        operador = Clave(self.dir)
        self.registrar_operador(operador, avalado=False)
        g = self.app.ancla["generacion_ledger"]
        firma = self.firma_autorrevocacion(operador)
        r = self.f.revocar_operador({"version_contrato": 1, "confirmacion": {"firma": firma}})
        self.assertIsNone(r["error"], r)
        self.assertFalse(r["operador"]["registrada"])
        self.assertEqual(self.app.ancla["generacion_ledger"], g + 1, "la autorrevocación no consumió su nonce")
        # La misma prueba (armada a mano: el registro ya no tiene la clave) no vale otra vez.
        texto = self.f.mensaje((self.huella(operador),), firma["fecha"], firma["nonce"], self.f.PREFIJO_OPERADOR_REVOCAR)
        prueba = {"mensaje": base64.b64encode(texto).decode(), "valor": firma["valor"], "firmante": "operador",
                  "operador": {"clave_publica": operador.publica, "aval": None}}
        import json
        actual = self.ledger_canonico()
        nuevo = self.f._canon_ledger({**json.loads(actual), firma["nonce"] + "x": firmas_nucleo._ahora().timestamp()})
        self.assertEqual(self.app("avanzar", {"prueba": prueba, "generacion_ledger": g + 2, "ledger_anterior": actual,
                                              "ledger_nuevo": nuevo}).get("error"), "nonce_usado")

    def test_auxiliar_revocacion_sin_aval_solo_de_la_propia_clave(self):
        """Sin aval, `gestor-operador-revocar:v1` vale solo sobre la huella de la clave que firma (y nunca la activa);
        `gestor-operador:v1` sin aval sigue rechazado."""
        operador = Clave(self.dir)
        actual, g, antes = self.ledger_canonico(), self.app.ancla["generacion_ledger"], dict(self.app.ancla)

        def prueba_sin_aval(clave, texto: bytes, valor: str) -> dict:
            return {"mensaje": base64.b64encode(texto).decode(), "valor": valor, "firmante": "operador",
                    "operador": {"clave_publica": clave.publica, "aval": None}}

        def intento(prueba, nonce) -> dict:
            import json
            nuevo = self.f._canon_ledger({**json.loads(actual), nonce: firmas_nucleo._ahora().timestamp()})
            return self.app("avanzar", {"prueba": prueba, "generacion_ledger": g + 1, "ledger_anterior": actual,
                                        "ledger_nuevo": nuevo})

        casos = []
        for motivo, clave, huella, prefijo, partes in (
                ("revocar otra huella", operador, self.huella(self.ajena), self.f.PREFIJO_OPERADOR_REVOCAR, None),
                ("la clave activa", self.brida, self.huella(self.brida), self.f.PREFIJO_OPERADOR_REVOCAR, None),
                ("gestor-operador:v1 sin aval", operador, None, self.f.PREFIJO_OPERADOR, ("plan.ejecutar", HUELLA_PLAN))):
            fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
            texto = self.f.mensaje(partes or (huella,), fecha, nonce, prefijo=prefijo)
            casos.append((motivo, prueba_sin_aval(clave, texto, clave.firmar(texto)), nonce))
        for motivo, prueba, nonce in casos:
            with self.subTest(motivo):
                self.assertEqual(intento(prueba, nonce).get("error"), "prueba", motivo)
                self.assertEqual(self.app.ancla, antes, f"el ancla cambió con {motivo}")
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        texto = self.f.mensaje((self.huella(operador),), fecha, nonce, prefijo=self.f.PREFIJO_OPERADOR_REVOCAR)
        self.assertIsNone(intento(prueba_sin_aval(operador, texto, operador.firmar(texto)), nonce).get("error"))

    def prueba_autorrevocacion(self, clave) -> tuple[dict, str]:
        """Prueba fresca de autorrevocación sin aval, como la armaría cualquiera con una clave propia."""
        fecha, nonce = self.fecha(), secrets.token_urlsafe(18)
        texto = self.f.mensaje((self.huella(clave),), fecha, nonce, prefijo=self.f.PREFIJO_OPERADOR_REVOCAR)
        return ({"mensaje": base64.b64encode(texto).decode(), "valor": clave.firmar(texto), "firmante": "operador",
                 "operador": {"clave_publica": clave.publica, "aval": None}}, nonce)

    def test_autorrevocacion_sin_aval_solo_avanza(self):
        """Sin aval, la autorrevocación vale para `avanzar` y para nada más."""
        import json
        antes = dict(self.app.ancla)
        g = antes["generacion_ledger"]
        prueba, _ = self.prueba_autorrevocacion(Clave(self.dir))
        self.assertEqual(self.app("reiniciar", {"prueba": prueba, "generacion_ledger": g + 1,
                                                "ledger_nuevo": self.barrera_valida()}).get("error"), "prueba")
        self.assertEqual(self.app.ancla, antes, "una autorrevocación sin aval reinició el ledger")
        prueba, nonce = self.prueba_autorrevocacion(Clave(self.dir))
        actual = self.ledger_canonico()
        nuevo = self.f._canon_ledger({**json.loads(actual), nonce: firmas_nucleo._ahora().timestamp()})
        self.assertIsNone(self.app("avanzar", {"prueba": prueba, "generacion_ledger": g + 1, "ledger_anterior": actual,
                                               "ledger_nuevo": nuevo}).get("error"))
        despues = dict(self.app.ancla)
        self.assertEqual(self.app("avanzar_registro", {"prueba": prueba, "generacion_registro":
                                                       despues["generacion_registro"] + 1}).get("error"), "prueba")
        self.assertEqual(self.app.ancla, despues, "una autorrevocación sin aval avanzó la generación del registro")

    def test_autorrevocacion_con_ledger_manipulado_pide_la_firma_de_brida(self):
        """Con el ledger manipulado, la autorrevocación sin aval no reinicia nada y el backend indica la vía de Brida."""
        operador = Clave(self.dir)
        self.registrar_operador(operador, avalado=False)
        self.escribir(self.f.NONCES, b"{}")
        antes = dict(self.app.ancla)
        r = self.f.revocar_operador({"version_contrato": 1,
                                     "confirmacion": {"firma": self.firma_autorrevocacion(operador)}})
        self.assertIsNotNone(r["error"], r)
        self.assertIn("operador.revocar", r["error"]["mensaje"])
        self.assertTrue(r["operador"]["registrada"])
        self.assertEqual(self.app.ancla, antes, "la autorrevocación sin aval tocó el ancla")
        # La vía que se indica: la firma de Brida. La primera reinicia el ledger (y se rechaza); la siguiente revoca.
        conf = lambda: {"firma": self.firma(self.brida, "operador.revocar", self.huella(operador))}  # noqa: E731
        self.assertIsNotNone(self.f.revocar_operador({"version_contrato": 1, "confirmacion": conf()})["error"])
        import time
        time.sleep(1.1)
        r = self.f.revocar_operador({"version_contrato": 1, "confirmacion": conf()})
        self.assertIsNone(r["error"], r)
        self.assertFalse(r["operador"]["registrada"])

    def test_operador_con_el_aval_de_la_principal_anclada_firma(self):
        operador = Clave(self.dir)
        self.registrar_operador(operador, avalado=True)
        conf = self.firma_operador(operador, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        self.assertIsNone(self.f.verificar(conf, accion="plan.ejecutar", huella=HUELLA_PLAN))

    def test_aval_copiado_de_otro_operador_no_vale(self):
        """El atacante copia el aval de un operador legítimo en un registro de operador con su propia clave."""
        import json
        legitimo = Clave(self.dir)
        self.registrar_operador(legitimo, avalado=True)
        registro = json.loads(self.leer(self.f.ESTADO_OPERADOR))
        registro.update(clave_publica=self.ajena.publica, huella_clave=self.huella(self.ajena))
        self.escribir(self.f.ESTADO_OPERADOR, json.dumps(registro).encode())
        conf = self.firma_operador(self.ajena, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        self.assertIsNotNone(self.f.verificar(conf, accion="plan.ejecutar", huella=HUELLA_PLAN),
                             "un aval de otra clave de operador habilitó al atacante")

    def test_firma_de_operador_sin_aval_no_se_consume_y_tras_avalar_vale_una_sola_vez(self):
        """Promoción: sin aval el auxiliar no tiene aval que verificar y rechaza la prueba, así que S no llega a
        consumirse. Tras el aval (que exige la firma de la principal), S vale una vez dentro de sus ±600 s y nunca
        dos; una firma nueva también vale."""
        operador = Clave(self.dir)
        self.registrar_operador(operador, avalado=False)
        s = self.firma_operador(operador, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        self.assertIsNotNone(self.f.verificar(s, accion="plan.ejecutar", huella=HUELLA_PLAN))
        r = self.f.registrar_operador({"version_contrato": 1, "clave_publica": operador.publica, "confirmacion": {
            "firma": self.firma(self.brida, "operador.registrar", self.huella(operador))}})
        self.assertIsNone(r["error"], r)
        self.assertTrue(r["operador"]["avalada"])
        self.assertIsNone(self.f.verificar(s, accion="plan.ejecutar", huella=HUELLA_PLAN),
                          "S no se consumió sin aval: tras avalar debe valer una vez")
        self.assertIsNotNone(self.f.verificar(s, accion="plan.ejecutar", huella=HUELLA_PLAN),
                             "una firma de operador se aceptó dos veces")
        nueva = self.firma_operador(operador, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        self.assertIsNone(self.f.verificar(nueva, accion="plan.ejecutar", huella=HUELLA_PLAN))

    def test_operador_que_pierde_el_aval_mientras_se_consume_su_firma_no_firma(self):
        """El auxiliar comprueba el aval de la prueba que recibe; el backend, el del registro de operador ya consumida la
        firma. Si el aval desaparece entre medias, la firma se rechaza y su nonce queda gastado."""
        import json
        operador = Clave(self.dir)
        self.registrar_operador(operador, avalado=True)
        avalado = self.leer(self.f.ESTADO_OPERADOR)
        registro = json.loads(avalado)
        registro["aval_principal"] = None

        def ancla(orden, datos):
            respuesta = self.app(orden, datos)
            if orden == "avanzar":
                self.assertIsNone(respuesta.get("error"), respuesta)
                self.escribir(self.f.ESTADO_OPERADOR, json.dumps(registro).encode())
            return respuesta

        conf = self.firma_operador(operador, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        with mock.patch.object(firmas_registro, "_PROVEEDOR_ANCLA", ancla):
            error = self.f.verificar(conf, accion="plan.ejecutar", huella=HUELLA_PLAN)
        self.assertIsNotNone(error, "se aceptó la firma de un operador que ya no tiene el aval")
        self.assertIn("no tiene el aval", error["mensaje"])
        self.escribir(self.f.ESTADO_OPERADOR, avalado)
        self.assertIsNotNone(self.f.verificar(conf, accion="plan.ejecutar", huella=HUELLA_PLAN),
                             "la firma rechazada por falta de aval se pudo reenviar")

    def test_registro_y_operador_falsos_con_aval_propio_no_firman(self):
        """Ataque combinado: principal propia en el registro y operador avalado por ella. El ancla lo rechaza."""
        import json
        operador = Clave(self.dir)
        entrada = self.f._entrada_clave("Brida instalada", self.ajena.publica, self.huella(self.ajena),
                                        "2026-12-08 00:00:00", ambito={"tipo": "real"},
                                        acciones=list(self.f.ACCIONES))
        registro = self.f._registro()
        self.f._guardar_registro(self.f._crear_registro([entrada], self.huella(self.ajena), alguna_vez=True,
                                                        generacion=registro["generacion"]))
        aval = self.firma(self.ajena, "operador.registrar", self.huella(operador))
        self.escribir_nuevo(self.f.ESTADO_OPERADOR, json.dumps({
            "clave_publica": operador.publica, "huella_clave": self.huella(operador),
            "registrada_el": "2026-12-08 00:00:00", "registrada_alguna_vez": True,
            "aval_principal": {"huella_principal": self.huella(self.ajena), **aval}}).encode())
        self.assertTrue(self.f.estado_operador()["avalada"])
        self.assertIsNone(self.f._motivo_operador_sin_aval(self.f._der_clave(operador.publica)),
                          "el montaje del ataque no es coherente: el aval falso debería parecer válido")
        conf = self.firma_operador(operador, ("plan.ejecutar", HUELLA_PLAN), HUELLA_PLAN)
        self.assertIsNotNone(self.f.verificar(conf, accion="plan.ejecutar", huella=HUELLA_PLAN),
                             "un operador avalado por una principal falsa firmó una acción real")

    # ── Ranuras: nunca alcanzan el ancla real ──────────────────────────────────────────────────────────────────────
    def _ranura(self, completa: bool):
        ranuras = os.path.join(self.dir, "ranuras")
        carpeta = os.path.join(ranuras, "2")
        os.makedirs(os.path.join(carpeta, "almacen"), exist_ok=True)
        parches = [mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", ranuras)]
        for i, nombre in enumerate(self.f._rutas_datos()):
            if not completa and i:
                break
            ruta = os.path.join(carpeta, nombre.lower())
            os.makedirs(ruta, exist_ok=True)
            parches.append(mock.patch.object(rutas, nombre, ruta))
        for p in parches:
            p.start()
            self.addCleanup(p.stop)

    def test_un_backend_de_ranura_no_consulta_el_ancla_real(self):
        self._ranura(completa=True)
        self.app.llamadas.clear()
        self.assertIsNone(self.f._proveedor_ancla(), "el backend de una ranura usaría el ancla real")
        self.registrar(self.ajena)
        self.verificar(self.firma(self.ajena))
        self.assertEqual(self.app.llamadas, [], "una ranura consultó o avanzó el ancla de la Brida real")

    def test_una_ranura_mal_formada_sigue_anclada(self):
        """Si no se puede decidir que es una ranura válida, se sigue anclando: fallo cerrado."""
        self._ranura(completa=False)
        with self.assertRaises(ValueError):
            self.f.raiz_ranura()
        self.assertIs(self.f._proveedor_ancla(), self.app)

    # ── Recuperar y reparar con el ancla ───────────────────────────────────────────────────────────────────────────
    def test_recuperar_el_registro_solo_con_la_principal_anclada(self):
        clave_op = Clave(self.dir)
        self.registrar_operador(clave_op, avalado=True)
        g = self.app.ancla["generacion_registro"]
        danado = b'{"version_registro": 3, "claves": ['
        self.escribir(self.f.ESTADO, danado)
        huella_danado = "sha256:" + hashlib.sha256(danado).hexdigest()

        def recuperar(clave):
            conf = self.firma_operador(clave_op, ("firma.registro.recuperar", huella_danado, self.huella(clave)),
                                       huella_danado)
            return self.f.recuperar_registro({"version_contrato": 1, "clave_publica": clave.publica,
                                              "confirmacion": conf})

        r = recuperar(self.ajena)
        self.assertEqual((r["error"] or {}).get("codigo"), "ancla",
                         "la recuperación instaló una principal que no es la anclada")
        r = recuperar(self.brida)
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla["generacion_registro"], g + 1)
        self.assertEqual(self.f._registro()["generacion"], g + 1)
        self.assertIsNone(self.verificar(self.firma(self.brida)))

    def test_recuperar_un_registro_restaurado_por_detras_del_ancla(self):
        """Un registro bien formado pero con la generación vieja (restaurado) no vale y se recupera con el operador."""
        clave_op, secundaria = Clave(self.dir), Clave(self.dir)
        self.registrar_operador(clave_op, avalado=True)
        copia = self.leer(self.f.ESTADO)
        r = self.f.registrar_clave_local({
            "version_contrato": 1, "etiqueta": "Brida Pruebas", "clave_publica": secundaria.publica,
            "confirmacion": self.confirmacion_operador(clave_op, "firma.brida.registrar", "Brida Pruebas",
                                                       self.f.huella_solicitud_clave("Brida Pruebas",
                                                                                     secundaria.publica))})
        self.assertIsNone(r["error"], r)
        self.escribir(self.f.ESTADO, copia)
        with self.assertRaises(ValueError):
            self.f._registro()
        self.assertIsNotNone(self.verificar(self.firma(self.brida)), "un registro restaurado autorizó una firma")
        huella_danado = "sha256:" + hashlib.sha256(copia).hexdigest()
        conf = self.firma_operador(clave_op, ("firma.registro.recuperar", huella_danado, self.huella(self.brida)),
                                   huella_danado)
        r = self.f.recuperar_registro({"version_contrato": 1, "clave_publica": self.brida.publica,
                                       "confirmacion": conf})
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.f._registro()["generacion"], self.app.ancla["generacion_registro"])
        self.assertIsNone(self.verificar(self.firma(self.brida)))

    def test_tras_reparar_el_ledger_la_firma_siguiente_vale_a_la_primera(self):
        import time
        clave_op = Clave(self.dir)
        self.registrar_operador(clave_op, avalado=True)
        self.assertIsNone(self.verificar(self.firma(self.brida)))
        danado = b"[1, 2"
        self.escribir(self.f.NONCES, danado)
        huella_danado = "sha256:" + hashlib.sha256(danado).hexdigest()
        conf = self.firma_operador(clave_op, ("firma.nonces.reparar", huella_danado), huella_danado)
        r = self.f.reparar_nonces({"version_contrato": 1, "confirmacion": conf})
        self.assertIsNone(r["error"], r)
        self.assertEqual(self.app.ancla["huella_ledger"], self.f._huella_ledger(self.f._leer_nonces()),
                         "el ancla no avanzó al ledger reparado")
        time.sleep(1.1)   # la barrera es del segundo de la reparación
        self.assertIsNone(self.verificar(self.firma(self.brida)), "tras reparar, la primera firma nueva se rechazó")

    def test_reparar_sin_respuesta_del_ancla_no_toca_el_ledger(self):
        clave_op = Clave(self.dir)
        self.registrar_operador(clave_op, avalado=True)
        danado = b"[1, 2"
        self.escribir(self.f.NONCES, danado)
        huella_danado = "sha256:" + hashlib.sha256(danado).hexdigest()
        self.app.fallar_en = {"reiniciar"}
        conf = self.firma_operador(clave_op, ("firma.nonces.reparar", huella_danado), huella_danado)
        r = self.f.reparar_nonces({"version_contrato": 1, "confirmacion": conf})
        self.assertEqual((r["error"] or {}).get("codigo"), "ancla", r)
        self.assertEqual(self.leer(self.f.NONCES), danado, "el ledger se reparó sin que el ancla lo aceptara")

    # ── Solo desde la sesión local ─────────────────────────────────────────────────────────────────────────────────
    REMOTAS = ("SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY", "REMOTE_ADDR", "SUDO_UID")

    def sesion_local(self):
        """El entorno sin rastro de sesión remota: la batería puede lanzarse por SSH."""
        return mock.patch.dict(os.environ, {k: v for k, v in os.environ.items() if k not in self.REMOTAS}, clear=True)

    def test_solo_es_local_la_sesion_del_propietario(self):
        with self.sesion_local():
            self.assertTrue(firmas_almacen._solo_usuario_local())
            for variable in self.REMOTAS:
                with self.subTest(variable), mock.patch.dict(os.environ, {variable: "x"}):
                    self.assertFalse(firmas_almacen._solo_usuario_local())
            with mock.patch.object(firmas_almacen.os, "geteuid", lambda: os.getuid() + 1):
                self.assertFalse(firmas_almacen._solo_usuario_local())

    def test_las_ordenes_de_claves_se_rechazan_desde_una_sesion_remota(self):
        """Cada petición es válida: por SSH da `local` sin tocar nada y, desde la sesión local, pasa esa puerta."""
        import copy
        operador, una, otra = Clave(self.dir), Clave(self.dir), Clave(self.dir)
        self.registrar_operador(operador, avalado=True)
        pruebas = self.f.ETIQUETA_BRIDA_PRUEBAS

        def por_ssh_y_en_local(orden, datos, esperado=None):
            def estado():
                return self.leer(self.f.ESTADO), self.leer(self.f.NONCES), copy.deepcopy(self.app.ancla)
            datos, antes = {"version_contrato": 1, **datos}, estado()
            with self.subTest(orden.__name__):
                with mock.patch.dict(os.environ, {"SSH_CONNECTION": "192.0.2.1 50000 192.0.2.2 22"}):
                    r = orden(datos)
                self.assertEqual((r["error"] or {}).get("codigo"), "local", r["error"])
                self.assertEqual(estado(), antes, "una orden rechazada por remota cambió el estado")
            r = orden(datos)
            self.assertEqual((r["error"] or {}).get("codigo"), esperado, r["error"])

        def danar(nombre) -> str:
            danado = b"[1, 2"
            self.escribir(nombre, danado)
            return "sha256:" + hashlib.sha256(danado).hexdigest()

        with self.sesion_local():
            por_ssh_y_en_local(self.f.registrar_clave_local, {
                "etiqueta": pruebas, "clave_publica": una.publica,
                "confirmacion": self.confirmacion_operador(operador, "firma.brida.registrar", pruebas,
                                                           self.f.huella_solicitud_clave(pruebas, una.publica))})
            # Sin sello no se asigna nada, pero la respuesta ya es la de después de la puerta.
            por_ssh_y_en_local(self.f.asignar_alcance_clave, {
                "huella_clave": self.huella(una), "ambito": {"tipo": "real"}, "acciones": ["benchmark.ejecutar"],
                "caduca_el": None, "confirmacion": {}}, "sello")
            por_ssh_y_en_local(self.f.revocar_clave_local, {
                "huella_clave": self.huella(una),
                "confirmacion": self.confirmacion_operador(operador, "firma.brida.revocar", pruebas,
                                                           self.huella(una))})
            por_ssh_y_en_local(self.f.registrar_pruebas_desde_brida, {
                "etiqueta": pruebas, "clave_publica": otra.publica,
                "confirmacion": {"firma": self.firma(self.brida, "firma.brida.pruebas.registrar", self.huella(otra))}})
            huella = danar(self.f.ESTADO)
            por_ssh_y_en_local(self.f.recuperar_registro, {
                "clave_publica": self.brida.publica,
                "confirmacion": self.firma_operador(operador, ("firma.registro.recuperar", huella,
                                                               self.huella(self.brida)), huella)})
            huella = danar(self.f.NONCES)
            por_ssh_y_en_local(self.f.reparar_nonces, {
                "confirmacion": self.firma_operador(operador, ("firma.nonces.reparar", huella), huella)})

    def test_limites_de_fecha_nonce_y_firma_que_comprobaba_h30(self):
        """Ventana de ±600 s, nonce de 16 a 64 caracteres y firma de 8 a 80 bytes.

        Venían de `comprobarLimitesDelBackend`, que con un HOME temporal ya no puede aceptar firmas (el backend falla
        cerrado sin la Brida de la cuenta). Son límites del formato, previos al ancla: se miden en el camino sin ancla
        del proceso (`SIN_ANCLA`) con la verificación criptográfica sustituida, igual que hacía.
        """
        import datetime
        import types

        f = self.f
        fijo = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
        texto = lambda d: (fijo + datetime.timedelta(seconds=d)).strftime("%Y-%m-%dT%H:%M:%SZ")  # noqa: E731
        der = f._der_clave(self.brida.publica)
        verificada = types.SimpleNamespace(returncode=0, stdout="Verified OK")
        self.escribir(f.NONCES, b"{}")

        def aceptar(nonce: str, tamano: int) -> bool:
            firma = {"algoritmo": f.ALGORITMO, "fecha": texto(0), "nonce": nonce,
                     "valor": base64.b64encode(bytes([0xA5]) * tamano).decode()}
            return f._comprobar(firma, ("operador.revocar", "sha256:fixture"), der) is None

        with mock.patch.object(firmas_nucleo, "_ahora", lambda: fijo), mock.patch.object(firmas_registro, "_PROVEEDOR_ANCLA", firmas_registro.SIN_ANCLA), \
                mock.patch.object(f.subprocess, "run", lambda *a, **k: verificada):
            self.assertEqual([f._fecha_valida(texto(d)) for d in (0, 600, 601, -600, -601)],
                             [True, True, False, True, False])
            self.assertEqual([aceptar("a" * 16, 64), aceptar("b" * 64, 64), aceptar("c" * 15, 64),
                              aceptar("d" * 65, 64)], [True, True, False, False])
            self.assertEqual([aceptar("e" * 16, 8), aceptar("f" * 16, 80), aceptar("g" * 16, 7),
                              aceptar("h" * 16, 81)], [True, True, False, False])
        self.assertEqual(len(der), 91)
        self.assertEqual(f._der_clave(base64.b64encode(der).decode()), der)
        self.assertIn("operador.revocar", f.ACCIONES)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestProveedorProduccion(unittest.TestCase):
    """Sin inyección y fuera de GESTOR_PRUEBA, el ancla es la Brida que contiene el backend, con la firma que declara."""

    EQUIPO = {"tipo": "equipo", "valor": "ABCDE12345"}

    def setUp(self):
        from gestor_modelos import firmas
        from gestor_modelos.pruebas import _nvme_simulado
        self.f = firmas
        self.addCleanup(setattr, firmas_registro, "_PROVEEDOR_ANCLA", getattr(firmas_registro, "_PROVEEDOR_ANCLA", None))
        firmas_registro._PROVEEDOR_ANCLA = None
        # Sin esto `_proveedor_ancla` sondea el volumen real del sistema dentro de la prueba.
        _nvme_simulado.sustituir_deteccion(self, _nvme_simulado.volumen_simulado(self))

    def test_en_produccion_el_proveedor_es_brida_instalada(self):
        original = rutas.PRUEBA
        rutas.PRUEBA = ""
        self.addCleanup(setattr, rutas, "PRUEBA", original)
        self.assertIs(self.f._proveedor_ancla(), self.f._ancla_brida_propia)

    def test_en_el_sandbox_sin_inyeccion_no_hay_ancla(self):
        self.assertIsNone(self.f._proveedor_ancla())

    def test_el_centinela_sin_ancla_solo_funciona_dentro_del_proceso(self):
        original = rutas.PRUEBA
        rutas.PRUEBA = ""
        self.addCleanup(setattr, rutas, "PRUEBA", original)
        firmas_registro._PROVEEDOR_ANCLA = firmas_registro.SIN_ANCLA
        self.assertIsNone(self.f._proveedor_ancla())
        firmas_registro._PROVEEDOR_ANCLA = None
        self.assertIs(self.f._proveedor_ancla(), self.f._ancla_brida_propia)

    def _sin_ejecutar(self):
        """Sustituye `subprocess.run` de firmas: anota cada orden y nunca ejecuta nada."""
        llamadas = []

        def run(argv, **_):
            llamadas.append(list(argv))
            return subprocess.CompletedProcess(argv, 0, "", "")

        parche = mock.patch.object(self.f.subprocess, "run", side_effect=run)
        parche.start()
        self.addCleanup(parche.stop)
        return llamadas

    def _bundle_falso(self, plist: dict | None, identidad: dict | None = EQUIPO, instalada: bool = True) -> Path:
        """Brida falsa que contiene este backend; `plist` son las claves del Info.plist además de la identidad."""
        import plistlib
        carpeta = tempfile.mkdtemp(prefix="brida-falsa-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, carpeta, True)
        app = Path(carpeta, "Brida.app")
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "MacOS" / "Brida").write_text("#!/bin/sh\nexit 0\n")
        if plist is not None:
            datos = {"CFBundleIdentifier": "dev.swon.brida", **plist}
            if identidad is not None:
                datos[rutas.CLAVE_PLIST_IDENTIDAD] = identidad
            (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps(datos))
        self._contiene_el_backend(app, instalada)
        firmas_registro._FIRMA_BRIDA_COMPROBADA = None
        return app

    def _contiene_el_backend(self, app: Path, instalada: bool = True) -> None:
        carpetas = (str(app.parent),) if instalada else self.f.rutas.CARPETAS_APLICACIONES
        for parche in (mock.patch.object(rutas, "app_contenedora", lambda: str(app)),
                       mock.patch.object(self.f.rutas, "CARPETAS_APLICACIONES", carpetas)):
            parche.start()
            self.addCleanup(parche.stop)
        self.addCleanup(setattr, firmas_registro, "_FIRMA_BRIDA_COMPROBADA", None)
        firmas_registro._FIRMA_BRIDA_COMPROBADA = None

    def test_con_un_home_que_no_es_el_de_la_cuenta_no_se_ejecuta_nada(self):
        """Lo que pasaba antes de esta salvaguarda: las pruebas con HOME sintético lanzaban la Brida instalada."""
        self._bundle_falso({self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA})
        llamadas = self._sin_ejecutar()
        with mock.patch.dict(os.environ, {"HOME": os.environ["GESTOR_PRUEBA"]}):
            with self.assertRaisesRegex(self.f.ErrorAncla, "HOME no es la carpeta de la cuenta"):
                self.f._ancla_brida_propia("atestar", {})
        self.assertEqual(llamadas, [], "con un HOME ajeno se ejecutó codesign o la Brida instalada")

    def test_una_brida_sin_el_modo_auxiliar_declarado_no_se_ejecuta(self):
        """Una Brida anterior (sin `BridaAnclaFirma` en su Info.plist) abriría la app completa: no se lanza."""
        for plist in ({}, {self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA - 1},
                      {self.f.CLAVE_PLIST_ANCLA: str(self.f.VERSION_ANCLA)}):
            with self.subTest(plist=plist):
                self._bundle_falso(plist)
                llamadas = self._sin_ejecutar()
                with mock.patch.dict(os.environ, {"HOME": rutas.H_CANONICO}):
                    with self.assertRaises(self.f.ErrorAncla):
                        self.f._ancla_brida_propia("atestar", {})
                self.assertEqual([x[0] for x in llamadas], [self.f.CODESIGN],
                                 "se ejecutó una Brida que no declara el modo auxiliar")

    def test_una_brida_que_declara_el_modo_auxiliar_si_se_consulta(self):
        app = self._bundle_falso({self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA})
        llamadas = self._sin_ejecutar()
        with mock.patch.dict(os.environ, {"HOME": rutas.H_CANONICO}):
            with self.assertRaises(self.f.ErrorAncla):   # el doble no responde JSON: falla cerrado igualmente
                self.f._ancla_brida_propia("atestar", {})
        self.assertEqual([x[0] for x in llamadas], [self.f.CODESIGN, str(app / "Contents" / "MacOS" / "Brida")])

    def test_un_binario_sin_la_firma_fijada_no_se_ejecuta(self):
        """Un `Brida` falso en la ruta instalada: el backend no lo ejecuta y falla cerrado (con el HOME de la cuenta,
        para que lo pare `codesign` y no la salvaguarda de HOME)."""
        carpeta = tempfile.mkdtemp(prefix="brida-falsa-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, carpeta, True)
        app = Path(carpeta, "Brida.app")
        ejecutable = app / "Contents" / "MacOS" / "Brida"
        ejecutable.parent.mkdir(parents=True)
        marca = Path(carpeta, "ejecutado")
        ejecutable.write_text(f"#!/bin/sh\ntouch {marca}\necho '{{\"version\":2,\"estado\":\"sin_alta\"}}'\n")
        ejecutable.chmod(0o700)
        import plistlib
        # Quien solo puede escribir en la carpeta de la persona elige lo que declara el paquete, pero no puede firmar
        # con ese equipo ni con ese certificado; y sin firma tampoco vale declararse ad hoc.
        for identidad in (self.EQUIPO, {"tipo": "certificado", "valor": "a" * 40}, {"tipo": "proyecto", "valor": "a" * 40},
                          {"tipo": "adhoc", "valor": ""}):
            with self.subTest(identidad=identidad["tipo"]):
                (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
                    "CFBundleIdentifier": "dev.swon.brida", rutas.CLAVE_PLIST_IDENTIDAD: identidad,
                    self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA}))
                self._contiene_el_backend(app)
                with mock.patch.dict(os.environ, {"HOME": rutas.H_CANONICO}):
                    with self.assertRaisesRegex(self.f.ErrorAncla, "firma de código"):
                        self.f._ancla_brida_propia("atestar", {})
                self.assertFalse(marca.exists(), "se ejecutó un binario que no cumple el requisito de firma")

    def test_una_brida_con_icono_propio_vale_y_una_cambiada_no(self):
        """El icono que la persona elige va fuera de lo firmado: no invalida la app. Cambiar algo de dentro, sí."""
        import plistlib
        carpeta = tempfile.mkdtemp(prefix="brida-icono-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, carpeta, True)
        app = Path(carpeta, "Brida.app")
        ejecutable = app / "Contents" / "MacOS" / "Brida"
        ejecutable.parent.mkdir(parents=True)
        shutil.copyfile("/usr/bin/true", ejecutable)
        ejecutable.chmod(0o700)
        recurso = app / "Contents" / "Resources" / "dato.txt"
        recurso.parent.mkdir()
        recurso.write_text("original")
        (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "dev.swon.brida", "CFBundleExecutable": "Brida", "CFBundlePackageType": "APPL",
            rutas.CLAVE_PLIST_IDENTIDAD: {"tipo": "adhoc", "valor": ""},
            self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA}))
        subprocess.run([self.f.CODESIGN, "-f", "-s", "-", str(app)], check=True, capture_output=True)
        # Lo mismo que deja macOS: el archivo «Icon\\r» y la marca de icono propio en la carpeta de la app.
        (app / "Icon\r").touch()
        subprocess.run(["/usr/bin/xattr", "-wx", "com.apple.FinderInfo", "00" * 8 + "0400" + "00" * 22, str(app)],
                       check=True, capture_output=True)
        self._contiene_el_backend(app)
        with mock.patch.dict(os.environ, {"HOME": rutas.H_CANONICO}):
            with self.assertRaisesRegex(self.f.ErrorAncla, "no devolvió el ancla"):   # pasó la firma y se ejecutó
                self.f._ancla_brida_propia("atestar", {})
            firmas_registro._FIRMA_BRIDA_COMPROBADA = None
            recurso.write_text("cambiado")
            with self.assertRaisesRegex(self.f.ErrorAncla, "firma de código"):
                self.f._ancla_brida_propia("atestar", {})

    def test_el_requisito_sale_de_la_identidad_que_declara_el_paquete(self):
        casos = {
            "equipo": (self.EQUIPO, 'identifier "dev.swon.brida" and anchor apple generic '
                                    'and certificate leaf[subject.OU] = "ABCDE12345"'),
            "certificado": ({"tipo": "certificado", "valor": "a" * 40},
                            f'identifier "dev.swon.brida" and certificate leaf = H"{"a" * 40}"'),
            "proyecto": ({"tipo": "proyecto", "valor": "b" * 40},
                         f'identifier "dev.swon.brida" and certificate leaf = H"{"b" * 40}"'),
            "adhoc": ({"tipo": "adhoc", "valor": ""}, 'identifier "dev.swon.brida"'),
        }
        for tipo, (identidad, requisito) in casos.items():
            with self.subTest(tipo=tipo):
                self._bundle_falso({self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA}, identidad)
                llamadas = self._sin_ejecutar()
                with mock.patch.dict(os.environ, {"HOME": rutas.H_CANONICO}):
                    with self.assertRaises(self.f.ErrorAncla):
                        self.f._ancla_brida_propia("atestar", {})
                self.assertIn(f"-R={requisito}", llamadas[0])

    def test_sin_app_sin_identidad_o_con_una_mal_formada_se_falla_cerrado(self):
        llamadas = self._sin_ejecutar()
        with mock.patch.dict(os.environ, {"HOME": rutas.H_CANONICO}):
            with mock.patch.object(rutas, "app_contenedora", lambda: None):
                with self.assertRaisesRegex(self.f.ErrorAncla, "no está dentro de una Brida.app"):
                    self.f._ancla_brida_propia("atestar", {})
            for identidad in (None, {"tipo": "otro", "valor": ""}, {"tipo": "equipo", "valor": ""},
                              {"tipo": "equipo", "valor": 'X" or anchor apple'}, {"tipo": "certificado", "valor": "zz"},
                              {"tipo": "proyecto", "valor": ""}, {"tipo": "adhoc", "valor": "algo"}):
                with self.subTest(identidad=identidad):
                    self._bundle_falso({self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA}, identidad)
                    with self.assertRaisesRegex(self.f.ErrorAncla, "no declara"):
                        self.f._ancla_brida_propia("atestar", {})
        self.assertEqual(llamadas, [])

    def test_con_certificado_solo_vale_en_aplicaciones_y_sin_el_de_apple_en_cualquier_carpeta(self):
        marca = {self.f.CLAVE_PLIST_ANCLA: self.f.VERSION_ANCLA}
        self._bundle_falso(marca, self.EQUIPO, instalada=False)
        with mock.patch.dict(os.environ, {"HOME": rutas.H_CANONICO}):
            with self.assertRaisesRegex(self.f.ErrorAncla, "no está en Aplicaciones"):
                self.f._ancla_brida_propia("atestar", {})
        for identidad in ({"tipo": "adhoc", "valor": ""}, {"tipo": "proyecto", "valor": "a" * 40}):
            with self.subTest(identidad=identidad["tipo"]):
                self._bundle_falso(marca, identidad, instalada=False)
                _, _, entorno = self.f._brida_propia()
                self.assertEqual((entorno["HOME"], entorno["CFFIXED_USER_HOME"]), (rutas.H, rutas.H))

    def test_los_registros_de_una_brida_sin_certificado_no_son_los_de_una_firmada(self):
        """Una Brida ad hoc no puede dar de alta su clave en el registro que ancla la firmada, ni al revés."""
        nombres = (self.f.ESTADO, self.f.NONCES, self.f.SELLO, self.f.ESTADO_OPERADOR, self.f.AUDITORIA,
                   self.f.TRANSACCION_PENDIENTE)
        rutas_por_tipo = {}
        with mock.patch.object(rutas, "PRUEBA", ""), mock.patch.object(rutas, "_asegurar_raices", lambda: None):
            for tipo, identidad in (("equipo", self.EQUIPO), ("adhoc", {"tipo": "adhoc", "valor": ""}),
                                    ("proyecto", {"tipo": "proyecto", "valor": "a" * 40})):
                self._bundle_falso({}, identidad)
                rutas.firma_local.cache_clear()
                rutas_por_tipo[tipo] = {rutas.estado_firmas(n) for n in nombres}
                rutas_por_tipo["cursor-" + tipo] = {rutas.estado_firmas("cursor.key")}
        rutas.firma_local.cache_clear()
        self.assertFalse(rutas_por_tipo["equipo"] & rutas_por_tipo["adhoc"])
        self.assertEqual(rutas_por_tipo["proyecto"], rutas_por_tipo["adhoc"], "publicar con certificado propio conserva las claves")
        self.assertTrue(all(f"/{rutas.CARPETA_FIRMA_LOCAL}/" in r for r in rutas_por_tipo["adhoc"]))
        self.assertEqual(rutas_por_tipo["cursor-equipo"], rutas_por_tipo["cursor-adhoc"], "lo que no es de firmas no cambia")


if __name__ == "__main__":
    unittest.main()
