#!/bin/bash

brida_exigir_apple_silicon() {
    local arquitectura="${1:-}"
    local sysctl_arm64="${2:-}"
    if [ -z "$sysctl_arm64" ]; then
        sysctl_arm64="$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)"
    fi
    if [ "$sysctl_arm64" = "1" ]; then
        return 0
    fi
    if [ -z "$arquitectura" ]; then
        arquitectura="$(/usr/bin/uname -m)"
    fi
    if [ "$arquitectura" = "arm64" ]; then
        return 0
    fi
    echo "Brida necesita un Mac con Apple Silicon (M1 o posterior). No se instaló nada." >&2
    return 1
}
