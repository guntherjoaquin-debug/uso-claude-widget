<div align="center">

<img src="docs/icono.png" width="72" alt="">

# Uso de Claude

**Un widget flotante para Windows que muestra, siempre a la vista, cuánto usaste de tu plan de Claude.**

Sesión de 5 horas, límite semanal y límites por modelo. Se pone al día cada 30 segundos<br>
y suma al instante lo que hacés con Claude Code en esta PC.

[![Windows 10 y 11](https://img.shields.io/badge/Windows-10%20y%2011-0078D4)](#requisitos)
[![PowerShell 7](https://img.shields.io/badge/PowerShell-7-5391FE?logo=powershell&logoColor=white)](#requisitos)
[![Licencia MIT](https://img.shields.io/badge/licencia-MIT-3fb950)](LICENSE)

<img src="docs/demo.gif" width="440" alt="El widget pasa de 24,6 % a 27,3 % con el signo ≈ mientras Claude Code responde, y queda en 27,4 % cuando llega el dato exacto de Anthropic">

<sub>Mientras Claude Code responde, el widget calcula el uso en vivo (≈). Cuando llega el dato de Anthropic, lo ajusta.</sub>

**Español** · [English](README.en.md)

</div>

> **Proyecto personal, no oficial.** No es un producto de Anthropic ni está afiliado a Anthropic.
> «Claude» es una marca de Anthropic. Usa un servicio interno no documentado, así que puede dejar
> de funcionar en cualquier momento; usalo bajo tu propia responsabilidad y respetando los términos
> de tu plan.

## Qué resuelve

Para saber cuánto te queda del plan hay que entrar a Configuración → Uso, y ese número va unos
minutos atrasado. Trabajando con agentes, lo habitual es enterarse de que se acabó la sesión cuando
Claude deja de responder.

El widget deja ese dato en un rincón de la pantalla:

- Barra, porcentaje y hora de reinicio de cada límite.
- Verde, amarillo (60 % usado) o rojo (85 % usado).
- Sigue el uso de toda la cuenta cada 30 segundos, incluido lo gastado en otros equipos, en el
  celular o en el chat.
- Lo que hacés con Claude Code en esta PC se suma al instante, antes de que Anthropic lo cuente.
  Los valores calculados se marcan con «≈».
- Modo compacto de una sola línea, siempre encima, inicio con Windows.
- Sin instalador: es un solo script de PowerShell que se puede leer entero.

## Así se ve

| Normal | Compacto (doble clic) |
| :---: | :---: |
| <img src="docs/widget.png" width="282" alt="Widget en modo normal: tres límites con barra, porcentaje y hora de reinicio"> | <img src="docs/compacto.png" width="243" alt="Widget en modo compacto: los tres porcentajes en una línea"> |

<details>
<summary>Ventana «Acerca de…»: cómo funciona, cuánto gasta y los datos del momento</summary>
<br>
<img src="docs/acerca.png" width="560" alt="Ventana Acerca de, con las fuentes de datos, el gasto de la sonda y los datos del momento">
</details>

Las capturas usan números de ejemplo.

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

Para verlo con números de ejemplo, sin iniciar sesión:

```powershell
& ".\Iniciar widget.cmd" -Demo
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

## Cómo funciona

Anthropic lleva un contador de uso por cuenta, y es lo único que sabe lo que gastaste en todos
lados (otros equipos, el celular, el chat). Tiene dos problemas: el servicio de uso no se deja
consultar seguido, y el contador va atrasado. El widget combina tres fuentes:

```mermaid
flowchart LR
    A["Consulta de uso<br/>cada 3 min<br/>valor exacto de todos los límites"] --> E
    B["Sonda con Claude Code<br/>cada 30 s<br/>toda la cuenta, al entero"] --> E
    C["Registros locales de Claude Code<br/>cada 5 s<br/>lo que Anthropic todavía no contó"] --> E
    E(["Estimador<br/>suma lo local y acota con cada lectura"]) --> W["Widget"]
```

1. **Consulta de uso**, cada 3 minutos. Es el mismo servicio que usa el comando `/usage` de Claude
   Code. Da el valor exacto, con decimales, de todos los límites.
2. **Sonda de toda la cuenta**, cada 30 segundos. Cada respuesta de Claude trae el estado de los
   límites de la cuenta, y Claude Code lo informa. El widget le pide a Claude Code una respuesta de
   una palabra al modelo más liviano y lee ese estado: sesión de 5 horas y semanal, redondeados al
   entero. Como es un pedido normal, no se bloquea por frecuencia.
3. **Cálculo local**, cada 5 segundos. Claude Code anota en `~/.claude/projects` los tokens de cada
   respuesta; el widget los lee (no sale nada del equipo) y suma lo que todavía no figura en el
   contador. Cuánto sube cada límite por esos tokens lo aprende solo, comparando consultas
   seguidas, y lo guarda en `calibracion.json`.

Entre una lectura y la siguiente, el widget parte del último valor y le suma el uso local nuevo.
Cada lectura de Anthropic lo acota: no puede quedar por debajo de lo que Anthropic ya contó, ni por
encima de eso más lo gastado en esta PC en los últimos 6 minutos. Así el error no se acumula. Los
valores que no son un dato exacto de Anthropic se marcan con «≈».

Qué esperar:

- **Lo que hacés con Claude Code en esta PC** se ve al instante. Por eso el widget puede ir unos
  minutos por delante de la página de uso de Claude; al rato coinciden.
- **Lo que gastás en otro equipo, en el celular o en el chat** aparece cuando Anthropic lo cuenta,
  entre 2 y 5 minutos después. Ese atraso es de Anthropic y ningún método lo evita; la sonda hace
  que el widget lo capte a los 30 segundos de contado, en vez de esperar a la consulta siguiente.
- El límite semanal por modelo no viene en la sonda: se actualiza con la consulta de uso.

Con decimales, el widget muestra el valor exacto (por ejemplo 42,2 %); la página de Claude lo
redondea hacia arriba (43 %). Se puede desactivar desde el menú.

## Lo que hubo que averiguar

Nada de esto está documentado, así que cada decisión salió de probar y medir.

| Problema | Qué se encontró | Qué hace el widget |
| --- | --- | --- |
| El servicio de uso no se deja consultar seguido | A una consulta cada 30 segundos respondió HTTP 429 a los 10 minutos y tardó más de 8 en volver | Lo consulta cada 3 minutos (mínimo 2). Ante un bloqueo espera 5, 10 o 15 minutos |
| Hace falta un dato fresco de toda la cuenta | Cada respuesta de Claude trae el estado de los límites. 17 pedidos mínimos seguidos, uno cada 20 segundos, no provocaron ningún bloqueo | La sonda: un pedido de una palabra al modelo Haiku cada 30 segundos |
| El contador de Anthropic va atrasado | Una respuesta tarda entre 2 y 5 minutos en figurar, también en la página de uso oficial | Suma el uso local que todavía no figura y acota el resultado con cada lectura |
| No se sabe cuánto sube cada límite por token | Anthropic no lo publica | Lo aprende solo: compara dos consultas exactas con los tokens gastados entre ambas |
| La sonda no tiene que gastar el plan | Cada sonda usa unos 600 tokens leídos de caché y 4 de salida | Según el cálculo, una sesión entera de sondas gasta alrededor del 0,01 % de esa sesión |
| La sonda no tiene que iniciar una sesión | La sesión de 5 horas empieza con el primer pedido que se hace | Solo sondea con una sesión ya en curso |
| Cada fuente redondea distinto | La página oficial redondea hacia arriba, la sonda al entero más cercano y la consulta da décimas | Muestra décimas y toma cada sonda como un rango de ±0,6 puntos |

El gasto de la sonda es un cálculo hecho en un plan Team; no se puede medir directo porque
Anthropic informa el uso de a décimas de punto. Con una sonda cada 30 segundos, una semana entera
día y noche daría alrededor del 0,05 % del límite semanal.

## Privacidad

- El widget lee el inicio de sesión que Claude Code guarda en `~/.claude/.credentials.json`. El
  token solo se envía a Anthropic; no pasa por ningún otro servidor. Cuando vence, el widget lo
  renueva y lo guarda en ese mismo archivo, igual que haría Claude Code.
- Los registros de Claude Code se leen en tu equipo; nada de ellos sale de él.
- La sonda usa el Claude Code instalado, en una carpeta temporal vacía y sin cargar tus ajustes ni
  ganchos. No guarda la conversación ni envía telemetría, y corre sin claves de API en el entorno,
  así que nunca factura a una clave.
- No hay servidor propio ni estadísticas de uso del widget.

## Archivos

| Archivo | Para qué |
| --- | --- |
| `widget.ps1` | El widget |
| `Iniciar widget.cmd` | Lo abre sin dejar una consola a la vista |
| `icono.ico` | Ícono de los accesos directos |
| `crear-icono.ps1` | Vuelve a generar el ícono si se quiere cambiar el dibujo |
| `docs/` | Imágenes de esta página y el script que arma la animación |

Mientras funciona, el widget crea en la carpeta `config.json` (preferencias y posición),
`widget.log` (errores), `ultima-respuesta.json` (la última respuesta recibida, útil para
diagnosticar) y `calibracion.json` (lo aprendido para el cálculo en vivo). Ninguno se sube al
repositorio.

## Si algo no anda

- **«Falta iniciar sesión en Claude Code»**: ejecutá `claude auth login`, o usá la opción del menú.
- **«Anthropic limitó las consultas»**: el servicio corta si se lo consulta muy seguido. El widget
  espera solo y reintenta a la hora que indica; si pasa seguido, subí el intervalo desde el menú.
  Mientras tanto la sonda sigue actualizando la sesión de 5 horas y el semanal. Abrir seguido la
  página de uso de Claude también cuenta para ese límite.
- **Los números tardan en moverse por lo hecho en otro equipo**: es el atraso de Anthropic (2 a 5
  minutos). Si tampoco se mueven después, revisá en `widget.log` si hay líneas que digan «sonda».
- **Dejó de funcionar después de una actualización de Claude**: el servicio de uso es interno y
  puede cambiar. Revisá `widget.log` y abrí un
  [issue](https://github.com/guntherjoaquin-debug/uso-claude-widget/issues).
- **No aparece nada**: revisá `widget.log` en la carpeta.

## Desarrollo

Todo el widget es `widget.ps1`: PowerShell 7 con WPF, sin módulos externos. Tiene dos modos que no
consultan a Anthropic:

- `-Demo` abre el widget con números de ejemplo.
- `-Demo -Captura <archivo.png>` dibuja el widget y la ventana «Acerca de…» en imágenes y sale.
  Sirve para revisar cambios de aspecto, y así se generaron las imágenes de esta página;
  `docs/armar_animacion.py` arma la animación con esos cuadros.

## Autor

Hecho por [guntherjoaquin-debug](https://github.com/guntherjoaquin-debug), con ayuda de Claude Code.
Si te resulta útil, una estrella ayuda a que otros lo encuentren. Los errores y las ideas van en un
[issue](https://github.com/guntherjoaquin-debug/uso-claude-widget/issues).

## Licencia

[MIT](LICENSE): se puede usar, copiar y modificar libremente, sin garantía de ningún tipo.
