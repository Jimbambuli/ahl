# Tested graphics cards

What AHL has run on so far. A card that is not here may work just as well: it only means that nobody has told me yet.

| Graphics card | Driver | Tested |
|---|---|---|
| AMD Radeon RX 7900 XT | RADV (Mesa 26.3) | apps, games, video |
| AMD Ryzen 7000, built in | RADV (Mesa 26.3) | apps, games, video |
| Intel UHD 630 | ANV (Mesa 26.3) | apps, games, video |
| NVIDIA L4 (RTX 40 generation) | NVIDIA 580, closed and open kernel modules | apps, games, video |
| NVIDIA L4 (RTX 40 generation) | NVIDIA 620, open kernel modules | apps, games |
| NVIDIA L4 (RTX 40 generation) | NVK (Mesa 26.3) | apps, games |
| Qualcomm Adreno 640 | Turnip (Mesa 26.3) | apps, games |
| ARM Mali-G710 | PanVK (Mesa 26.2) | apps, by [flyboy-byte](https://github.com/flyboy-byte) |

Your card is missing, or something does not work? Please [open an issue](https://github.com/Jimbambuli/ahl/issues) with the report from AHL Settings (Troubleshooting, Limits, Copy report) or from `ahl check`. It names the card, the driver and what the driver lacks, and nothing personal.
