#!/usr/bin/env python3
"""
Genera los assets que pide Google Play Console a partir de capturas REALES
de las apps (carpeta assets/images/images_tutorial_*).

Salida (todas conformes a las reglas de Play):

  play/caja/icon-512.png              512x512   sin alfa
  play/caja/feature-1024x500.png      1024x500
  play/caja/01-*.png ... 08-*.png     1080x1920 (9:16, ratio 1.78 <= 2:1)
  play/gestion/  (idem)

Por qué 1080x1920: las capturas originales son 1080x2400 (ratio 2.22) y Play
rechaza cualquier screenshot cuyo lado mayor supere 2x el menor. Se enmarcan
en un lienzo 16:9 con el fondo de marca y un pie de foto.

Uso:
  python ventiq_landing/play/tools/make-play-assets.py
"""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[3]          # raíz del repo
IMAGES = ROOT / "ventiq_landing" / "assets" / "images"
OUT = ROOT / "ventiq_landing" / "play"

W, H = 1080, 1920
NAVY_900 = (15, 36, 56)
NAVY_800 = (22, 51, 83)
NAVY_700 = (30, 74, 110)
CYAN = (94, 184, 209)
PAPER = (247, 250, 251)
INK = (16, 32, 51)

# Las capturas del repo son 1080x2400 con la barra de estado de MIUI arriba y la
# barra de navegación de Android abajo. Se recortan antes de enmarcar.
CROP_SYSTEM_BARS = True
BAR_TOP = 92
BAR_BOTTOM = 138

FONT_DIR = Path("C:/Windows/Fonts")


def font(name: str, size: int) -> ImageFont.FreeTypeFont:
    for candidate in (name, "segoeui.ttf", "arial.ttf"):
        path = FONT_DIR / candidate
        if path.exists():
            return ImageFont.truetype(str(path), size)
    raise SystemExit(f"no encuentro fuente {name} en {FONT_DIR}")


def gradient(size: tuple[int, int]) -> Image.Image:
    """Degradado vertical navy + halo cyan arriba a la derecha."""
    w, h = size
    base = Image.new("RGB", (w, h), NAVY_900)
    px = base.load()
    for y in range(h):
        t = y / (h - 1)
        r = round(NAVY_900[0] + (NAVY_700[0] - NAVY_900[0]) * t)
        g = round(NAVY_900[1] + (NAVY_700[1] - NAVY_900[1]) * t)
        b = round(NAVY_900[2] + (NAVY_700[2] - NAVY_900[2]) * t)
        for x in range(w):
            px[x, y] = (r, g, b)

    glow = Image.new("RGB", (w, h), NAVY_900)
    gd = ImageDraw.Draw(glow)
    gd.ellipse([w - 620, -420, w + 260, 460], fill=(58, 155, 184))
    glow = glow.filter(ImageFilter.GaussianBlur(190))
    return Image.blend(base, glow, 0.55)


def round_mask(size: tuple[int, int], radius: int) -> Image.Image:
    mask = Image.new("L", size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, size[0] - 1, size[1] - 1], radius, fill=255)
    return mask


def phone(shot: Image.Image, target_h: int) -> Image.Image:
    """Captura metida en un marco de teléfono con esquinas redondeadas.

    Recorta las barras del sistema (estado arriba, navegación abajo): son UI de
    Android, no de la app, y ensucian la ficha de tienda.
    """
    if CROP_SYSTEM_BARS:
        shot = shot.crop((0, BAR_TOP, shot.width, shot.height - BAR_BOTTOM))
    scale = target_h / shot.height
    inner = shot.convert("RGB").resize((round(shot.width * scale), target_h), Image.LANCZOS)
    bezel = 14
    frame = Image.new("RGB", (inner.width + bezel * 2, inner.height + bezel * 2), (233, 239, 243))
    frame.paste(inner, (bezel, bezel))
    frame.putalpha(round_mask(frame.size, 46))
    return frame


def compose(shot_path: Path, lane: str, app_name: str, caption: str, index: int) -> Path:
    shot = Image.open(shot_path)
    canvas = gradient((W, H))
    draw = ImageDraw.Draw(canvas)

    eyebrow = font("seguisb.ttf", 26)
    title = font("segoeuib.ttf", 62)
    brand = font("seguisb.ttf", 24)

    draw.text((80, 96), app_name.upper(), font=eyebrow, fill=CYAN)
    draw.multiline_text((80, 142), caption, font=title, fill=PAPER, spacing=8)

    frame = phone(shot, 1230)
    fx = (W - frame.width) // 2
    fy = 430

    shadow = Image.new("RGBA", (frame.width + 120, frame.height + 120), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        [60, 60, 60 + frame.width, 60 + frame.height], 56, fill=(0, 0, 0, 120)
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(36))
    canvas.paste(shadow, (fx - 60, fy - 60), shadow)
    canvas.paste(frame, (fx, fy), frame)

    draw.text((80, H - 96), "inventtia.com", font=brand, fill=(154, 173, 184))

    dest_dir = OUT / lane
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / f"{index:02d}-{slug(caption)}.png"
    canvas.save(dest, "PNG", optimize=True)

    # Versión ligera para la web (el PNG de 1080x1920 pesa ~250 KB; 8 de ellos
    # en una página son 2 MB de móvil).
    web_dir = dest_dir / "web"
    web_dir.mkdir(parents=True, exist_ok=True)
    canvas.resize((480, 854), Image.LANCZOS).save(web_dir / f"{dest.stem}.jpg", "JPEG", quality=84, optimize=True, progressive=True)
    return dest


def slug(text: str) -> str:
    keep = "abcdefghijklmnopqrstuvwxyz0123456789 "
    norm = (
        text.lower()
        .replace("á", "a").replace("é", "e").replace("í", "i")
        .replace("ó", "o").replace("ú", "u").replace("ñ", "n")
        .replace("·", " ")
    )
    return "-".join("".join(ch if ch in keep else " " for ch in norm).split())[:42]


def icon(src: Path, dest: Path, bg: tuple[int, int, int]) -> None:
    """512x512 opaco: Play no acepta transparencia ni esquinas redondeadas."""
    im = Image.open(src).convert("RGBA")
    side = max(im.size)
    square = Image.new("RGBA", (side, side), bg + (255,))
    square.paste(im, ((side - im.width) // 2, (side - im.height) // 2), im)
    square = square.convert("RGB").resize((512, 512), Image.LANCZOS)
    square.save(dest, "PNG", optimize=True)


def feature(lane_name: str, caption: str, shot_paths: list[Path], dest: Path) -> None:
    """1024x500: banda de marca + tres capturas en abanico."""
    canvas = gradient((1024, 500))
    draw = ImageDraw.Draw(canvas)
    draw.text((64, 150), lane_name, font=font("segoeuib.ttf", 54), fill=PAPER)
    draw.text((64, 232), caption, font=font("seguisb.ttf", 26), fill=CYAN)

    for i, path in enumerate(shot_paths[:3]):
        shot = Image.open(path)
        frame = phone(shot, 340)
        frame = frame.resize((frame.width, frame.height), Image.LANCZOS)
        x = 540 + i * 150
        y = 110 + (i % 2) * 24
        shadow = Image.new("RGBA", (frame.width + 60, frame.height + 60), (0, 0, 0, 0))
        ImageDraw.Draw(shadow).rounded_rectangle(
            [30, 30, 30 + frame.width, 30 + frame.height], 24, fill=(0, 0, 0, 110)
        )
        shadow = shadow.filter(ImageFilter.GaussianBlur(18))
        canvas.paste(shadow, (x - 30, y - 30), shadow)
        canvas.paste(frame, (x, y), frame)

    canvas.save(dest, "PNG", optimize=True)


CAJA = [
    ("ventas_turno_dash.jpg", "Ventas del turno en vivo"),
    ("order_details.jpg", "Cada venta, cuadrada"),
    ("pre_order.jpg", "Preórdenes y apartados"),
    ("apertura_turno_caja.jpg", "Abre caja en segundos"),
    ("resumen_ventas.jpg", "Cobros por método de pago"),
    ("crear_cierre_turno_caja.jpg", "Cierra y cuadra el turno"),
    ("detail_product.jpg", "Producto, precio y stock"),
    ("order_confirm_print.jpg", "Ticket listo para imprimir"),
]

GESTION = [
    ("dash_ventas_by_vendedor.jpg", "Ventas del equipo en vivo"),
    # Ojo: el archivo del repo tiene una errata ("invetario", no "inventario").
    ("invetario_listado_operaciones.jpg", "Inventario con historia"),
    ("inventario_listado_product_after_recepcion.jpg", "Stock por almacén y zona"),
    ("listado_producto_after_insert.jpg", "Catálogo con costo y precio"),
    ("inventario_transferencia_entre_zonas.jpg", "Transferencias entre zonas"),
    ("menu_admin.jpg", "Todo el negocio en un menú"),
    ("almacen_listado.jpg", "Almacenes por tienda"),
    ("new_producto.jpg", "Alta de productos y categorías"),
]


def main() -> int:
    # El icono real de la app es @mipmap/launcher_icon (es el que declara el
    # manifiesto). Ya trae fondo blanco y va sobre blanco para no cortarlo.
    res = "android/app/src/main/res/mipmap-xxxhdpi/launcher_icon.png"
    caja_icon = ROOT / "ventiq_app" / res
    gestion_icon = ROOT / "ventiq_admin_app" / res
    WHITE = (255, 255, 255)

    for lane, items, name, folder, icon_src, bg in (
        ("caja", CAJA, "Inventtia Caja", "images_tutorial_seller", caja_icon, WHITE),
        ("gestion", GESTION, "Inventtia Gestión", "images_tutorial_admin", gestion_icon, WHITE),
    ):
        dest_dir = OUT / lane
        dest_dir.mkdir(parents=True, exist_ok=True)
        made, missing = [], []

        icon(icon_src, dest_dir / "icon-512.png", bg)

        for i, (file, caption) in enumerate(items, start=1):
            path = IMAGES / folder / file
            if not path.exists():
                missing.append(file)
                continue
            made.append(compose(path, lane, name, caption, i))

        feats = [IMAGES / folder / f for f, _ in items[:3] if (IMAGES / folder / f).exists()]
        if feats:
            feature(name, "Punto de venta y gestión para tiendas", feats, dest_dir / "feature-1024x500.png")

        print(f"[{lane}] {len(made)} capturas, icono y feature graphic en {dest_dir.relative_to(ROOT)}")
        if missing:
            print(f"   faltan en el repo: {', '.join(missing)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
