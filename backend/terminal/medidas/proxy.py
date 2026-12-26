"""Se pone entre OMP y el gestor de modelos y apunta cada petición: qué se manda, cuántas fichas y cuánto tarda.

python3 -I proxy.py PUERTO REGISTRO.jsonl [DESTINO]
"""

import hashlib
import http.client
import http.server
import json
import sys
import threading
import time

PUERTO, REGISTRO = int(sys.argv[1]), sys.argv[2]
DESTINO = sys.argv[3] if len(sys.argv) > 3 else "127.0.0.1:8790"
cerrojo = threading.Lock()


def huella(valor):
    return hashlib.sha256(json.dumps(valor, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:12]


def resumen(cuerpo):
    """Lo que cuenta para las fichas y la caché, por partes, para poder decir cuál cambia."""
    mensajes = cuerpo.get("messages", [])
    sistema = [m for m in mensajes if m.get("role") in ("system", "developer")]
    return {
        "modelo": cuerpo.get("model"),
        "sistema": huella(sistema),
        "sistema_letras": len(json.dumps(sistema, ensure_ascii=False)),
        "herramientas": huella(cuerpo.get("tools", [])),
        "cuantas_herramientas": len(cuerpo.get("tools", [])),
        "mensajes": len(mensajes),
        "resto": huella({k: v for k, v in cuerpo.items() if k not in ("messages", "tools")}),
        "bytes": len(json.dumps(cuerpo, ensure_ascii=False).encode()),
    }


class Puente(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def reenviar(self, metodo):
        crudo = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        empieza = time.time()
        salida = http.client.HTTPConnection(DESTINO, timeout=600)
        cabeceras = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "accept-encoding", "content-length")}
        salida.request(metodo, self.path, crudo or None, cabeceras)
        respuesta = salida.getresponse()
        self.send_response(respuesta.status)
        self.send_header("Content-Type", respuesta.getheader("Content-Type", "application/json"))
        self.send_header("Connection", "close")
        self.end_headers()
        primero, uso, trozos = None, None, []
        while linea := respuesta.readline():
            if primero is None and linea.strip():
                primero = time.time() - empieza
            self.wfile.write(linea)
            self.wfile.flush()
            trozos.append(linea)
        self.close_connection = True
        for linea in trozos:
            texto = linea.decode(errors="replace").removeprefix("data: ").strip()
            if '"usage"' in texto:
                try:
                    uso = json.loads(texto).get("usage") or uso
                except ValueError:
                    pass
        if not crudo:
            return
        cuerpo = json.loads(crudo)
        fila = {"cuando": empieza, "ruta": self.path, **resumen(cuerpo), "uso": uso, "primer_trozo_s": round(primero or 0, 3),
                "total_s": round(time.time() - empieza, 3)}
        with cerrojo, open(REGISTRO, "a", encoding="utf-8") as registro:
            registro.write(json.dumps(fila, ensure_ascii=False) + "\n")
        with cerrojo, open(REGISTRO + f".{int(empieza * 1000)}.json", "w", encoding="utf-8") as entero:
            json.dump(cuerpo, entero, ensure_ascii=False, indent=1)

    def do_POST(self):
        self.reenviar("POST")

    def do_GET(self):
        self.reenviar("GET")


http.server.ThreadingHTTPServer(("127.0.0.1", PUERTO), Puente).serve_forever()
