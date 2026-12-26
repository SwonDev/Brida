"""Lo que se puede hacer con cada nodo del grafo de un modelo: cambiar de motor, actualizar, reintentar y ver sus archivos."""
from __future__ import annotations

import time
from unittest import mock

from gestor_modelos import (actualizaciones, alta, artefactos, bibliotecas, catalogo_operaciones, estado, generaciones, grafo,
                            instalar_motor, inventario_almacenamientos, mejoras_modelo, motores)
from gestor_modelos.pruebas import test_grafo_hechos as base
from gestor_modelos.pruebas import _parches_motores as parches_motores

REPO, SHA = base.REPO, base.SHA


class GrafoAccionesTests(base.FuentesGrafo):
    def setUp(self):
        super().setUp()
        self.bloqueos = {}
        self.sin_respuesta = set()
        self._parche(parches_motores.parchear(motores, "instalado", side_effect=lambda motor: motor == "llamacpp"))
        self._parche(parches_motores.parchear(motores, "sin_respuesta", side_effect=lambda motor: motor in self.sin_respuesta))
        self._parche(mock.patch.object(estado, "causas_bloqueo", side_effect=lambda: self.bloqueos))

    def test_cada_motor_dice_si_es_el_que_usa_si_esta_instalado_y_a_cuanto_va(self):
        self.medidas = {"modelo-a": {"llamacpp": {"benchmark": {"tok_s_mediana": 42.5}},
                                     "omlx": {"uso-real-derivado": {"tok_s_mediana": 9}}}}
        self.bloqueos = {"omlx": ("fabricante", "bloqueado hasta una corrección")}
        por_motor = {r["nodo"]["id"]: r["datos"] for r in self.relaciones("modelo:modelo-a", "motor_compatible")}
        self.assertEqual(por_motor, {
            "motor:llamacpp": {"elegido": True, "instalado": True, "tok_s": 42.5},
            "motor:omlx": {"elegido": False, "instalado": False, "instalable": False,
                           "bloqueo": "bloqueado hasta una corrección", "causa_bloqueo": "fabricante"}})
        # Desde el motor se ve lo mismo, con el modelo al otro lado.
        vuelta = next(r for r in self.relaciones("motor:llamacpp", "motor_compatible")
                      if r["nodo"]["id"] == "modelo:modelo-a")
        self.assertEqual((vuelta["sentido"], vuelta["datos"]["elegido"]), ("entrante", True))

    def test_manda_el_motor_que_eligio_la_persona(self):
        elegido = {**base.CATALOGO, "modelo-a": {**base.CATALOGO["modelo-a"], "motor_elegido": "omlx"}}
        with mock.patch.object(base.estado_sistema, "_catalogo", return_value=elegido):
            por_motor = {r["nodo"]["id"]: r["datos"]["elegido"]
                         for r in self.relaciones("modelo:modelo-a", "motor_compatible")}
        self.assertEqual(por_motor, {"motor:llamacpp": False, "motor:omlx": True})

    def _motores(self):
        return {r["nodo"]["id"]: r["datos"] for r in self.relaciones("modelo:modelo-a", "motor_compatible")}

    def test_solo_se_ofrece_instalar_lo_que_brida_puede_instalar(self):
        for gestion, instalable in (("registro", True), ("conocido", False), ("servicio", False), ("actualizador", False)):
            registro = {"llamacpp": {"nombre": "llama.cpp"}, "omlx": {"nombre": "oMLX", "gestion": gestion}}
            with parches_motores.parchear(motores, "registro", return_value=registro):
                self.assertEqual(self._motores()["motor:omlx"]["instalable"], instalable, gestion)
        self.assertNotIn("instalable", self._motores()["motor:llamacpp"], "ya está instalado")

    def test_ofrecer_instalar_y_proponerlo_son_la_misma_regla(self):
        # Todo el registro real: lo que el mapa no ofrece es justo lo que `propuesta` rechaza por no tener de dónde.
        real = base.REGISTRO_REAL
        with (parches_motores.parchear(motores, "registro", return_value=real),
              parches_motores.parchear(motores, "instalado", return_value=False),
              mock.patch.object(instalar_motor, "_propuesta_mantenedor", return_value={"error": None}),
              parches_motores.parchear(motores, "exigir_herramientas_apple", side_effect=motores.SinMotor("hasta aquí"))):
            for ident, entrada in real.items():
                error = (instalar_motor.propuesta(ident, explicita=True)["error"] or {}).get("mensaje")
                self.assertEqual(instalar_motor.via(ident, entrada) is None,
                                 error == "motor no instalable desde el registro", ident)
        self.assertIsNone(instalar_motor.via("strata", real["strata"]))
        self.assertIsNotNone(instalar_motor.via("omlx", real["omlx"]))

    def test_un_disco_que_no_responde_no_es_un_motor_sin_instalar(self):
        self.sin_respuesta = {"omlx"}
        self.bloqueos = {"omlx": ("sin_respuesta", "no disponible: su almacenamiento no responde")}
        self.assertEqual(self._motores()["motor:omlx"], {
            "elegido": False, "bloqueo": "no disponible: su almacenamiento no responde", "causa_bloqueo": "sin_respuesta"})

    def test_el_motor_que_responde_es_el_que_dice_su_programa(self):
        self.assertNotIn("en_uso", self._motores()["motor:llamacpp"], "sin el modelo en marcha no se afirma")
        self.salud = {8001: {"modelo": "modelo-a", "motor": "omlx", "motor_causa": "motor_no_arranca"},
                      8002: {"modelo": "modelo-b", "motor": "splash"}}
        estado_motores = self._motores()
        self.assertEqual({m: (d["elegido"], d["en_uso"], d.get("causa_respaldo")) for m, d in estado_motores.items()},
                         {"motor:llamacpp": (True, False, None), "motor:omlx": (False, True, "motor_no_arranca")})
        # Un respaldo que el catálogo no declara también se ve.
        self.salud = {8001: {"modelo": "modelo-a", "motor": "splash", "motor_causa": "motor_no_cabe"}}
        self.assertTrue(self._motores()["motor:splash"]["en_uso"])

    def _con_version_nueva(self, **cambios):
        self.comprobado(**{"estado": "actualizacion",
                           "disponible": {"revision": "b" * 40, "fecha": "2026-12-20T10:00:00Z"}, **cambios})
        return [r["nodo"] for r in self.relaciones("modelo:modelo-a", "mejora") if r["estado"] == "verificado"]

    def test_una_version_nueva_es_una_mejora_que_se_aplica(self):
        nodo, = self._con_version_nueva()
        self.assertEqual((nodo["id"], nodo["datos"], nodo["accion"]),
                         ("mejora:actualizacion:modelo-a", {"clase": "actualizacion", "fecha": "2026-12-20T10:00:00Z"},
                          {"tipo": "actualizar"}))
        # La que Brida no puede aplicar lleva a su repositorio, no a un botón que fallaría.
        nodo, = self._con_version_nueva(aplicable=False)
        self.assertEqual(nodo["accion"], {"tipo": "ficha_hf", "repo": REPO})
        self.assertEqual(self._con_version_nueva(estado="al_dia", disponible=None), [])

    def test_la_version_ya_instalada_deja_de_ofrecerse_sin_esperar_a_otra_comprobacion(self):
        self.assertEqual(self._con_version_nueva(revision="c" * 40, disponible={"revision": SHA}), [])
        self.assertEqual(self._mejora(), ("ninguno", None, None), "recién actualizado, no le falta nada")

    def test_no_se_ofrece_actualizar_un_modelo_sin_sus_archivos(self):
        self.disco = ("ausente", "faltan los pesos")
        self.assertEqual(self._con_version_nueva(), [])
        self.assertEqual(self._mejora(), ("desconocido", "ausente", {"tipo": "ficha_hf", "repo": REPO}))

    def _mejora(self):
        r, = self.relaciones("modelo:modelo-a", "mejora")
        return r["estado"], r["nodo"]["datos"].get("motivo"), r["nodo"].get("accion")

    def test_solo_una_comprobacion_reciente_y_buena_dice_que_no_le_falta_nada(self):
        comprobar = {"tipo": "comprobar"}
        self.assertEqual(self._mejora(), ("desconocido", "nunca", comprobar), "sin caché")
        acciones = {"sin_origen": {"tipo": "buscar_origen"}, "ausente": {"tipo": "ficha_hf", "repo": REPO}}
        for quedo in set(actualizaciones.ESTADOS) - {"al_dia", "actualizacion"}:
            self.comprobado(quedo)
            self.assertEqual(self._mejora(), ("desconocido", quedo, acciones.get(quedo, comprobar)))
            self.assertIn("mejora", self.consultar("modelo:modelo-a")["sin_dato"], quedo)
        self.comprobado("algo_nuevo")
        self.assertEqual(self._mejora(), ("desconocido", "error", comprobar), "un estado que no se conoce no es «al día»")
        self.comprobado()
        self.assertEqual(self._mejora(), ("ninguno", None, None))
        self.comprobado(ts=time.time() - actualizaciones.VIGENCIA_S - 1)
        self.assertEqual(self._mejora(), ("desconocido", "caducada", comprobar))
        self.comprobado(ts=time.time() + 3600)
        self.assertEqual(self._mejora(), ("desconocido", "caducada", comprobar), "una fecha futura no es reciente")
        self.comprobado(revision="c" * 40)
        self.assertEqual(self._mejora(), ("desconocido", "otra_version", comprobar))
        self.disco = ("desconocido", "el almacenamiento de datos no responde")
        self.comprobado()
        self.assertEqual(self._mejora(), ("desconocido", "desconocido", comprobar), "estaba bien y ahora el disco no responde")

    def test_el_asistente_tambien_sabe_por_que_no_se_pudo_comprobar(self):
        self.comprobado("error")
        cortas = grafo.consultar({"version_contrato": 1, "id": "modelo:modelo-a", "solo_conocidas": True})["relaciones"]
        self.assertEqual([(r["tipo"], r["nodo"]["datos"]["motivo"]) for r in cortas if r["estado"] == "desconocido"],
                         [("mejora", "error")])

    def _fallos_de_actualizacion(self, *resultados):
        self.entradas = [{"id": f"trabajo:{n}", "fecha": f"2026-12-0{n} 10:00:00", "tipo": "actualizacion_modelo",
                          "titulo": "Actualización", "objeto": "modelo-a", "resultado": r}
                         for n, r in enumerate(resultados, 1)]

    def test_una_actualizacion_fallida_solo_se_repite_si_hay_version_que_aplicar(self):
        def acciones():
            return [r["nodo"].get("accion") for r in self.relaciones("modelo:modelo-a", "incidencia")]
        self._fallos_de_actualizacion("fallido", "completado", "fallido")
        self._con_version_nueva()
        self.assertEqual(acciones(), [None, {"tipo": "actualizar"}])
        self._con_version_nueva(aplicable=False)
        self.assertEqual(acciones(), [None, None])
        for quedo in ("al_dia", "error", "retirado", "requiere_cuenta"):
            self.comprobado(quedo)
            self.assertEqual(acciones(), [None, None], quedo)

    def _mejora_b(self, **cambios):
        """El nodo del borrador del segundo modelo, con llama.cpp y lo que se cambie en su ficha."""
        catalogo = {**self.catalogo, "modelo-b": {**self.catalogo["modelo-b"], "motor": "llamacpp", **cambios}}
        with mock.patch.object(base.estado_sistema, "_catalogo", return_value=catalogo):
            return [r["nodo"] for r in self.relaciones("modelo:modelo-b", "mejora") if r["estado"] == "verificado"]

    def test_lo_que_esta_en_el_disco_se_activa_y_lo_activado_dice_su_efecto_y_se_quita(self):
        nodo, = self._mejora_b()
        self.assertEqual((nodo["datos"], nodo["accion"]),
                         ({"clase": "borrador", "archivo": "draft-b.gguf", "en_disco": True},
                          {"tipo": "cambiar_mejora", "clase": "borrador", "activar": True}))
        mejoras_modelo._anotar("modelo-b", "borrador", activa=True, ruta=self.borrador, motor="llamacpp",
                               desde=1_600_000_000, medido=1_700_000_000, antes_tok_s=40.0, ahora_tok_s=72.5)
        nodo, = self._mejora_b(draft_gguf=self.borrador)
        self.assertEqual(nodo["accion"], {"tipo": "cambiar_mejora", "clase": "borrador", "activar": False})
        self.assertEqual({k: nodo["datos"][k] for k in ("aplicada", "antes_tok_s", "ahora_tok_s")},
                         {"aplicada": True, "antes_tok_s": 40.0, "ahora_tok_s": 72.5})
        self.assertIn("2023-11-1", nodo["datos"]["fecha"], "la de las cifras, no la de activarla")
        # Si alguien la quitó por su cuenta, vuelve a ofrecerse; si la puso por su cuenta, no hay nada que decir.
        self.assertEqual(self._mejora_b()[0]["datos"].get("aplicada"), None)
        mejoras_modelo._anotar("modelo-b", "borrador", activa=False)
        self.assertEqual(self._mejora_b(draft_gguf=self.borrador), [])

    def test_con_lo_que_falta_ya_activado_no_queda_nada_por_hacer_si_se_ha_comprobado(self):
        mejoras_modelo._anotar("modelo-a", "borrador", activa=True, ruta=self.borrador, motor="llamacpp")
        con_borrador = {**self.catalogo, "modelo-a": {**self.catalogo["modelo-a"], "draft_gguf": self.borrador}}
        with mock.patch.object(base.estado_sistema, "_catalogo", return_value=con_borrador):
            def estados():
                return sorted(r["estado"] for r in self.relaciones("modelo:modelo-a", "mejora"))
            self.assertEqual(estados(), ["desconocido", "verificado"])
            self.comprobado()
            self.assertEqual(estados(), ["ninguno", "verificado"])

    def test_un_motor_que_ve_sin_proyector_aparte_no_necesita_ninguno(self):
        self.comprobado(local={"mejoras": [{"clase": "vision", "archivo": "mmproj-F16.gguf", "bytes": 900}]})
        ve = {**self.catalogo, "modelo-a": {**self.catalogo["modelo-a"], "motor_elegido": "omlx", "vision": True}}
        with mock.patch.object(base.estado_sistema, "_catalogo", return_value=ve):
            self.assertEqual([r["estado"] for r in self.relaciones("modelo:modelo-a", "mejora")], ["ninguno"])

    def test_la_que_espera_a_probarse_se_puede_dejar_para_otro_dia(self):
        alta.guardar_pendiente("modelo-b", {"tipo": "mejora", "clase": "borrador", "ruta": self.borrador})
        nodo, = self._mejora_b()
        self.assertEqual((nodo["datos"], nodo["accion"]["activar"]), ({"clase": "borrador", "en_espera": True}, False))

    def test_un_fallo_dice_si_sigue_pendiente(self):
        self._fallos_de_actualizacion("fallido", "completado", "fallido")
        pendientes = {r["nodo"]["id"]: r["nodo"]["datos"]["resuelta"]
                      for r in self.relaciones("modelo:modelo-a", "incidencia")}
        self.assertEqual(pendientes, {"incidencia:trabajo:1": True, "incidencia:trabajo:3": False})

    def test_los_archivos_se_pueden_abrir_y_el_disco_lleva_su_nombre(self):
        archivos = [{"nombre": "m.gguf", "revision": SHA, "bytes": 9, "rol": "principal"},
                    {"nombre": "mmproj.gguf", "revision": SHA, "bytes": 1, "rol": "mmproj"}]
        inventario = {"almacenamientos": [{"id": "uuid-1", "nombre": "Externo"}],
                      "modelos": {"modelo-a": {"almacenamiento": "uuid-1"}}}
        with (mock.patch.object(artefactos, "locales_hf", return_value=archivos),
              mock.patch.object(inventario_almacenamientos, "recoger", return_value=inventario),
              mock.patch.object(bibliotecas, "snapshot", return_value="/hub/snap")):
            nodos = {r["nodo"]["id"]: r["nodo"] for r in self.consultar("modelo:modelo-a")["relaciones"]}
        self.assertEqual(nodos[f"archivo:{REPO}@{SHA}/m.gguf"]["accion"],
                         {"tipo": "mostrar_archivo", "ruta": "/hub/snap/m.gguf"})
        self.assertEqual(nodos[f"extra:{REPO}@{SHA}/mmproj.gguf"]["accion"]["ruta"], "/hub/snap/mmproj.gguf")
        self.assertEqual(nodos["almacenamiento:uuid-1"]["etiqueta"], "Externo")

    def test_un_archivo_que_ya_declara_el_catalogo_recibe_su_tamano_y_su_accion(self):
        declarado = {"modelo-a": {**base.CATALOGO["modelo-a"], "modelo_hf": REPO, "revision": SHA, "archivos": ["m.gguf"]}}
        archivos = [{"nombre": "m.gguf", "revision": SHA, "bytes": 9, "rol": "principal"}]
        with (mock.patch.object(base.estado_sistema, "_catalogo", return_value=declarado),
              mock.patch.object(artefactos, "locales_hf", return_value=archivos),
              mock.patch.object(bibliotecas, "snapshot", return_value="/hub/snap")):
            archivo, = self.relaciones("modelo:modelo-a", "archivo")
        self.assertEqual((archivo["nodo"]["bytes"], archivo["nodo"]["accion"]["ruta"]), (9, "/hub/snap/m.gguf"))

    def test_lo_que_lleva_a_hacer_algo_va_antes_que_los_archivos(self):
        archivos = [{"nombre": f"{n}.gguf", "revision": SHA, "bytes": 9, "rol": "principal"} for n in range(24)]
        with mock.patch.object(artefactos, "locales_hf", return_value=archivos):
            tipos = list(dict.fromkeys(r["tipo"] for r in self.consultar("modelo:modelo-a")["relaciones"]))
        self.assertEqual(tipos[:3], ["motor_compatible", "mejora", "harness"])
        self.assertEqual(tipos[-2:], ["archivo", "revision"])

    def test_cada_generacion_dice_cuando_se_hizo(self):
        trabajos = {"elementos": [{"job_id": "abc123", "tipo": "imagen", "creada": "2026-12-21T16:30:05+0100"}]}
        with mock.patch.object(generaciones, "listar", return_value=trabajos):
            generacion, = self.relaciones("modelo:modelo-a", "generacion")
        self.assertEqual(generacion["nodo"]["datos"], {"fecha": "2026-12-21 16:30:05"})

    def test_lo_que_no_se_sabe_se_nombra_aunque_se_pidan_solo_las_conocidas(self):
        todas = self.consultar("modelo:modelo-b")
        cortas = grafo.consultar({"version_contrato": 1, "id": "modelo:modelo-b", "solo_conocidas": True})
        self.assertEqual(cortas["sin_dato"], todas["sin_dato"])
        self.assertTrue({"harness", "medida", "ajuste", "hallazgo"} <= set(cortas["sin_dato"]))
        self.assertNotIn("motor_compatible", cortas["sin_dato"])
        # De las que faltan, solo quedan las que dicen por qué.
        self.assertEqual([r["tipo"] for r in cortas["relaciones"] if r["estado"] == "desconocido"], ["mejora"])

    def test_el_asistente_recibe_lo_mismo_y_lo_trata_como_privado_y_ajeno(self):
        operacion = next(o for o in catalogo_operaciones.catalogo_a_json()["operaciones"] if o["id"] == "relaciones_ver")
        vista = operacion["execution"]["view"]
        self.assertTrue(operacion["private"] and vista["foreign"])
        self.assertTrue({"datos.elegido", "datos.instalable", "datos.en_uso", "nodo.datos.motivo", "nodo.datos.tok_s", "nodo.datos.clase", "nodo.datos.resuelta",
                         "nodo.datos.texto"} <= set(vista["fields"].values()))
        self.assertEqual(vista["data"]["sin_dato"], "sin_dato")
