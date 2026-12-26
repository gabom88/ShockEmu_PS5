#!/usr/bin/env python3
"""ShockEmu: juega con teclado y ratón en PS Remote Play para Mac.

Prepara una copia de PS Remote Play con el mando virtual y la abre con el mapa de teclas elegido.
La app original no se modifica.
"""

from __future__ import annotations

import argparse
import hashlib
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
OFFICIAL_APP = Path("/Applications/RemotePlay.app")
SUPPORT = Path.home() / "Library/Application Support/ShockEmu"
BUNDLE_ID = "com.playstation.RemotePlay"

# El orden debe coincidir con el enum OUT_* de shockemu.m
OUTPUTS = (
    "dpadUp dpadLeft dpadRight dpadDown X O square triangle PS touchpad options share "
    "L1 L2 L3 R1 R2 R3 leftX- leftX+ leftY- leftY+ rightX- rightX+ rightY- rightY+"
).split()

# Códigos de tecla de macOS (posición física en un teclado de EE. UU.)
KEYS = dict(zip("abcdefghijklmnopqrstuvwxyz", (
    0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6)))
KEYS |= dict(zip("0123456789", (29, 18, 19, 20, 21, 23, 22, 26, 28, 25)))
KEYS |= dict(zip((f"f{n}" for n in range(1, 13)), (122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111)))
KEYS |= dict(
    space=49, enter=36, tab=48, delete=51, escape=53, backtick=50, comma=43, period=47, slash=44,
    backslash=42, minus=27, equal=24, semicolon=41, quote=39, leftBracket=33, rightBracket=30,
    up=126, down=125, left=123, right=124,
    shift=56, rightShift=60, control=59, rightControl=62, option=58, rightOption=61,
)

# Debe coincidir con el enum IN_* de shockemu.m
MOUSE = dict(leftMouse=256, rightMouse=257, middleMouse=258, mouse4=259, mouse5=260, wheelUp=261, wheelDown=262)
INPUTS = KEYS | MOUSE

RESERVED = {"f8": "captura el ratón"}


class ConfigError(Exception):
    pass


def _number(name: str, value: str, low: float, high: float) -> float:
    try:
        number = float(value)
    except ValueError:
        raise ConfigError(f"{name}: «{value}» no es un número") from None
    if not low <= number <= high:
        raise ConfigError(f"{name}: debe estar entre {low:g} y {high:g}")
    return number


def _look(options: dict[str, str]) -> str:
    known = {"type", "stick", "sensitivity", "sensitivityX", "sensitivityY", "invertY", "deadZone",
             "curve", "smoothing", "multX", "multY", "decay"}
    if unknown := options.keys() - known:
        raise ConfigError(f"opción desconocida: mouseLook.{sorted(unknown)[0]}")
    stick = options.get("stick", "right")
    if stick not in ("left", "right"):
        raise ConfigError("mouseLook.stick debe ser left o right")
    invert = options.get("invertY", "no").lower()
    if invert not in ("yes", "no"):
        raise ConfigError("mouseLook.invertY debe ser yes o no")

    base = _number("mouseLook.sensitivity", options.get("sensitivity", "1"), 0.05, 20)
    sens_x = _number("mouseLook.sensitivityX", options.get("sensitivityX", str(base)), 0.05, 20)
    sens_y = _number("mouseLook.sensitivityY", options.get("sensitivityY", str(base)), 0.05, 20)
    # Formato antiguo: multY = -1 era el sentido normal. «type» y «decay» ya no hacen falta.
    sens_x *= _number("mouseLook.multX", options.get("multX", "1"), -20, 20)
    sens_y *= -_number("mouseLook.multY", options.get("multY", "-1"), -20, 20)
    if invert == "yes":
        sens_y = -sens_y
    dead_zone = _number("mouseLook.deadZone", options.get("deadZone", "0.12"), 0, 0.5)
    curve = _number("mouseLook.curve", options.get("curve", "0.8"), 0.3, 3)
    smoothing = _number("mouseLook.smoothing", options.get("smoothing", "0.1"), 0, 0.9)
    return f"look,{int(stick == 'left')},{sens_x:g},{sens_y:g},{dead_zone:g},{curve:g},{smoothing:g}"


def compile_config(text: str) -> str:
    """Convierte un archivo .se en el texto que entiende el plugin."""
    entries: list[str] = []
    look: dict[str, str] = {}
    seen: set[str] = set()
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        try:
            name, equals, value = (part.strip() for part in line.partition("="))
            if not equals or not name or not value:
                raise ConfigError("se esperaba «tecla = botón»")
            if name in seen:
                raise ConfigError(f"«{name}» está repetida")
            seen.add(name)
            if name.startswith("mouseLook."):
                look[name.removeprefix("mouseLook.")] = value
            elif name in RESERVED:
                raise ConfigError(f"«{name}» está reservada: {RESERVED[name]}")
            elif name not in INPUTS:
                raise ConfigError(f"tecla desconocida: «{name}»")
            elif value not in OUTPUTS:
                raise ConfigError(f"botón desconocido: «{value}»")
            else:
                entries.append(f"map,{INPUTS[name]},{OUTPUTS.index(value)}")
        except ConfigError as error:
            raise ConfigError(f"línea {number}: {error}") from None
    if look:
        entries.append(_look(look))
    if not entries:
        raise ConfigError("el archivo no asigna ninguna tecla")
    return ";".join(entries)


def run(*command: str | Path) -> bytes:
    result = subprocess.run([str(part) for part in command], capture_output=True)
    if result.returncode:
        detail = result.stderr.decode(errors="replace").strip()
        raise RuntimeError(f"falló «{Path(command[0]).name}»: {detail}")
    return result.stdout


def app_info(app: Path) -> dict:
    with open(app / "Contents/Info.plist", "rb") as file:
        return plistlib.load(file)


def prepare(official: Path) -> tuple[Path, Path]:
    """Devuelve la copia de Remote Play y el plugin, y los crea solo si algo ha cambiado."""
    info = app_info(official)
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise RuntimeError(f"{official} no es PS Remote Play")
    source = HERE / "shockemu.m"
    executable = official / "Contents/MacOS" / info["CFBundleExecutable"]
    fingerprint = hashlib.sha256(source.read_bytes() + executable.read_bytes()).hexdigest()

    app = SUPPORT / "RemotePlay.app"
    plugin = app / "Contents/Frameworks/libshockemu.dylib"
    stamp = SUPPORT / "version.txt"
    if plugin.exists() and stamp.exists() and stamp.read_text() == fingerprint:
        return app, plugin

    print(f"Preparando una copia de PS Remote Play {info['CFBundleShortVersionString']}...")
    SUPPORT.mkdir(parents=True, exist_ok=True)
    stamp.unlink(missing_ok=True)
    if app.exists():
        shutil.rmtree(app)
    run("/usr/bin/ditto", official, app)
    run("/usr/bin/clang", "-dynamiclib", "-O2", "-Wall", "-fno-objc-arc", "-arch", "x86_64", "-arch", "arm64",
        "-mmacosx-version-min=12.0", "-framework", "AppKit", "-framework", "IOKit", source, "-o", plugin)
    run("/usr/bin/codesign", "--force", "--sign", "-", plugin)

    # La firma de Sony impide cargar el plugin. Se firma la copia en este Mac con los mismos permisos.
    entitlements = SUPPORT / "permisos.plist"
    entitlements.write_bytes(run("/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", official))
    run("/usr/bin/codesign", "--force", "--sign", "-", "--entitlements", entitlements, app)
    run("/usr/bin/codesign", "--verify", app)
    stamp.write_text(fingerprint)
    return app, plugin


def is_running() -> bool:
    return subprocess.run(["/usr/bin/pgrep", "-x", "RemotePlay"], capture_output=True).returncode == 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Juega con teclado y ratón en PS Remote Play.")
    parser.add_argument("mapa", type=Path, help="archivo .se con las teclas, por ejemplo eldenring.se")
    parser.add_argument("--app", type=Path, default=OFFICIAL_APP, help="ruta de PS Remote Play")
    parser.add_argument("--comprobar", action="store_true", help="solo revisa el mapa de teclas")
    args = parser.parse_args()

    try:
        config = compile_config(args.mapa.read_text(encoding="utf-8"))
    except OSError as error:
        print(f"No se pudo leer {args.mapa}: {error.strerror}", file=sys.stderr)
        return 1
    except ConfigError as error:
        print(f"{args.mapa}: {error}", file=sys.stderr)
        return 1
    if args.comprobar:
        print(f"{args.mapa}: correcto")
        return 0

    if sys.platform != "darwin":
        print("ShockEmu solo funciona en macOS.", file=sys.stderr)
        return 1
    if not args.app.exists():
        print(f"No se encontró {args.app}. Instala PS Remote Play desde la web de PlayStation.", file=sys.stderr)
        return 1
    if subprocess.run(["/usr/bin/xcode-select", "-p"], capture_output=True).returncode:
        print("Faltan las herramientas de Apple. Instálalas con: xcode-select --install", file=sys.stderr)
        return 1
    if is_running():
        print("PS Remote Play ya está abierto. Ciérralo y vuelve a intentarlo.", file=sys.stderr)
        return 1

    try:
        app, plugin = prepare(args.app)
        run("/usr/bin/open", "-n", "-a", app, "--env", f"DYLD_INSERT_LIBRARIES={plugin}",
            "--env", f"SHOCKEMU_CONFIG={config}")
    except (RuntimeError, OSError) as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1
    print("Listo. Durante la partida, Option+M o F8 captura y suelta el ratón.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
