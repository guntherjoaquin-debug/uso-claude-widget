r"""Arma docs/demo.gif con los cuadros que genera el modo de captura del widget.

Uso, parado en la carpeta del proyecto (necesita Python con Pillow):

    pwsh -NoProfile -STA -File widget.ps1 -Demo -Captura "$env:TEMP\uso-claude-capturas\w.png"
    python docs\armar_animacion.py "$env:TEMP\uso-claude-capturas" docs\demo.gif

El modo de captura no consulta a Anthropic: usa números de ejemplo.
"""
import sys
from pathlib import Path

from PIL import Image

STAGE = (38, 40, 46, 255)  # fondo neutro: se ve bien en el tema claro y en el oscuro de GitHub
MARGIN = 56


def main(src: Path, out: Path) -> None:
    frames = sorted(src.glob("*-doc-cuadro-*.png"))
    if len(frames) < 3:
        sys.exit(f"faltan cuadros en {src}")

    # Cuánto se muestra cada cuadro, en milisegundos: quieto, sube mientras Claude Code
    # responde, espera, y llega la lectura exacta de Anthropic.
    durations = [1500] + [520] * (len(frames) - 3) + [1500, 2800]

    composed = []
    for frame in frames:
        widget = Image.open(frame).convert("RGBA")
        stage = Image.new("RGBA", (widget.width + 2 * MARGIN, widget.height + 2 * MARGIN), STAGE)
        stage.alpha_composite(widget, (MARGIN, MARGIN))
        composed.append(stage.convert("RGB"))

    # Una sola paleta para todos los cuadros, así los colores no parpadean.
    width, height = composed[0].size
    sheet = Image.new("RGB", (width, height * len(composed)))
    for i, image in enumerate(composed):
        sheet.paste(image, (0, i * height))
    palette = sheet.quantize(colors=255, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    quantized = [image.quantize(palette=palette, dither=Image.Dither.NONE) for image in composed]

    quantized[0].save(out, save_all=True, append_images=quantized[1:], duration=durations, loop=0, disposal=1)
    print(f"{out.name}: {len(quantized)} cuadros, {width}x{height}, {out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(Path(sys.argv[1]), Path(sys.argv[2]))
