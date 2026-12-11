# Uso de Claude: widget flotante para Windows

Un panel chico, siempre visible, que muestra cuánto te queda de los límites de tu plan de Claude:
la sesión de 5 horas, el límite semanal y los límites por modelo. Así no hay que entrar a
Configuración → Uso cada vez.

- Barra, porcentaje y hora de reinicio de cada límite.
- Verde, amarillo (60 % usado) o rojo (85 % usado).
- Modo compacto de una sola línea (doble clic).
- Sigue el uso de toda la cuenta cada 30 segundos, incluido lo gastado en otros equipos, en el
  celular o en el chat.
- Lo que hacés con Claude Code en esta PC se suma al instante. Los valores calculados se marcan
  con «≈».

> **Proyecto personal, no oficial.** No es un producto de Anthropic ni está afiliado a Anthropic.
> «Claude» es una marca de Anthropic. Usa un servicio interno no documentado, así que puede dejar
> de funcionar en cualquier momento; usalo bajo tu propia responsabilidad y respetando los términos
> de tu plan.

## Requisitos

- Windows 10 u 11.
- [PowerShell 7](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows) (`pwsh`).
- [Claude Code](https://claude.com/claude-code) instalado y con la sesión iniciada con una cuenta de
  plan Pro, Max o Team.

## Cómo usarlo

1. Descargá o cloná esta carpeta.
2. Si todavía no lo hiciste, iniciá sesión en Claude Code desde una terminal:

   ```powershell
   claude auth login
   ```

3. Abrí `Iniciar widget.cmd` con doble clic. El widget aparece abajo a la derecha.

Si bajaste el ZIP en vez de clonar, puede que Windows bloquee los scripts descargados. Se
desbloquean una sola vez, desde PowerShell y parado en la carpeta:

```powershell
Get-ChildItem -Recurse | Unblock-File
```

## Manejo

| Acción | Qué hace |
| --- | --- |
| Arrastrar | Mueve el widget (recuerda la posición) |
| Doble clic | Cambia entre el modo normal y el compacto |
| Clic derecho | Abre el menú de opciones |

Desde el menú se puede actualizar al instante (si la consulta exacta se hizo hace menos de 2
minutos, actualiza con una sonda), elegir cada cuánto se actualiza, mostrar lo usado o
lo que queda, mostrar decimales, elegir cada cuánto se sigue toda la cuenta, dejarlo siempre
encima, iniciarlo con Windows, crear un acceso directo en el Escritorio (con ícono propio) y salir.
**Acerca de…** abre una ventana que resume cómo funciona, qué tan al día está, cuánto gasta la
sonda y los datos de ese momento (última consulta, última sonda, sondas hechas).

Para verlo con números de ejemplo, sin iniciar sesión:

```powershell
& ".\Iniciar widget.cmd" -Demo
```

## De dónde salen los datos

El widget lee el inicio de sesión que Claude Code guarda en `~/.claude/.credentials.json` y
consulta el mismo servicio que usa el comando `/usage` de Claude Code. El token solo se envía a
Anthropic; no pasa por ningún otro servidor. Cuando el token vence, el widget lo renueva y lo
guarda en ese mismo archivo, igual que haría Claude Code.

Ese servicio es interno y no está documentado, así que una actualización de Anthropic puede hacer
que el widget deje de funcionar o muestre datos incompletos.

## Cómo se mantiene al día

Anthropic lleva un contador de uso por cuenta, y es lo único que sabe lo que gastaste en todos
lados (otros equipos, el celular, el chat). Tiene dos problemas: el servicio de uso no se deja
consultar seguido, y el contador va atrasado (medido: una respuesta tarda entre 2 y 5 minutos en
figurar, también en la página de uso de Claude). El widget combina tres fuentes:

1. **Consulta de uso**, cada 3 minutos. Da el valor exacto, con decimales, de todos los límites.
2. **Sonda de toda la cuenta**, cada 30 segundos. Cada respuesta de Claude trae el estado de los
   límites de la cuenta, y Claude Code lo informa. El widget le pide a Claude Code una respuesta de
   una palabra al modelo más liviano y lee ese estado: sesión de 5 horas y semanal, redondeados al
   entero. Como es un pedido normal, no se bloquea por frecuencia.
3. **Cálculo local**, cada 5 segundos. Claude Code anota en `~/.claude/projects` los tokens de cada
   respuesta; el widget los lee (no sale nada del equipo) y suma lo que todavía no figura en el
   contador. Cuánto sube cada límite por esos tokens lo aprende solo, comparando consultas
   seguidas, y lo guarda en `calibracion.json`.

Los valores que no son un dato exacto de Anthropic se marcan con «≈». Cada lectura los ajusta, así
que el error no se acumula.

Qué esperar:

- **Lo que hacés con Claude Code en esta PC** se ve al instante. Por eso el widget puede ir unos
  minutos por delante de la página de uso de Claude; al rato coinciden.
- **Lo que gastás en otro equipo, en el celular o en el chat** aparece cuando Anthropic lo cuenta,
  entre 2 y 5 minutos después. Ese atraso es de Anthropic y ningún método lo evita; la sonda hace
  que el widget lo capte a los 30 segundos de contado, en vez de esperar a la consulta siguiente.
- El límite semanal por modelo no viene en la sonda: se actualiza con la consulta de uso.

Sobre la sonda:

- Cada sonda es un pedido real, mínimo. Medido: unos 600 tokens de entrada ya guardados en caché y
  4 de salida al modelo Haiku, una fracción ínfima del plan.
- Solo se sondea con una sesión de 5 horas en curso, para que el widget nunca inicie una por su
  cuenta.
- Usa el Claude Code instalado, con su inicio de sesión, en una carpeta temporal vacía y sin cargar
  tus ajustes ni ganchos. No guarda la conversación ni envía telemetría.
- Lanza Claude Code entre 1 y 3 segundos por sonda. Se puede espaciar o desactivar: clic derecho →
  **Seguir toda la cuenta**.

Con decimales, el widget muestra el valor exacto (por ejemplo 42,2 %); la página de Claude lo
redondea hacia arriba (43 %). Se puede desactivar desde el menú.
## Archivos

| Archivo | Para qué |
| --- | --- |
| `widget.ps1` | El widget |
| `Iniciar widget.cmd` | Lo abre sin dejar una consola a la vista |
| `icono.ico` | Ícono de los accesos directos |
| `crear-icono.ps1` | Vuelve a generar el ícono si se quiere cambiar el dibujo |

Mientras funciona, el widget crea en la carpeta `config.json` (preferencias y posición),
`widget.log` (errores), `ultima-respuesta.json` (la última respuesta recibida, útil para
diagnosticar) y `calibracion.json` (lo aprendido para el cálculo en vivo). Ninguno se sube al
repositorio.

## Si algo no anda

- **«Falta iniciar sesión en Claude Code»**: ejecutá `claude auth login`, o usá la opción del menú.
- **«Anthropic limitó las consultas»**: el servicio corta si se lo consulta muy seguido (a una
  consulta cada 30 segundos cortó a los 10 minutos). El widget espera solo y reintenta a la hora
  que indica; si pasa seguido, subí el intervalo desde el menú. Por eso el mínimo es de 2 minutos.
  Mientras tanto la sonda sigue actualizando la sesión de 5 horas y el semanal. Abrir seguido la
  página de uso de Claude también cuenta para ese límite.
- **Los números tardan en moverse por lo hecho en otro equipo**: es el atraso de Anthropic (2 a 5
  minutos). Si tampoco se mueven después, revisá en `widget.log` si hay líneas que digan «sonda».
- **No aparece nada**: revisá `widget.log` en la carpeta.

## Licencia

[MIT](LICENSE): se puede usar, copiar y modificar libremente, sin garantía de ningún tipo.
