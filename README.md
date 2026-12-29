# LineageOS 16.0 for Samsung Galaxy J2 2016 (SM-J210F / `j2xlte`)

Automated GitHub Actions builder that ports LineageOS 16.0 (Android 9) to the **Samsung Galaxy J2 2016 (`SM-J210F` / `j2xlte`)**, with device-specific fixes, sensor calibration, and fast TWRP flashing.

```text
========================================
     _   ___  __  __  _    _____   ___  
  _ | | |_  ) \ \/ / | |  |_   _| | __| 
 | || |  / /   >  <  | |_   | |   | _|  
  \__/  /___| /_/\_\ |___|  |_|   |___| 
========================================
 ROM     : LineageOS 16.0 (Android 9)   
 Device  : Galaxy J2 2016 (SM-J210F)    
 Ported  : anemia004                    
 Fixed   : anemia004                    
 Source  : [github.com/anemia004](https://github.com/anemia004)         
========================================
```

## Features & Fixes

- Automated `system.new.dat` repacking and ZIP signing via GitHub Actions
- Fast-flash packaging (skips single-threaded Brotli re-compression on the J2's Cortex-A7 CPU)
- Custom 40-column 7-bit ASCII TWRP installation banner
- CM36672P proximity sensor calibration (`0x07d0`) applied during flash
- Native telephony / boot configuration hooks (`init.j2xlte_portfix.rc`)

## Repository Structure

```text
lineage-j2xlte-builder/
├── .github/
│   └── workflows/
│       └── build.yml
├── build_j2xlte.sh
├── LICENSE
└── README.md
```

## Installation (TWRP)

1. Download the latest `lineage-16.0-*-UNOFFICIAL-j2xlte-by-anemia004.zip` from **Releases**.
2. Push the ZIP to your device and reboot to TWRP:
   ```cmd
   adb push lineage-16.0-*-UNOFFICIAL-j2xlte-by-anemia004.zip /sdcard/Download/
   adb reboot recovery
   ```
3. In TWRP, wipe **System**, **Data**, **Cache**, and **Dalvik/ART Cache** (for a clean install).
4. Flash the ROM ZIP and reboot to system.
5. *(Optional)* Flash **SmartGlow-j2xlte-LOS16.zip** from [`anemia004/j210f-smartglow-kernel`](https://github.com/anemia004/j210f-smartglow-kernel) to enable the rear Smart Glow LED ring.

## Credits

- **[kebabenjoyer62](https://xdaforums.com/m/kebabenjoyer62.13520055/)** — Original `j3xlte` LineageOS 16.0 port that served as the base for this device port.
- **anemia004** — `j2xlte` porting, hardware fixes, fast-flash pipeline, and maintenance.
- **LineageOS Project** — Android 9 base OS and tooling.

## License

The build scripts and patches in this repository are licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.
