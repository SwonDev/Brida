"""Métricas en memoria (formato Prometheus) para la API local unificada."""
from __future__ import annotations

import threading


class Metricas:
    """Contadores en proceso con etiquetas de cardinalidad fija. No persiste nada."""

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self._rutas: dict[str, dict] = {}
        self._codigos: dict[tuple[str, str], int] = {}
        self._tokens = {"prompt": 0, "completion": 0}

    def registrar(
        self,
        ruta: str,
        codigo: int,
        duracion: float,
        ttft: float | None = None,
        prompt: int | None = None,
        completion: int | None = None,
        toks_por_s: float | None = None,
    ) -> None:
        with self.lock:
            cod = str(codigo)
            self._codigos[(ruta, cod)] = self._codigos.get((ruta, cod), 0) + 1
            est = self._rutas.setdefault(
                ruta,
                {
                    "peticiones": 0,
                    "duracion": 0.0,
                    "ttft": 0.0,
                    "ttft_n": 0,
                    "toks": 0.0,
                    "toks_n": 0,
                },
            )
            est["peticiones"] += 1
            est["duracion"] += max(0.0, duracion)
            if ttft is not None:
                est["ttft"] += max(0.0, ttft)
                est["ttft_n"] += 1
            if toks_por_s is not None:
                est["toks"] += toks_por_s
                est["toks_n"] += 1
            if prompt:
                self._tokens["prompt"] += int(prompt)
            if completion:
                self._tokens["completion"] += int(completion)

    def prometheus(self) -> str:
        with self.lock:
            out = [
                "# HELP unificada_requests_total Peticiones recibidas, por ruta y código.",
                "# TYPE unificada_requests_total counter",
            ]
            for ruta, cod in sorted(self._codigos):
                out.append(
                    f'unificada_requests_total{{ruta="{ruta}",codigo="{cod}"}} '
                    f"{self._codigos[(ruta, cod)]}"
                )
            out += [
                "# HELP unificada_request_duration_seconds Segundos de duración, por ruta.",
                "# TYPE unificada_request_duration_seconds summary",
            ]
            for ruta, est in sorted(self._rutas.items()):
                out.append(
                    f'unificada_request_duration_seconds_count{{ruta="{ruta}"}} {est["peticiones"]}'
                )
                out.append(
                    f'unificada_request_duration_seconds_sum{{ruta="{ruta}"}} {est["duracion"]:.6f}'
                )
            out += [
                "# HELP unificada_ttft_seconds Latencia hasta el primer token (segundos), por ruta.",
                "# TYPE unificada_ttft_seconds summary",
            ]
            for ruta, est in sorted(self._rutas.items()):
                out.append(f'unificada_ttft_seconds_count{{ruta="{ruta}"}} {est["ttft_n"]}')
                out.append(f'unificada_ttft_seconds_sum{{ruta="{ruta}"}} {est["ttft"]:.6f}')
            out += [
                "# HELP unificada_tok_per_s Tokens por segundo estimados, por ruta.",
                "# TYPE unificada_tok_per_s summary",
            ]
            for ruta, est in sorted(self._rutas.items()):
                out.append(f'unificada_tok_per_s_count{{ruta="{ruta}"}} {est["toks_n"]}')
                out.append(f'unificada_tok_per_s_sum{{ruta="{ruta}"}} {est["toks"]:.3f}')
            out += [
                "# HELP unificada_tokens_total Tokens procesados (prompt y completion).",
                "# TYPE unificada_tokens_total counter",
                f'unificada_tokens_total{{tipo="prompt"}} {self._tokens["prompt"]}',
                f'unificada_tokens_total{{tipo="completion"}} {self._tokens["completion"]}',
            ]
        return "\n".join(out) + "\n"
