# Uso de Claude: widget flotante para Windows

Un panel chico, siempre visible, que muestra cuánto te queda de los límites de tu plan de Claude:
la sesión de 5 horas, el límite semanal y los límites por modelo. Así no hay que entrar a
Configuración → Uso cada vez.

- Barra, porcentaje y hora de reinicio de cada límite.
- Verde, amarillo (60 % usado) o rojo (85 % usado).
- Modo compacto de una sola línea (doble clic).
- Se actualiza solo cada 3 minutos (configurable entre 2 y 10 minutos).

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

Desde el menú se puede actualizar al instante, elegir cada cuánto se actualiza, mostrar lo usado o
lo que queda, dejarlo siempre encima, iniciarlo con Windows, crear un acceso directo en el
Escritorio (con ícono propio) y salir.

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

## Archivos

| Archivo | Para qué |
| --- | --- |
| `widget.ps1` | El widget |
| `Iniciar widget.cmd` | Lo abre sin dejar una consola a la vista |
| `icono.ico` | Ícono de los accesos directos |
| `crear-icono.ps1` | Vuelve a generar el ícono si se quiere cambiar el dibujo |

Mientras funciona, el widget crea en la carpeta `config.json` (preferencias y posición),
`widget.log` (errores) y `ultima-respuesta.json` (la última respuesta recibida, útil para
diagnosticar). Ninguno se sube al repositorio.

## Si algo no anda

- **«Falta iniciar sesión en Claude Code»**: ejecutá `claude auth login`, o usá la opción del menú.
- **«Anthropic limitó las consultas»**: el servicio corta si se lo consulta muy seguido (a una
  consulta cada 30 segundos cortó a los 10 minutos). El widget espera solo y reintenta a la hora
  que indica; si pasa seguido, subí el intervalo desde el menú. Por eso el mínimo es de 2 minutos.
- **No aparece nada**: revisá `widget.log` en la carpeta.

## Licencia

[MIT](LICENSE): se puede usar, copiar y modificar libremente, sin garantía de ningún tipo.
