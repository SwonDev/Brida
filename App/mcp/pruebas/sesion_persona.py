"""Pasa peticiones de una persona por la sesión de verdad del Asistente y mide si acierta, cuánto da y cuánto tarda.

    python3 -m pruebas.sesion_persona --url http://127.0.0.1:8790/v1 --modelo <id> --omp <binario> [--bun <carpeta>]
        --app <ejecutable de la app> [--ambiguas] [--solo 3,21] [--registro salida.jsonl]

El banco de elección (`eleccion.py`) simula la sesión: enseña las herramientas de un área en cuanto se abre y contesta él. Aquí
es todo lo de la app: el mismo omp, con los mismos argumentos y la misma carpeta aislada, la misma orden de calentar el modelo
antes del primer mensaje, el servidor de herramientas real y la firma de la persona. Solo son inventados el Mac que hay detrás
(`mac_persona.py`) y la carpeta personal, que es de usar y tirar. Ningún motor, descarga ni modelo de este Mac cambia.

Cada petición va en una conversación nueva. Lo que pide permiso se aprueba cuando acaba el turno, y la app manda entonces el
mismo mensaje que manda de verdad.
"""

import argparse
import json
import os
import queue
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from statistics import median
from typing import Any, NamedTuple

from brida_mcp.sesion_omp import argv_sesion, entorno_sesion, preparar_agente, servidor_brida

from .ayudas import HERRAMIENTAS_SWIFT, comando_con_clave
from .firma_prueba import firmar_decision, nuevo_par
from .eleccion import SOLO_MIRAN
from .medir_respuesta import Espia
from .peticiones_persona import AMBIGUAS, PETICIONES, Hecho, Peticion
from .test_sesion_omp import SesionRpc

RAIZ_PAQUETE = Path(__file__).resolve().parent.parent
PREFIJO = "mcp__brida_"
SEGUIMIENTO = "Confirmado en Brida: repite la acción pendiente para completarla."
FIRMA_ACCION = {"algoritmo": "es256", "fecha": "2026-12-24T10:00:00Z", "nonce": "n1", "valor": "firma"}
MAX_PERMISOS = 3
PLAZO_S = 600


class Resultado(NamedTuple):
    frase: str
    area: str
    bien: bool
    falta: str
    pasos: tuple[str, ...]
    errores: int
    navego: tuple[str, ...]
    sin_acabar: int
    primera_s: float | None
    total_s: float
    respuesta: str


class Persona:
    """La app y quien la usa: su carpeta, la sesión de omp y los permisos que da."""

    def __init__(self, opciones: argparse.Namespace, carpeta: Path) -> None:
        self.carpeta, self.casa = carpeta, carpeta / "casa"
        self.datos, self.hechos, self.abiertos = carpeta / "asistente", carpeta / "hechos.jsonl", carpeta / "abiertos.txt"
        ordenes, marcas, agente = carpeta / "bin", carpeta / "agente" / "marcas", carpeta / "agente"
        for una in (self.casa / "Library" / "Preferences", ordenes, marcas):
            una.mkdir(parents=True)
        self._guion(ordenes / "open", f'echo "$1" >> "{self.abiertos}"')
        # `brida-app` se busca junto a `modelos-control`; la app busca el suyo en su propia carpeta.
        de_la_app = opciones.app.parent / "backend" / "bin" / "modelos-control"
        if not de_la_app.exists():
            de_la_app.parent.mkdir(parents=True, exist_ok=True)
            self._guion(de_la_app, f'cd "{RAIZ_PAQUETE}"\nexec "{sys.executable}" -B -m pruebas.mac_ordenes "$@"')
        self._guion(ordenes / "brida-app", f'exec "{opciones.app}" --orden "$@" 2>/dev/null')
        self._secreto, self._publica = nuevo_par()
        self._entorno = {"HOME": str(self.casa), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "PYTHONDONTWRITEBYTECODE": "1",
                         "BRIDA_IDIOMA_ORDEN": "es", "BRIDA_ASISTENTE_DIR": str(self.datos), "BRIDA_ABRIR": str(ordenes / "open"),
                         "BRIDA_MODELOS_CONTROL": str(ordenes / "modelos-control"), "BRIDA_MAC_HECHOS": str(self.hechos),
                         "BRIDA_MAC_DOBLE": "1" if opciones.ambiguas else "0", "BRIDA_MARCAS_SESION": str(marcas), "BRIDA_CLAVE_PUBLICA_APP": self._publica.hex()}
        servidor = servidor_brida(sys.executable, RAIZ_PAQUETE, self._entorno)
        servidor["args"] = ["-B", "-c", "from pruebas.mac_persona import servir; raise SystemExit(servir())"]
        self.espia = Espia(opciones.url, opciones.peticiones and opciones.peticiones / carpeta.name)
        preparar_agente(agente, servidor=servidor, url_modelo=self.espia.url, modelo=opciones.modelo,
                        contexto=opciones.contexto, vision=True, razona=True)
        self._sin_preguntar = {h["nombre"]: h for h in json.loads(HERRAMIENTAS_SWIFT.read_text(encoding="utf-8"))["herramientas"]
                               if not h["pide_aprobacion"] or h["pregunta_segun_el_efecto"]}
        self.sesion = SesionRpc(argv_sesion(opciones.omp, str(agente), f"brida/{opciones.modelo}"),
                                entorno_sesion({**os.environ, "HOME": str(self.casa)}, agente_dir=agente,
                                               carpeta_omp=carpeta / "omp", dir_bun=opciones.bun))
        self.marcos: list[dict] = []
        self.rechazadas: list[str] = []
        # De fábrica los sonidos vienen apagados, y una de las peticiones es quitarlos.
        subprocess.run([ordenes / "brida-app", "preferencias", "cambiar", "--json-stdin"], env=self._entorno, check=True, timeout=30,
                       input=b'{"preferencia": "sonidos", "valor": "si"}', stdout=subprocess.DEVNULL)
        self._preparar()

    @staticmethod
    def _guion(ruta: Path, orden: str) -> None:
        ruta.write_text(f"#!/bin/sh\n{orden}\n", encoding="utf-8")
        ruta.chmod(0o755)

    def _preparar(self) -> None:
        """Lo que hace la app al abrir el Asistente: esperar las herramientas y calentar el modelo (`TransporteSesionHarness`)."""
        self.sesion.enviar({"type": "set_event_filter", "events": None, "messageUpdates": "delta"})
        limite = time.monotonic() + 30
        while not any(h["name"].startswith(PREFIJO) for m in self.sesion.estado()
                      for h in (m.get("data") or {}).get("dumpTools") or []):
            if time.monotonic() > limite:
                raise RuntimeError("omp no registró las herramientas de Brida")
            time.sleep(0.1)
        self.sesion.enviar({"type": "prompt", "message": "."})
        self._marco(lambda m: (m.get("assistantMessageEvent") or {}).get("type") in ("text_delta", "thinking_delta")
                    or m.get("type") in ("tool_execution_start", "agent_end"))
        self.sesion.enviar({"type": "abort"})
        if not self._acaba(self.marcos[-1]):
            self._marco(self._acaba)
        self.sesion.enviar({"type": "new_session"})
        self.marcos.clear()

    @staticmethod
    def _acaba(marco: dict) -> bool:
        return marco.get("type") == "agent_end" and marco.get("isTerminal", True)

    def _marco(self, hasta, cada=lambda _m: None) -> None:
        limite = time.monotonic() + PLAZO_S
        while True:
            try:
                marco = self.sesion._cola.get(timeout=max(limite - time.monotonic(), 0.01))
            except queue.Empty:
                raise RuntimeError(f"sin respuesta en {PLAZO_S} s") from None
            if marco is None:
                raise RuntimeError("omp terminó a mitad: " + "".join(self.sesion._errores)[-300:])
            self.marcos.append(marco)
            cada(marco)
            if hasta(marco):
                return

    def pedir(self, frase: str, acepta: frozenset[str] | None = None) -> tuple[str, float | None, float]:
        """Manda la petición y da los permisos que haga falta; con `acepta`, solo los de esas herramientas, y rechaza los demás.
        Devuelve la última respuesta y sus tiempos."""
        empieza, primera, textos = time.monotonic(), None, [""]
        esperan: dict[str, dict] = {}

        def cada(marco: dict) -> None:
            nonlocal primera
            evento = marco.get("assistantMessageEvent") or {}
            if evento.get("type") == "text_delta" and evento.get("delta"):
                primera = primera or time.monotonic() - empieza
                textos[-1] += evento["delta"]
            elif marco.get("type") == "tool_execution_end":
                resultado = leido(marco)
                confirmacion = resultado.get("confirmacion") or {}
                if resultado.get("estado") == "ejecutada":
                    esperan.clear()
                elif "impacto" in confirmacion:
                    esperan.clear()
                    if self._automatica(confirmacion):
                        self._decidir(confirmacion)
                    else:
                        esperan[confirmacion["id"]] = confirmacion

        mensaje = frase
        for _ in range(MAX_PERMISOS + 1):
            self.sesion.enviar({"type": "prompt", "message": mensaje})
            self._marco(self._acaba, cada)
            if not esperan:
                break
            aceptadas = [c for c in esperan.values() if acepta is None or c["herramienta"] in acepta]
            for confirmacion in aceptadas:
                self._decidir(confirmacion)
            self.rechazadas += [c["herramienta"] for c in esperan.values() if c not in aceptadas]
            esperan.clear()
            if not aceptadas:
                break
            textos.append("")
            mensaje = SEGUIMIENTO
        return "\n".join(t for t in textos if t), primera, time.monotonic() - empieza

    def _automatica(self, confirmacion: dict) -> bool:
        """Lo que la app firma sin enseñar una tarjeta (`ConfirmadorAccionAsistente.esAutomatica`)."""
        firma, herramienta = confirmacion.get("firma"), self._sin_preguntar.get(confirmacion["herramienta"])
        return (bool(firma) and herramienta is not None and not confirmacion.get("por_lo_leido")
                and firma["accion"] in herramienta["firma"]
                and (not herramienta["pregunta_segun_el_efecto"] or "argumentos" in confirmacion))

    def _decidir(self, confirmacion: dict) -> None:
        firma = firmar_decision(self._secreto, confirmacion["id"], "aprobada", confirmacion["herramienta"],
                                confirmacion["huella"], confirmacion["expira_ms"]).hex()
        if confirmacion.get("firma"):
            firma += "\n" + json.dumps(FIRMA_ACCION)
        hecho = subprocess.run(comando_con_clave(self._publica, "confirmar", confirmacion["id"], "aprobar"), input=firma,
                               cwd=RAIZ_PAQUETE, env=self._entorno, capture_output=True, text=True, timeout=30)
        if hecho.returncode:
            print("la decisión no se admitió:", hecho.stderr.strip(), file=sys.stderr)

    def cerrar(self) -> None:
        self.sesion.cerrar()
        self.espia.cerrar()


def leido(marco: dict) -> dict:
    """El JSON que devolvió la herramienta. Sin él —omp no la encontró o rechazó sus datos—, el texto que dio."""
    texto = "\n".join(p.get("text", "") for p in (marco.get("result") or {}).get("content") or [])
    try:
        datos = json.loads(texto.removeprefix("Error: "))
    except ValueError:
        return {"motivo": texto}
    return datos if isinstance(datos, dict) else {"motivo": texto}


def llano(texto: str) -> str:
    return "".join(c for c in unicodedata.normalize("NFD", texto.lower()) if unicodedata.category(c) != "Mn")


def _cumple(hecho: dict, pedido: Hecho) -> bool:
    return hecho["operacion"] in pedido.operaciones and all(
        vale(hecho["valores"].get(campo)) if callable(vale) else hecho["valores"].get(campo) == vale
        for campo, vale in pedido.valores.items())


def juzgar(peticion: Peticion, hechos: list[dict], abiertos: list[str], respuesta: str) -> str:
    """Qué le falta o le sobra para haber hecho lo pedido; vacío si está bien."""
    faltas = [f"no hizo {'/'.join(pedido.operaciones)}" for pedido in peticion.hace if not any(_cumple(h, pedido) for h in hechos)]
    faltas += [f"no dijo «{dicho}»" for dicho in peticion.dice if not re.search(dicho, llano(respuesta))]
    faltas += [f"no abrió {enlace}" for enlace in peticion.abre if enlace not in abiertos]
    de_mas = [h["operacion"] for h in hechos if h["operacion"] not in SOLO_MIRAN | set(peticion.tambien)
              and not any(_cumple(h, pedido) for pedido in peticion.hace)]
    faltas += [f"hizo de más {operacion}" for operacion in de_mas]
    faltas += [f"repitió {operacion}" for operacion, n in Counter(h["operacion"] for h in hechos).items()
               if n > 1 and operacion not in {*de_mas, *SOLO_MIRAN}]
    return "; ".join(faltas) or ("" if respuesta.strip() else "no contestó nada")


def pasar(opciones: argparse.Namespace, numero: int, peticion: Peticion) -> Resultado:
    carpeta = Path(tempfile.mkdtemp(prefix=f"{numero:02}-", dir=opciones.temporal))
    persona = None
    try:
        persona = Persona(opciones, carpeta)
        acepta = frozenset(o for hecho in peticion.hace for o in hecho.operaciones) if opciones.ambiguas else None
        respuesta, primera, total = persona.pedir(peticion.frase, acepta)
        lineas = lambda ruta: ruta.read_text(encoding="utf-8").splitlines() if ruta.exists() else []
        hechos, abiertos = [json.loads(linea) for linea in lineas(persona.hechos)], lineas(persona.abiertos)
        empezados = [m for m in persona.marcos if m.get("type") == "tool_execution_start"]
        acabados = [m for m in persona.marcos if m.get("type") == "tool_execution_end"]
        if opciones.peticiones:
            (opciones.peticiones / carpeta.name).mkdir(parents=True, exist_ok=True)
            (opciones.peticiones / carpeta.name / "marcos.jsonl").write_text(
                "".join(json.dumps(m, ensure_ascii=False) + "\n" for m in persona.marcos), encoding="utf-8")
        falta = juzgar(peticion, hechos, abiertos, respuesta or ("Pide permiso" if persona.rechazadas else ""))
        if persona.rechazadas:
            respuesta += f" [la persona rechazó: {', '.join(persona.rechazadas)}]"
        return Resultado(peticion.frase, peticion.area, not falta, falta,
                         tuple(m["toolName"].removeprefix(PREFIJO) for m in empezados),
                         sum(leido(m).get("estado") not in ("ejecutada", "pendiente_confirmacion") for m in acabados),
                         tuple(a for a in abiertos if a not in peticion.abre + peticion.puede_abrir),
                         len({m["toolCallId"] for m in empezados} - {m["toolCallId"] for m in acabados}),
                         primera, total, respuesta)
    except RuntimeError as fallo:
        return Resultado(peticion.frase, peticion.area, False, str(fallo), (), 0, (), 0, None, 0.0, "")
    finally:
        if persona:
            persona.cerrar()
        shutil.rmtree(carpeta, ignore_errors=True)


def informe(resultados: list[Resultado]) -> str:
    primeras = [r.primera_s for r in resultados if r.primera_s is not None]
    return (f"bien {sum(r.bien for r in resultados)}/{len(resultados)} · pasos {median(len(r.pasos) for r in resultados):g} de "
            f"mediana y {max(len(r.pasos) for r in resultados)} como mucho · con errores {sum(r.errores > 0 for r in resultados)} "
            f"({sum(r.errores for r in resultados)}) · navegación no pedida {sum(bool(r.navego) for r in resultados)} · "
            f"pasos sin acabar {sum(r.sin_acabar for r in resultados)} · primera palabra {median(primeras or [0]):.1f} s · "
            f"entera {median(r.total_s for r in resultados):.1f} s")


def main() -> int:
    analizador = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    analizador.add_argument("--url", required=True, help="raíz de la API de OpenAI del modelo, acabada en /v1")
    analizador.add_argument("--modelo", required=True)
    analizador.add_argument("--omp", required=True)
    analizador.add_argument("--bun", help="carpeta donde está bun, si ese omp lo necesita")
    analizador.add_argument("--app", type=Path, required=True, help="copia del ejecutable de la app, con sus recursos, en una "
                            "carpeta aparte: a su lado se escribe un `modelos-control` de mentira")
    analizador.add_argument("--contexto", type=int, default=262_144)
    analizador.add_argument("--a-la-vez", type=int, default=1, help="conversaciones simultáneas; los tiempos solo valen con una")
    analizador.add_argument("--ambiguas", action="store_true", help="las que pueden ser más de una cosa, con dos de cada en el Mac")
    analizador.add_argument("--solo", help="números de las peticiones, desde el 1")
    analizador.add_argument("--registro", type=Path, help="JSONL con cada resultado; si ya existe, sigue donde quedó")
    analizador.add_argument("--peticiones", type=Path, help="carpeta donde guardar lo que se manda al modelo y los marcos de omp")
    analizador.add_argument("--temporal", default="/private/tmp", help="donde se crean las carpetas de usar y tirar")
    opciones = analizador.parse_args()

    peticiones = AMBIGUAS if opciones.ambiguas else PETICIONES
    solo = {int(n) for n in opciones.solo.split(",")} if opciones.solo else set(range(1, len(peticiones) + 1))
    guardados = opciones.registro.read_text(encoding="utf-8").splitlines() if opciones.registro and opciones.registro.exists() else []
    hechos = {r["frase"]: Resultado(**r) for r in map(json.loads, guardados)}
    turno = threading.Lock()

    def una(numero: int) -> Resultado:
        peticion = peticiones[numero - 1]
        uno = hechos.get(peticion.frase) or pasar(opciones, numero, peticion)
        with turno:
            if opciones.registro and peticion.frase not in hechos:
                with opciones.registro.open("a", encoding="utf-8") as registro:
                    registro.write(json.dumps(uno._asdict(), ensure_ascii=False) + "\n")
            print(f"{'✓' if uno.bien else '✗'} {numero:2} {uno.total_s:5.1f} s  «{uno.frase}» "
                  f"{' → '.join(uno.pasos) or 'sin herramientas'}{f'  [{uno.errores} con error]' if uno.errores else ''}"
                  f"{f'  NAVEGÓ {uno.navego}' if uno.navego else ''}{f'  ✗ {uno.falta}' if uno.falta else ''}", flush=True)
        return uno

    with ThreadPoolExecutor(opciones.a_la_vez) as hilos:
        resultados = list(hilos.map(una, sorted(solo)))
    print(informe(resultados))
    return 0


if __name__ == "__main__":
    sys.exit(main())
