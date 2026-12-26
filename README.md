# ShockEmu para PS5

Juega a tu PS5 o PS4 con **teclado y ratón** desde tu Mac, con la app oficial [PS Remote Play](https://remoteplay.dl.playstation.net/remoteplay/lang/es/index.html) de Sony.

ShockEmu crea un mando DualShock 4 virtual y convierte tus teclas y tu ratón en botones y sticks. No hace falta conectar ningún mando.

![PS Remote Play abierto con ShockEmu](assets/remote-play.png)

## Requisitos

- Un Mac Intel o Apple Silicon con macOS 12 o posterior.
- PS Remote Play instalado en `/Applications`.
- Las herramientas de línea de comandos de Apple. Incluyen todo lo necesario, también Python 3:

```bash
xcode-select --install
```

- Una PS5 o PS4 con el uso a distancia activado. En PS5 está en **Ajustes > Sistema > Uso a distancia**.

No hay que desactivar la protección del sistema (SIP).

## Guía de uso

### 1. Descarga ShockEmu

```bash
git clone https://github.com/gabom88/ShockEmu_PS5.git
```

```bash
cd ShockEmu_PS5
```

### 2. Ábrelo con un mapa de teclas

Cierra PS Remote Play si está abierto y ejecuta:

```bash
python3 shockemu.py eldenring.se
```

Verás algo así:

```
Preparando una copia de PS Remote Play 9.5.1...
Listo. Durante la partida, Option+M o F8 captura y suelta el ratón.
```

La primera vez tarda un poco más, porque prepara una copia de PS Remote Play. Abre siempre el juego con este comando: si abres la app original, el teclado y el ratón no funcionarán.

### 3. Conéctate a tu consola

Pulsa **Iniciar sesión**, entra con tu cuenta de PlayStation y elige tu consola. Es posible que tengas que iniciar sesión aunque ya lo hubieras hecho en la app original.

### 4. Juega

El teclado funciona en cuanto se abre la ventana del juego. Para usar el ratón, primero hay que capturarlo:

| Tecla | Acción |
| --- | --- |
| `Option` + `M` o `F8` | Capturar o soltar el ratón |
| `Cmd` | Soltar el ratón y todas las teclas |

Al cambiar de ventana también se suelta todo. En los MacBook con Touch Bar, `Option` + `M` es lo más cómodo.

## Mapas de teclas incluidos

| Archivo | Para |
| --- | --- |
| `eldenring.se` | Elden Ring, con ratón |
| `nomanssky.se` | No Man's Sky, con ratón |
| `only_keyboard.se` | Cualquier juego, solo con teclado |

Controles de `eldenring.se`:

| Tecla | Botón | | Tecla | Botón |
| --- | --- | --- | --- | --- |
| `W` `A` `S` `D` | Stick izquierdo | | Ratón | Stick derecho |
| `Espacio` | ✕ | | Clic izquierdo | R1 |
| `Shift` izquierdo | ○ | | Clic derecho | R2 |
| `J` | □ | | `L` | L1 |
| `I` | △ | | `K` | L2 |
| `C` | L3 | | `V` | R3 |
| Flechas | Cruceta | | `P` | Botón PS |
| `T` | Panel táctil | | | |

## Crea tu propio mapa

Copia un archivo `.se` y edítalo con cualquier editor de texto. Cada línea tiene la forma `tecla = botón`, y lo que va después de `#` es un comentario:

```
w = leftY-          # Stick izquierdo hacia arriba
space = X
leftMouse = R2
wheelUp = dpadUp
```

Comprueba que no tiene errores:

```bash
python3 shockemu.py --comprobar mi_mapa.se
```

**Teclas:** `a`–`z`, `0`–`9`, `f1`–`f12` (salvo `f8`), `space`, `enter`, `tab`, `delete`, `escape`, `up`, `down`, `left`, `right`, `shift`, `rightShift`, `control`, `rightControl`, `option`, `rightOption`, `backtick`, `minus`, `equal`, `leftBracket`, `rightBracket`, `backslash`, `semicolon`, `quote`, `comma`, `period`, `slash`.

Se refieren a la posición de la tecla en un teclado de Estados Unidos. En uno español, algunos signos están en otro sitio; por ejemplo, `semicolon` es la `Ñ`.

**Ratón:** `leftMouse`, `rightMouse`, `middleMouse`, `mouse4`, `mouse5`, `wheelUp`, `wheelDown`.

**Botones:** `X`, `O`, `square`, `triangle`, `L1`, `L2`, `L3`, `R1`, `R2`, `R3`, `dpadUp`, `dpadDown`, `dpadLeft`, `dpadRight`, `options`, `share`, `touchpad`, `PS`.

**Sticks:** `leftX-`, `leftX+`, `leftY-`, `leftY+`, `rightX-`, `rightX+`, `rightY-`, `rightY+`. En vertical, `-` es hacia arriba.

### Ajustes del ratón

| Opción | Normal | Qué hace |
| --- | --- | --- |
| `mouseLook.stick` | `right` | Stick que mueve el ratón: `right` o `left` |
| `mouseLook.sensitivity` | `1` | Velocidad de la cámara |
| `mouseLook.sensitivityX`, `mouseLook.sensitivityY` | | Velocidad horizontal y vertical por separado |
| `mouseLook.invertY` | `no` | `yes` invierte arriba y abajo |
| `mouseLook.deadZone` | `0.12` | Súbelo si los movimientos pequeños no se notan |
| `mouseLook.curve` | `0.8` | Menos de 1 da más respuesta a los movimientos lentos |
| `mouseLook.smoothing` | `0.1` | De `0` (inmediato) a `0.9` (muy suave) |

Sube también al máximo la sensibilidad de la cámara en los ajustes del juego: un stick tiene una velocidad de giro máxima que el ratón no puede superar.

## Problemas frecuentes

- **El teclado no responde.** Comprueba que abriste la app con `shockemu.py` y que la ventana del juego está delante.
- **El ratón no mueve la cámara.** Pulsa `Option` + `M`.
- **«PS Remote Play ya está abierto».** Ciérralo con `Cmd` + `Q` y repite el comando.
- **macOS pide permiso para acceder a datos de otras apps.** Es la copia, que usa los mismos datos que la app original. Acéptalo.
- **Dejó de funcionar tras actualizar PS Remote Play.** ShockEmu vuelve a preparar la copia por sí solo, pero Sony puede haber cambiado algo por dentro. Mira los mensajes con:

```bash
log show --last 5m --predicate 'eventMessage CONTAINS "[ShockEmu]"'
```

## Cómo funciona

La firma de Sony impide añadir nada a su app. Por eso `shockemu.py` hace una copia en `~/Library/Application Support/ShockEmu`, le añade el mando virtual (`shockemu.m`) y la firma en tu Mac con los mismos permisos. La app original no se modifica.

Para desinstalarlo, borra esa carpeta y la de este proyecto.

## Limitaciones

- La consola ve un DualShock 4: no hay vibración, gatillos adaptativos, giroscopio ni gestos del panel táctil.
- El micrófono y el sonido dependen de PS Remote Play.
- Es un proyecto no oficial, sin relación con Sony. Algunos juegos en línea no permiten usar teclado y ratón de esta forma.

## Estado

Probado con PS Remote Play 9.5.1 en un Mac Intel con macOS 26: la app abre, reconoce el mando virtual y recibe bien el teclado y el ratón. Falta probarlo en una partida con una consola real.

## Créditos

Basado en [ShockEmu](https://github.com/daeken/ShockEmu), de daeken, con los cambios de [willoftw](https://github.com/willoftw) y [bji219](https://github.com/bji219/ShockEmu_PS5).
