"""Lease con dueño y latido, pendiente drenado, reloj monótono y notificación sin sondeo.

Cada clase cubre un fallo conocido: contrato de `aplicado`, fsync del directorio sin silencio y
ResourceWarning de los subprocesos.
"""

from __future__ import annotations

import errno
import json
import os
import select
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import aprovision_disparador as ad  # noqa: E402
from gestor_modelos import rutas  # noqa: E402


class Falso:
    def __init__(self, resultado=None, fallo=None, al_llamar=None):
        self.llamadas, self.fallo, self.al_llamar = [], fallo, al_llamar
        self.resultado = resultado

    def __call__(self, *, aplicar):
        self.llamadas.append(aplicar)
        if self.al_llamar is not None:
            self.al_llamar()
        if self.fallo is not None:
            raise self.fallo
        # Por defecto se comporta como un reconciliador honesto: aplica solo lo que se le pide.
        return self.resultado or {"estado": "ok", "aplicado": aplicar, "resumen": {"aplicados": 1}}


class DiarioFalso:
    def __init__(self, fallo=None):
        self.notas, self.fallo = [], fallo

    def anotar(self, elemento, nuevo, *, motivo=None, datos=None):
        if self.fallo is not None:
            raise self.fallo
        self.notas.append((elemento, nuevo, motivo))


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="uap14a-r2-", dir=rutas.NVME_PRUEBAS)
        self.ruta = os.path.join(self.dir, "disparador.json")
        self.muro, self.mono = 1000.0, 1000.0

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def reloj(self):
        """Muro y monotónico independientes: la prueba mueve uno y comprueba el otro."""
        return lambda: (self.muro, self.mono)

    def avanzar(self, segundos):
        self.muro += segundos
        self.mono += segundos

    def corre(self, motivo="apertura", **kw):
        reloj = kw.pop("reloj", self.reloj())
        kw = {
            "ventana": "v1",
            "ocioso": True,
            "firmado": True,
            "reconciliar": Falso(),
            "diario": DiarioFalso(),
            "reloj": reloj,
            **kw,
        }
        return ad.disparar(self.ruta, motivo, **kw)

    def estado(self):
        return ad.estado(self.ruta)

    def sembrar(self, **campos):
        est, _ = ad._cargar(self.ruta)
        est.update(campos)
        ad._guardar(self.ruta, est, 0.0, 0.0)


class TestLease(Base):
    def test_fallo_del_journal_libera_el_lease(self):
        for i, fallo in enumerate((OSError("disco lleno"), RuntimeError("journal roto"))):
            salida = self.corre(ventana=f"j{i}", diario=DiarioFalso(fallo=fallo), reconciliar=Falso())
            self.assertEqual(salida["error"]["codigo"], "journal")
            self.assertIsNone(self.estado()["lease"], "el lease se libera aunque falle el journal")
            self.avanzar(100)
            self.assertEqual(self.corre(ventana=f"w{i}")["estado"], "ok", "el fallo no bloquea la siguiente pasada")
            self.avanzar(100)

    def test_baseexception_libera_el_lease(self):
        for i, exc in enumerate((KeyboardInterrupt(), SystemExit(1))):
            with self.assertRaises(type(exc)):
                self.corre(ventana=f"b{i}", reconciliar=Falso(fallo=exc))
            self.assertIsNone(self.estado()["lease"], "BaseException no puede dejar el lease tomado")
            self.avanzar(100)

    def test_el_lease_se_renueva_mientras_dura_la_pasada(self):
        inicial, renovado = {}, {}

        def lento(*, aplicar):
            inicial["hasta"] = (self.estado()["lease"] or {}).get("hasta")
            time.sleep(0.35)
            renovado["hasta"] = (self.estado()["lease"] or {}).get("hasta")
            return {"estado": "ok", "aplicado": aplicar}

        with mock.patch.object(ad, "LEASE_S", 0.2):
            self.corre(reconciliar=lento, reloj=None)
        self.assertGreater(renovado["hasta"], inicial["hasta"] + 0.05, "el latido extiende el lease")
        self.assertIsNone(self.estado()["lease"])

    def test_un_lease_ajeno_no_se_borra_ni_se_pisa(self):
        ajeno = {"clave": "ajena", "token": "otro", "pid": os.getpid(), "desde": 1.0, "hasta": 9e9, "fase": "x"}

        def secuestrar(*, aplicar):
            self.sembrar(lease=ajeno)
            return {"estado": "ok", "aplicado": aplicar}

        salida = self.corre(reconciliar=secuestrar)
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(self.estado()["lease"]["token"], "otro", "la liberación solo borra el lease propio")

    def test_lease_de_proceso_muerto_se_reclama(self):
        self.sembrar(lease={"clave": "x", "token": "t", "pid": 1, "desde": 900.0, "hasta": 1200.0, "fase": "x"})

        def muerto(pid, senal):
            raise ProcessLookupError

        with mock.patch.object(ad.os, "kill", muerto):
            self.assertEqual(self.corre()["estado"], "ok", "un lease de un pid inexistente no bloquea")
        self.assertIsNone(self.estado()["lease"])

    def test_lease_caducado_se_reclama(self):
        self.sembrar(lease={"clave": "x", "token": "t", "pid": os.getpid(), "desde": 1.0, "hasta": 2.0, "fase": "x"})
        self.avanzar(10_000)
        self.assertEqual(self.corre()["estado"], "ok")
        self.assertIsNone(self.estado()["lease"])


class TestPendiente(Base):
    def _pasada_larga(self):
        entrado, seguir = threading.Event(), threading.Event()

        def lento(*, aplicar):
            entrado.set()
            self.assertTrue(seguir.wait(5))
            return {"estado": "ok", "aplicado": aplicar}

        hilo = threading.Thread(target=lambda: self.corre(reconciliar=lento))
        hilo.start()
        self.assertTrue(entrado.wait(5))
        return hilo, seguir

    def test_evento_durante_la_pasada_se_ejecuta_al_terminar(self):
        hilo, seguir = self._pasada_larga()
        self.avanzar(1)
        ocupado = self.corre("area", ventana="v2", reconciliar=Falso())
        self.assertEqual((ocupado["estado"], ocupado["pendiente"]), ("ocupado", "area:v2:"))
        seguir.set()
        hilo.join(5)
        ultima = self.estado()["ultima"]
        self.assertEqual(ultima["clave"], "area:v2:", "el pendiente se drena")
        self.assertIsNone(self.estado()["pendiente"])

    def test_no_ocioso_pospone_y_el_pendiente_se_ejecuta(self):
        f = Falso()
        self.assertEqual(self.corre(ocioso=False, reconciliar=f)["estado"], "aplazado")
        self.avanzar(5)
        salida = self.corre(ocioso=True, reconciliar=f)
        self.assertEqual((salida["estado"], f.llamadas), ("ok", [True]))

    def test_evento_repetido_dos_ventanas_y_reintento_no_duplican(self):
        f = Falso()
        self.assertEqual(self.corre(reconciliar=f)["estado"], "ok")
        self.assertEqual(self.corre(reconciliar=f)["estado"], "duplicado")
        self.assertEqual(self.corre("area", ventana="v2", reconciliar=f)["estado"], "duplicado")
        self.avanzar(31)
        self.assertEqual(self.corre("reintento", ventana="v3", reconciliar=f)["estado"], "ok")
        self.assertEqual(self.corre("reintento", ventana="v3", reconciliar=f)["estado"], "duplicado")
        self.assertEqual(f.llamadas, [True, True])

    def test_lo_aplazado_no_cuenta_como_ejecutado(self):
        f = Falso()
        self.corre(ocioso=False, reconciliar=f)
        self.avanzar(5)
        self.assertEqual(self.corre(reconciliar=f)["estado"], "ok", "el aplazado no es un duplicado")
        self.assertEqual(f.llamadas, [True])

    def test_el_pendiente_prevalece_sobre_la_coalescencia(self):
        f = Falso()
        self.corre(ocioso=False, reconciliar=f)
        self.avanzar(1)
        self.assertEqual(self.corre(reconciliar=f)["estado"], "ok")
        self.assertEqual(self.estado()["ultima"]["clave"], "apertura:v1:")
        self.assertEqual(f.llamadas, [True])


class TestReloj(Base):
    def test_un_salto_de_pared_hacia_atras_no_bloquea(self):
        self.corre()
        self.muro -= 3600
        self.mono += 60
        self.assertEqual(self.corre(ventana="v1b")["estado"], "ok", "60 s de monotónico ganan al salto de pared")
        self.muro -= 3600
        self.mono += 120
        self.assertEqual(self.corre("area", ventana="v2")["estado"], "ok")

    def test_el_estado_no_queda_en_el_futuro_tras_un_salto(self):
        self.corre()
        self.muro -= 3600
        self.mono += 120
        self.corre(ventana="v3")
        self.assertLessEqual(
            self.estado()["ultima"]["fecha"],
            1000.0 + 120.0 + 1e-6,
            "la fecha efectiva no salta al futuro con el reloj de pared",
        )

    def test_ultima_en_el_futuro_no_cuenta_como_reciente(self):
        self.sembrar(
            ultima={
                "motivo": "apertura",
                "clave": "x",
                "fecha": 9e9,
                "aplicar": True,
                "estado": "ok",
                "error": None,
                "resumen": {},
                "pasadas": 1,
            }
        )
        self.assertEqual(self.corre()["estado"], "ok", "una fecha futura no puede bloquear la reconciliación")

    def test_un_lease_con_hasta_muy_lejos_por_salto_no_bloquea(self):
        self.sembrar(lease={"clave": "x", "token": "t", "pid": os.getpid(), "desde": 9e9, "hasta": 9e9, "fase": "x"})
        self.assertEqual(self.corre()["estado"], "ok")

    def test_la_coalescencia_se_mide_desde_el_final_de_la_pasada(self):
        def lento(*, aplicar):
            self.avanzar(40)
            return {"estado": "ok", "aplicado": aplicar}

        self.corre(reconciliar=lento)
        self.avanzar(5)
        self.assertEqual(self.corre("area", ventana="v2")["estado"], "duplicado", "5 s desde el final, no 45")


class TestContratos(Base):
    def test_firmado_y_ocioso_exigen_booleanos(self):
        for campo, valor in (("firmado", "false"), ("firmado", 1), ("ocioso", "true"), ("ocioso", None)):
            with self.assertRaises(ad.ErrorDisparador) as ctx:
                self.corre(**{campo: valor})
            self.assertEqual(ctx.exception.codigo, campo)

    def test_entradas_invalidas(self):
        for kw, codigo in (
            ({"ventana": " "}, "ventana"),
            ({"reconciliar": None}, "reconciliar"),
        ):
            with self.assertRaises(ad.ErrorDisparador) as ctx:
                self.corre(**kw)
            self.assertEqual(ctx.exception.codigo, codigo)
        with self.assertRaises(ad.ErrorDisparador) as ctx:
            self.corre("otro")
        self.assertEqual(ctx.exception.codigo, "motivo")

    def test_sin_firma_no_aplica(self):
        f = Falso()
        salida = self.corre(firmado=False, reconciliar=f)
        self.assertEqual((f.llamadas, salida["aplicado"]), ([False], False))
        self.assertFalse(self.estado()["ultima"]["aplicar"])

    def test_aplicado_exige_booleano_verdadero_para_lista(self):
        casos = (
            ({"estado": "ok", "aplicado": True}, "lista", None),
            ({"estado": "ok", "aplicado": False}, "preparada", None),
            ({"estado": "ok"}, "fallo_reparable", "contrato_incompleto"),
            ({"estado": "ok", "aplicado": "true"}, "fallo_reparable", "contrato_incompleto"),
        )
        for i, (resultado, final, codigo) in enumerate(casos):
            diario = DiarioFalso()
            salida = self.corre("area", ventana=f"c{i}", diario=diario, reconciliar=Falso(resultado))
            self.assertEqual(diario.notas[-1][1], final, resultado)
            self.assertEqual(salida["aplicado"], final == "lista", resultado)
            if codigo is None:
                self.assertEqual(salida["estado"], "ok", resultado)
            else:
                self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", codigo), resultado)
                self.assertFalse(self.estado()["ultima"]["aplicar"], "un contrato incompleto no deja aplicar=true")
            self.avanzar(100)

    def test_un_aplicado_inesperado_sin_firma_es_contrato(self):
        f = Falso({"estado": "ok", "aplicado": True})
        salida = self.corre(firmado=False, reconciliar=f)
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "contrato"))

    def test_cargar_no_comparte_el_diccionario_de_eventos(self):
        uno, _ = ad._cargar(os.path.join(self.dir, "nuevo.json"))
        uno["eventos"]["x"] = 1.0
        dos, _ = ad._cargar(os.path.join(self.dir, "nuevo.json"))
        self.assertEqual(dos["eventos"], {})

    def test_estado_corrupto_se_trata_como_vacio_e_informa(self):
        with open(self.ruta, "w", encoding="utf-8") as salida:
            salida.write('{"version": 1, "eventos": null, "lease": "basura"}')
        antes = self.estado()
        self.assertTrue(antes["corrupto"])
        self.assertEqual((antes["eventos"], antes["lease"]), ({}, None))
        self.assertEqual(self.corre()["estado"], "ok", "un estado corrupto no bloquea")
        self.assertFalse(self.estado()["corrupto"])

    def test_estado_corrupto_con_lease_valido_no_lo_da_por_libre(self):
        with open(self.ruta, "w", encoding="utf-8") as salida:
            salida.write(
                '{"version": 1, "eventos": null, "lease": {"clave": "ajena", "token": "otro",'
                ' "pid": %d, "desde": 999.0, "hasta": 1299.0, "fase": "x"}}' % os.getpid()
            )
        self.assertEqual(self.corre()["estado"], "ocupado")
        self.assertEqual(self.estado()["lease"]["token"], "otro")

    def test_el_fallo_no_expone_el_mensaje_del_reconciliador(self):
        salida = self.corre(reconciliar=Falso(fallo=RuntimeError("/privado/token=hf_abcdefgh12345678")))
        self.assertEqual(set(salida["error"]), {"codigo", "tipo"})
        self.assertNotIn("hf_", str(salida))
        self.assertEqual(self.estado()["ultima"]["error"], "reconciliacion")

    def test_respuesta_no_dict_es_fallo_reparable(self):
        salida = self.corre(reconciliar=lambda *, aplicar: "texto")
        self.assertEqual(salida["error"]["tipo"], "TypeError")
        self.assertEqual(salida["estado"], "error")

    def test_el_journal_final_distingue_aplicado_de_preparado(self):
        diario = DiarioFalso()
        self.corre(diario=diario)
        self.assertEqual([n[1] for n in diario.notas], ["planificada", "lista"])
        self.avanzar(100)
        preparado = DiarioFalso()
        self.corre(firmado=False, diario=preparado, reconciliar=Falso())
        self.assertEqual(preparado.notas[-1][1], "esperando_usuario")

    def test_sin_journal_se_falla_antes_de_tomar_el_lease(self):
        with mock.patch.object(ad, "Diario", side_effect=ImportError("falta el diario")):
            with self.assertRaises(ad.ErrorDisparador) as ctx:
                ad.disparar(self.ruta, "apertura", ventana="v1", ocioso=True, reconciliar=Falso(), firmado=False)
        self.assertEqual(ctx.exception.codigo, "journal")
        self.assertFalse(os.path.exists(self.ruta), "no se escribe estado si falta el journal")

    def test_la_escritura_sincroniza(self):
        with mock.patch.object(ad.os, "fsync", wraps=os.fsync) as fsync:
            self.corre()
        self.assertGreaterEqual(fsync.call_count, 2, "se sincronizan el estado y la señal")

    def test_fsync_del_directorio_con_eio_se_propaga(self):
        real = os.fsync

        def fsync_dir(descriptor):
            if stat.S_ISDIR(os.fstat(descriptor).st_mode):
                raise OSError(errno.EIO, "EIO simulado")
            return real(descriptor)

        with mock.patch.object(ad.os, "fsync", side_effect=fsync_dir):
            with self.assertRaises(OSError) as ctx:
                self.corre()
        self.assertEqual(ctx.exception.errno, errno.EIO)
        self.assertIsNone(self.estado()["lease"], "el lease propio se libera aunque falle la sincronización")

    def test_fsync_de_directorio_sin_soporte_se_tolera(self):
        real = os.fsync

        def sin_soporte(descriptor):
            if stat.S_ISDIR(os.fstat(descriptor).st_mode):
                raise OSError(errno.EINVAL, "sin fsync de directorio")
            return real(descriptor)

        with mock.patch.object(ad.os, "fsync", side_effect=sin_soporte):
            self.assertEqual(self.corre()["estado"], "ok")


class TestNotificacion(Base):
    def test_al_cambiar_recibe_cada_publicacion(self):
        vistas = []
        self.corre(al_cambiar=vistas.append)
        self.assertEqual(vistas[-1]["ultima"]["estado"], "ok")
        self.assertNotIn("ancla", vistas[-1], "el ancla es interna")

    def test_un_suscriptor_roto_no_tumba_la_pasada(self):
        def roto(_):
            raise RuntimeError("suscriptor roto")

        self.assertEqual(self.corre(al_cambiar=roto)["estado"], "ok")

    def test_kqueue_despierta_con_la_senal(self):
        senal = self.ruta + ".senal"
        os.close(os.open(senal, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600))
        cola, descriptor = select.kqueue(), os.open(senal, os.O_EVTONLY)
        try:
            cola.control(
                [
                    select.kevent(
                        descriptor, filter=select.KQ_FILTER_VNODE, flags=select.KQ_EV_ADD, fflags=select.KQ_NOTE_WRITE
                    )
                ],
                0,
                0,
            )
            self.corre()
            self.assertTrue(cola.control(None, 1, 5), "la señal debe despertar a kqueue")
        finally:
            os.close(descriptor)
            cola.close()

    def test_observar_despierta_con_cada_publicacion(self):
        self.corre()
        visto, tiempos = {}, []

        def esperar():
            t0 = time.time()
            visto["v"] = ad.observar(self.ruta, tiempo=10)
            tiempos.append(time.time() - t0)

        hilo = threading.Thread(target=esperar)
        hilo.start()
        time.sleep(0.5)
        self.avanzar(60)
        self.corre("area", ventana="v7", reconciliar=Falso())
        hilo.join(10)
        self.assertIsNotNone(visto.get("v"), "kqueue debe despertar sin sondeo")
        self.assertLess(tiempos[0], 5, "el observador no espera al sondeo periódico")
        self.assertEqual(self.estado()["ultima"]["clave"], "area:v7:", "el estado durable queda en la última pasada")

    def test_observar_expira_sin_cambio(self):
        self.corre()
        self.assertIsNone(ad.observar(self.ruta, tiempo=0.05))


class TestDiario(Base):
    def test_el_diario_usa_el_journal_de_uap01(self):
        import types

        from gestor_modelos import aprovision_journal as aj

        diario = ad.Diario("/x.jsonl")
        self.assertIs(diario.journal, aj)
        diario.journal = types.SimpleNamespace(registrar_cambio=mock.Mock(return_value={"secuencia": 2}))
        diario.anotar("x", "preparada", motivo="m")
        diario.journal.registrar_cambio.assert_called_once_with("/x.jsonl", "x", "preparada", motivo="m", datos={})

    def test_dos_escritores_del_diario_no_chocan_aunque_lean_a_la_vez(self):
        """Dos hilos llegan juntos a la lectura (barrera); con `de` leído fuera del cerrojo, el segundo
        escribiría una transición incoherente. Con `registrar_cambio` los dos cambios se anotan."""
        from gestor_modelos import aprovision_journal as aj

        ruta, elemento = self.ruta + ".journal.jsonl", "reconciliacion:area:v:"
        aj.registrar_cambio(ruta, elemento, "planificada")
        barrera, vistos, original = threading.Barrier(2, timeout=0.5), set(), aj._vista

        def vista(destino):
            if threading.get_ident() not in vistos:
                vistos.add(threading.get_ident())
                try:
                    barrera.wait()
                except threading.BrokenBarrierError:
                    pass
            return original(destino)

        errores = []

        def anotar(nuevo):
            try:
                ad.Diario(ruta).anotar(elemento, nuevo, motivo="evento")
            except Exception as error:  # noqa: BLE001 - la prueba informa cualquier fallo del hilo
                errores.append(error)

        hilos = [threading.Thread(target=anotar, args=(n,)) for n in ("preparada", "esperando_usuario")]
        with mock.patch.object(aj, "_vista", vista):
            for hilo in hilos:
                hilo.start()
            for hilo in hilos:
                hilo.join(20)
        self.assertEqual(errores, [])
        self.assertEqual([r["secuencia"] for r in aj.leer_journal(ruta)], [1, 2, 3])
        self.assertIn(aj.estado_vigente(ruta)[elemento]["estado"], ("preparada", "esperando_usuario"))


HIJO_KILL = """
import sys, time
from gestor_modelos import aprovision_disparador as ad
ruta, listo = sys.argv[1], sys.argv[2]
class Diario:
    def anotar(self, *a, **k): pass
def reconciliar(*, aplicar):
    open(listo, "w").close()
    time.sleep(60)
    return {"estado": "ok", "aplicado": aplicar}
ad.disparar(ruta, "apertura", ventana="k", ocioso=True, reconciliar=reconciliar, firmado=True, diario=Diario())
"""

HIJO_SOLAPE = """
import json, sys, time
from gestor_modelos import aprovision_disparador as ad
ruta, listo = sys.argv[1], sys.argv[2]
llamadas = []
class Diario:
    def anotar(self, *a, **k): pass
def reconciliar(*, aplicar):
    llamadas.append(aplicar)
    if len(llamadas) == 1:
        open(listo, "w").close()
        time.sleep(1.0)
    return {"estado": "ok", "aplicado": aplicar, "resumen": {"llamadas": len(llamadas)}}
salida = ad.disparar(ruta, "apertura", ventana="A", ocioso=True, reconciliar=reconciliar, firmado=True, diario=Diario())
print(json.dumps({"salida": salida, "llamadas": llamadas}))
"""


class TestProcesos(Base):
    """Reproducciones reales: kill -9 y dos procesos solapados."""

    def _hijo(self, cuerpo, *args):
        script = os.path.join(self.dir, "hijo.py")
        with open(script, "w", encoding="utf-8") as salida:
            salida.write(cuerpo)
        entorno = {**os.environ, "PYTHONPATH": LIB}
        return subprocess.Popen(
            [sys.executable, script, self.ruta, *args],
            env=entorno,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

    def _esperar(self, ruta):
        for _ in range(200):
            if os.path.exists(ruta):
                return True
            time.sleep(0.02)
        return False

    def test_kill_9_reclama_el_lease_al_instante(self):
        listo = os.path.join(self.dir, "listo")
        hijo = self._hijo(HIJO_KILL, listo)
        try:
            self.assertTrue(self._esperar(listo), "el hijo tomó el lease")
            self.assertEqual(self.estado()["lease"]["pid"], hijo.pid)
            hijo.kill()
            hijo.communicate(timeout=5)  # cierra stdout/stderr del subproceso
            self.assertEqual(self.corre(ventana="tras-kill")["estado"], "ok", "un pid muerto no bloquea")
            self.assertIsNone(self.estado()["lease"])
        finally:
            if hijo.returncode is None:
                hijo.kill()
                hijo.communicate(timeout=5)

    def test_dos_procesos_solapados_una_pasada_y_pendiente_drenado(self):
        listo = os.path.join(self.dir, "listo")
        hijo = self._hijo(HIJO_SOLAPE, listo)
        try:
            self.assertTrue(self._esperar(listo), "A está en la pasada")
            ocupado = ad.disparar(
                self.ruta, "area", ventana="B", ocioso=True, reconciliar=Falso(), firmado=True, diario=DiarioFalso()
            )
            self.assertEqual((ocupado["estado"], ocupado["pendiente"]), ("ocupado", "area:B:"))
            salida, errores = hijo.communicate(timeout=15)
            self.assertEqual(hijo.returncode, 0, errores)
            datos = json.loads(salida.strip().splitlines()[-1])
            self.assertEqual(len(datos["llamadas"]), 2, "A drena el pendiente de B")
            self.assertEqual(datos["salida"]["clave"], "area:B:")
            self.assertIsNone(self.estado()["pendiente"])
        finally:
            if hijo.returncode is None:
                hijo.kill()
                hijo.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()
